// WebSocket client for the Hermes gateway JSON-RPC API (/api/ws).
// Supports both request-response calls AND server-pushed streaming events.
//
// Wire protocol: newline-delimited JSON-RPC 2.0, same as the TUI gateway.
// After submitting a prompt, the server pushes stream events and finally
// a JSON-RPC response with the same id.
import 'dart:async';
import 'dart:convert';

import 'package:uuid/uuid.dart';
import 'package:web_socket_channel/io.dart';

import '../models/slash_command.dart';
import 'gateway_wire_profile.dart';

export 'gateway_wire_profile.dart'
    show GatewayWireProfile, wireProfileFromReady;

Object? _deepFreezeJson(Object? value) {
  if (value is Map) {
    final copy = <String, dynamic>{};
    for (final entry in value.entries) {
      if (entry.key is! String) continue;
      copy[entry.key as String] = _deepFreezeJson(entry.value);
    }
    return Map<String, dynamic>.unmodifiable(copy);
  }
  if (value is List) {
    return List<dynamic>.unmodifiable(value.map(_deepFreezeJson));
  }
  return value;
}

Map<String, dynamic> _deepFreezeJsonMap(Map<String, dynamic> value) {
  return _deepFreezeJson(value)! as Map<String, dynamic>;
}

Object? _canonicalJsonValue(Object? value) {
  if (value is Map) {
    final keys = value.keys.whereType<String>().toList()..sort();
    return <String, dynamic>{
      for (final key in keys) key: _canonicalJsonValue(value[key]),
    };
  }
  if (value is List) return value.map(_canonicalJsonValue).toList();
  return value;
}

String _canonicalJson(Object? value) => jsonEncode(_canonicalJsonValue(value));

/// A JSON-RPC error response from the gateway.
class JsonRpcError implements Exception {
  final String method;
  final String message;
  final int? code;
  final String? reason;
  final Map<String, dynamic> data;

  JsonRpcError(
    this.method,
    this.message, {
    this.code,
    this.reason,
    Map<String, dynamic>? data,
  }) : data = _deepFreezeJsonMap(data ?? const <String, dynamic>{});

  factory JsonRpcError.fromGateway(
    String method,
    Map<dynamic, dynamic> error, {
    required String fallbackMessage,
  }) {
    final rawData = error['data'];
    final data = rawData is Map
        ? <String, dynamic>{
            for (final entry in rawData.entries)
              if (entry.key is String) entry.key as String: entry.value,
          }
        : const <String, dynamic>{};
    return JsonRpcError(
      method,
      error['message'] is String ? error['message'] as String : fallbackMessage,
      code: error['code'] is int ? error['code'] as int : null,
      reason: data['reason'] is String ? data['reason'] as String : null,
      data: data,
    );
  }

  /// Server guidance only. Callers must never automatically resubmit a turn.
  bool get safeToResubmit => data['safe_to_resubmit'] == true;

  @override
  String toString() => 'JsonRpcError($method): $message';
}

JsonRpcError _gatewayResponseError(
  String method,
  Object? error, {
  required String fallbackMessage,
}) {
  if (error is Map) {
    return JsonRpcError.fromGateway(
      method,
      error,
      fallbackMessage: fallbackMessage,
    );
  }
  return JsonRpcError(method, fallbackMessage);
}

/// Event types streamed from the gateway during a prompt submission.
class StreamEvent {
  final String type; // 'tool_call', 'tool_result', 'assistant', 'session', etc.
  final Map<String, dynamic> data;
  final bool isComplete; // true when the assistant message is done
  final String? sessionId;
  final String? turnId;
  final int? seq;
  final String? messageId;
  final Map<String, dynamic> envelope;

  StreamEvent({
    required this.type,
    required Map<String, dynamic> data,
    this.isComplete = false,
    this.sessionId,
    this.turnId,
    this.seq,
    this.messageId,
    Map<String, dynamic>? envelope,
  }) : data = _deepFreezeJsonMap(data),
       envelope = _deepFreezeJsonMap(envelope ?? const <String, dynamic>{});
}

/// Gateway-side file reference returned by `file.attach`.
class RemoteFileAttachment {
  final String name;
  final String path;
  final String refText;
  final bool uploaded;
  final bool? atlasIntakeAccepted;
  final String? atlasIntakeStatus;
  final String? atlasRelativePath;

  const RemoteFileAttachment({
    required this.name,
    required this.path,
    required this.refText,
    required this.uploaded,
    this.atlasIntakeAccepted,
    this.atlasIntakeStatus,
    this.atlasRelativePath,
  });
}

/// Gateway-side image reference returned by `image.attach_bytes`.
///
/// This is staging, not delivery: the legacy dashboard stores the image in the
/// session's `attached_images` queue, which the following text-only
/// `prompt.submit` consumes. Canonical turn recovery uses its own versioned
/// manifest; the legacy submit must not carry an `attachments` field.
class RemoteImageAttachment {
  final String name;
  final String path;
  final String? mime;

  const RemoteImageAttachment({
    required this.name,
    required this.path,
    this.mime,
  });
}

/// Both identities minted by the stock Hermes `session.create` contract.
///
/// The runtime id addresses calls on the current socket. The stored id is the
/// durable identity required by `session.resume` after that socket disconnects.
class CreatedGatewaySession {
  final String runtimeSessionId;
  final String storedSessionId;

  /// Authority mutation fence returned by `session.create`. Legacy gateways
  /// do not return these; zero means unknown/not applicable.
  final int revision;
  final int executionGeneration;

  const CreatedGatewaySession({
    required this.runtimeSessionId,
    required this.storedSessionId,
    this.revision = 0,
    this.executionGeneration = 0,
  });
}

/// Runtime binding and recovery state returned by `session.resume`.
///
/// Stock Hermes includes retained in-flight failure details here so a client
/// that missed the terminal event while disconnected can stop recovery and
/// surface the failure instead of polling history forever.
class ResumedGatewaySession {
  final String runtimeSessionId;
  final bool? running;
  final String? status;
  final Map<String, dynamic>? inflight;
  final List<dynamic> openRequests;

  /// Authority live prompts returned by `session.resume`. They are not
  /// server→client JSON-RPC requests: each entry names a `prompt_id` and is
  /// answered through `approval.respond` / `clarify.respond`.
  final List<dynamic> prompts;

  /// Authority mutation fence returned by `session.resume`.
  final int revision;
  final int executionGeneration;

  /// `info` from the attach payload (`SessionLiveInfo`): model, yolo,
  /// approval_mode, cwd… Exposed so a screen can show session controls the
  /// gateway already answered instead of issuing another RPC.
  final Map<String, dynamic> info;

  const ResumedGatewaySession({
    required this.runtimeSessionId,
    this.running,
    this.status,
    this.inflight,
    this.openRequests = const [],
    this.prompts = const [],
    this.revision = 0,
    this.executionGeneration = 0,
    this.info = const {},
  });
}

typedef StreamCallback = void Function(StreamEvent event);
typedef ConnectionCallback = void Function(bool connected);
typedef GatewayReadyCallback = void Function(Map<String, dynamic> frame);
typedef ServerRequestCallback = bool Function(GatewayServerRequest request);

/// A JSON-RPC request initiated by the Hermes gateway.
///
/// Unlike an `event` notification, this frame carries a string request ID and
/// must be answered with a JSON-RPC response carrying that same ID. The first
/// [respond] or [fail] call wins so a replayed card cannot answer twice.
class GatewayServerRequest {
  final String id;
  final String method;
  final Map<String, dynamic> params;
  final bool replayed;
  final bool Function(Map<String, dynamic> result) _respond;
  final bool Function(int code, String message) _fail;
  bool _settled = false;

  /// True when this object represents an authority live prompt rather than a
  /// server→client JSON-RPC request. Authority prompts are answered through
  /// `approval.respond` / `clarify.respond`, never with a JSON-RPC result frame.
  final bool authority;
  final String? promptId;
  final int? executionGeneration;

  GatewayServerRequest._({
    required this.id,
    required this.method,
    required this.params,
    required this.replayed,
    required this._respond,
    required this._fail,
    this.authority = false,
    this.promptId,
    this.executionGeneration,
  });

  /// Builds the registry-facing object for an authority `approval.request` or
  /// `clarify.request` event. The callback is supplied by the gateway client
  /// and sends the canonical response method; [fail] is a no-op because these
  /// events have no JSON-RPC request id to fail.
  factory GatewayServerRequest.authority({
    required String promptId,
    required String method,
    required Map<String, dynamic> params,
    required int executionGeneration,
    required bool Function(Map<String, dynamic> result) respond,
  }) {
    return GatewayServerRequest._(
      id: promptId,
      method: method,
      params: Map<String, dynamic>.from(params),
      replayed: false,
      respond: respond,
      fail: (_, _) => false,
      authority: true,
      promptId: promptId,
      executionGeneration: executionGeneration,
    );
  }

  bool respond(Map<String, dynamic> result) {
    if (_settled) return false;
    if (!_respond(result)) return false;
    _settled = true;
    return true;
  }

  bool fail(int code, String message) {
    if (_settled) return false;
    if (!_fail(code, message)) return false;
    _settled = true;
    return true;
  }
}

/// WebSocket client for the Hermes JSON-RPC gateway.
class WsClient {
  final String baseUrl;
  final String? _token;

  /// The single-use credential the next [connect] dials with. Mutable because
  /// a reconnect must rotate it (see [rotateTicket]) — the previous upgrade
  /// consumed the old one — while the rest of this client, most importantly
  /// the replay watermarks, must survive across that reconnect.
  String? _ticket;
  final String? _profile;
  IOWebSocketChannel? _channel;
  bool _connected = false;
  int _nextId = 1;
  int _connectionGeneration = 0;
  int _nextConnectionClosedListenerToken = 1;

  /// Pending requests: id -> (completer, timer).
  final Map<int, _Pending> _pending = {};

  /// Active stream subscriptions: id -> callback.
  final Map<int, List<StreamCallback>> _streams = {};

  /// Gateway events are emitted independently of a JSON-RPC request ID. Keep
  /// per-session listeners so one active session cannot consume another one's
  /// streamed response.
  final Map<String, List<StreamCallback>> _sessionStreams = {};

  /// Per-session high-water mark of the `seq`s already dispatched. It outlives
  /// a dropped socket so a reconnect can ask `session.events.since` for exactly
  /// the frames this client missed; only [close] and a replay-epoch change
  /// clear it (a dropped socket never means "resynchronised").
  final Map<String, int> _lastSeenSeq = {};

  /// High-water marks for frames that carry a `turn_id`, keyed
  /// `sessionId\u0000turnId`. The gateway's transport stream numbers one
  /// sequence per session, but the turn-recovery protocol numbers events per
  /// turn from 1 again (`turn.reconcile` cursors, `GatewayTurnRecoveryState`),
  /// so a turn-scoped seq must never be compared against — or advance — the
  /// session watermark. Kept separate for the same reason: mixing the two
  /// numbering spaces silently swallows a live turn's frames. Bounded by
  /// [_maxTurnWatermarks], oldest turn evicted first.
  final Map<String, int> _lastSeenTurnSeq = {};

  /// Session-local replay epoch, keyed by runtime session id.
  ///
  /// `gateway.ready.replay_epoch` is the *process* identity and lives in
  /// [_replayEpoch]. The authority `SessionEvents` epoch is session-local
  /// (a UUID scoped to one session) and appears as `replay_epoch` on resume
  /// snapshots, live frames and `session.events.since` answers. The two are
  /// unrelated; mixing them (as the old replay code did) drops every
  /// watermark whenever an authority socket reconnects.
  final Map<String, String> _sessionReplayEpochs = {};

  void _clearReplayState(String sessionId) {
    _lastSeenSeq.remove(sessionId);
    _lastSeenTurnSeq.removeWhere(
      (key, _) => key.startsWith('$sessionId\u0000'),
    );
  }

  void _rememberSessionReplayEpoch(String? sessionId, Object? raw) {
    if (sessionId == null || sessionId.isEmpty || raw is! String) return;
    final epoch = raw.trim();
    if (epoch.isEmpty) return;
    final previous = _sessionReplayEpochs[sessionId];
    if (previous != null && previous != epoch) {
      _clearReplayState(sessionId);
    }
    _sessionReplayEpochs[sessionId] = epoch;
  }

  /// Live frames parked while their session's replay window is in flight. A
  /// frame racing the answer must not dispatch ahead of the gap it would then
  /// suppress as a duplicate (desktop `replayHold` in json-rpc-gateway.ts).
  /// Parked live frames, keyed by replay round and session. The round in the
  /// key is what keeps a socket teardown from flushing or discarding frames
  /// that belong to a newer socket.
  final Map<String, List<StreamEvent>> _replayHold = {};

  /// Round-qualified sessions whose parked-frame buffer overflowed during the
  /// window in flight: the frames evicted to keep the hold bounded were never
  /// delivered, so their seqs are a hole in the dispatched stream. Reported
  /// once the surviving frames have flushed (see [_flushReplayHold]).
  final Set<String> _replayHoldOverflowed = {};

  /// Round-qualified sessions whose current replay round already reported a
  /// hole (a truncated window). Truncation and overflow describe one and the
  /// same gap, so a round reports at most once ([_reportReplayHole]); the
  /// round's end consumes the marker, so it cannot leak into a later round.
  final Set<String> _replayHoleReported = {};

  /// Session -> replay round whose window is currently being fetched. A new
  /// socket may take over the round while the old answer is still in flight;
  /// the generation value lets the old finally leave the new round alone.
  final Map<String, int> _replaying = {};

  /// Round-qualified sessions whose in-flight replay was superseded by an
  /// explicit `session.replay_gap`; their answer must not be applied.
  final Set<String> _replayAborted = {};

  String _replayRoundKey(String sessionId, int generation) =>
      '$generation\u0000$sessionId';

  /// Round counter for replay windows. A window belongs to the socket that
  /// started it: [close] and every [connect] invalidate the rounds in flight, so
  /// their completion can neither dispatch parked frames nor report a hole into
  /// a client that has already moved on (desktop `replayGeneration` in
  /// json-rpc-gateway.ts). A round only ever touches the session barrier it
  /// still owns (see [_fetchReplay]), which is what makes that guard exact.
  int _replayGeneration = 0;

  /// Server-process identity from `gateway.ready`. Seq counters live in the
  /// gateway process, so a restart resets them to 1 while this client still
  /// holds high watermarks — a change means the held numbers describe a
  /// numbering that no longer exists.
  String? _replayEpoch;

  final Map<int, _ConnectionClosedListener> _connectionClosedListeners = {};
  Completer<Map<String, dynamic>>? _gatewayReadyCompleter;
  Map<String, dynamic>? _gatewayReadyFrame;
  String? _gatewayReadyCanonical;
  JsonRpcError? _gatewayReadyFailure;
  bool _serverRequestsAdvertised = false;

  /// One profile-sensitive RPC may wait briefly for this socket's greeting.
  /// A greeting-less legacy socket must not pay that timeout per resume.
  bool _greetingWaitAttempted = false;

  /// The wire profile fixed by this socket's first `gateway.ready` frame.
  ///
  /// It is deliberately socket-scoped: a reconnect must re-learn the profile
  /// from the new greeting, and a deliberate [close] resets it to legacy.
  GatewayWireProfile _wireProfile = GatewayWireProfile.legacyDashboard;

  /// Last profile learned on this client. A reconnect reuses it until the new
  /// socket's greeting arrives, so the first resume on the replacement socket
  /// cannot briefly fall back to legacy parameters. A deliberate [close]
  /// clears it.
  GatewayWireProfile? _lastKnownWireProfile;

  /// Latest `execution_generation` seen for a runtime session. Updated from
  /// resume/create, `prompt.submit` receipts, and turn events; cleared with the
  /// socket because generations belong to the gateway process that issued them.
  final Map<String, int> _executionGenerations = {};

  /// Global stream listener (receives all untargeted events).
  StreamCallback? onStreamEvent;
  ServerRequestCallback? onServerRequest;
  ConnectionCallback? onConnectionChanged;
  void Function()? onConnectionClosed;
  GatewayReadyCallback? onGatewayReady;

  /// Called with the session id when a replay round could not deliver a
  /// hole-free stream, because the gap needs a history re-read to be repaired:
  /// either the gateway's ring no longer holds the whole gap (`truncated`), or
  /// the parked-frame buffer overflowed and a frame was evicted before it could
  /// be dispatched. Both are reported at most once per round; nothing else will
  /// repair the gap, so the caller must re-read history.
  void Function(String sessionId)? onReplayTruncated;

  factory WsClient(
    String baseUrl, {
    String? token,
    String? ticket,
    String? profile,
    Duration heartbeatInterval = defaultHeartbeatInterval,
    Duration heartbeatDeadline = defaultHeartbeatDeadline,
  }) {
    return WsClient._(
      baseUrl,
      token,
      ticket,
      profile,
      heartbeatInterval,
      heartbeatDeadline,
    );
  }

  WsClient._(
    this.baseUrl,
    this._token,
    this._ticket,
    this._profile,
    this.heartbeatInterval,
    this.heartbeatDeadline,
  );

  /// Keepalive cadence mirroring the desktop client
  /// (`apps/shared/src/json-rpc-channel.ts` DEFAULT_HEARTBEAT_*): a
  /// `gateway.ping` every 15s, dead-socket verdict after 45s of silence.
  static const defaultHeartbeatInterval = Duration(seconds: 15);
  static const defaultHeartbeatDeadline = Duration(seconds: 45);

  final Duration heartbeatInterval;
  final Duration heartbeatDeadline;
  Timer? _heartbeatTimer;
  int _heartbeatSeq = 0;
  int _lastLivenessMs = 0;

  /// Rotate the single-use credential the next [connect] dials with.
  ///
  /// A secured gateway mints one ticket per upgrade and consumes it there, so
  /// a reconnect has to dial with a fresh one. Rotating in place — instead of
  /// building a new client — is what keeps this instance's replay watermarks
  /// alive for the socket that comes back: they are per-instance state, and
  /// `session.events.since` (see [_fetchReplay]) can only name the gap this
  /// client already saw. A client that has never connected never needs this;
  /// the constructor's `ticket` is the first connect's credential.
  void rotateTicket(String ticket) {
    final trimmed = ticket.trim();
    if (trimmed.isEmpty) {
      throw ArgumentError('WebSocket ticket must not be blank');
    }
    _ticket = trimmed;
  }

  /// Connect to the WebSocket gateway.
  Future<void> connect() async {
    if (_connected) return;
    if (_channel != null) {
      throw StateError('A WebSocket connection is already in progress');
    }
    final generation = ++_connectionGeneration;
    // This socket starts a new replay round: rounds still in flight belong to
    // the socket they were asked on, and must not dispatch into this one.
    _replayGeneration++;
    _replayHold.clear();
    _replayHoldOverflowed.clear();
    _replayHoleReported.clear();
    _replayAborted.clear();
    _replaying.clear();
    _gatewayReadyFrame = null;
    _gatewayReadyCanonical = null;
    _gatewayReadyFailure = null;
    _serverRequestsAdvertised = false;
    _greetingWaitAttempted = false;
    _wireProfile = _lastKnownWireProfile ?? GatewayWireProfile.legacyDashboard;
    _executionGenerations.clear();
    final readyCompleter = Completer<Map<String, dynamic>>();
    _gatewayReadyCompleter = readyCompleter;
    // A transport can close before a caller starts waiting for gateway.ready.
    // Observe that error future immediately; the waiter still receives it.
    readyCompleter.future.ignore();
    final wsUrl = buildWebSocketUrl(baseUrl, token: _token, ticket: _ticket);
    final channel = IOWebSocketChannel.connect(Uri.parse(wsUrl));
    _channel = channel;
    channel.stream.listen(
      (message) => _handleMessage(message, generation),
      onError: (_) => _handleClosedConnection(generation),
      onDone: () {
        _handleClosedConnection(generation);
      },
    );
    try {
      await channel.ready.timeout(const Duration(seconds: 15));
      if (generation != _connectionGeneration || _channel != channel) {
        throw JsonRpcError(
          'connect',
          'Connection closed during WebSocket setup',
          reason: 'connection_closed',
        );
      }
      _connected = true;
      _startHeartbeat(generation);
      // Install this socket's replay barrier before any open observer can start
      // history reads (desktop does the same), and keep the fetch itself
      // fire-and-forget so connect latency is unchanged.
      _scheduleReplay(generation);
      try {
        onConnectionChanged?.call(true);
      } catch (_) {
        // Transport observers cannot turn a live socket into setup failure.
      }
    } catch (_) {
      _handleClosedConnection(generation);
      try {
        await channel.sink.close();
      } catch (_) {
        // Preserve the original setup failure after closing this exact socket.
      }
      rethrow;
    }
  }

  void _handleClosedConnection(int generation) {
    if (generation != _connectionGeneration) return;
    // Invalidate this socket before any completion or observer can enqueue
    // more work. Buffered callbacks from it now fail the generation guard.
    _connectionGeneration = generation + 1;
    _stopHeartbeat();
    final wasConnected = _connected || _channel != null;
    _connected = false;
    _channel = null;
    // Reject all pending request-response calls.
    for (var entry in _pending.values) {
      entry.timer?.cancel();
      if (!entry.completer.isCompleted) {
        entry.completer.completeError(
          JsonRpcError(
            entry.method,
            'Desktop gateway connection closed',
            reason: 'connection_closed',
          ),
        );
      }
    }
    _pending.clear();
    final closeError =
        _gatewayReadyFailure ??
        JsonRpcError(
          'gateway.ready',
          'Connection closed before gateway.ready',
          reason: 'connection_closed',
        );
    _gatewayReadyFailure = closeError;
    _gatewayReadyFrame = null;
    _gatewayReadyCanonical = null;
    _wireProfile = _lastKnownWireProfile ?? GatewayWireProfile.legacyDashboard;
    _executionGenerations.clear();
    final ready = _gatewayReadyCompleter;
    if (ready != null && !ready.isCompleted) {
      ready.completeError(closeError);
    }
    _gatewayReadyCompleter = null;
    final listenersToNotify = _connectionClosedListeners.entries
        .where((entry) => entry.value.generation == generation)
        .map((entry) => entry.value.callback)
        .toList(growable: false);
    _connectionClosedListeners.removeWhere(
      (_, listener) => listener.generation == generation,
    );
    _streams.clear();
    _sessionStreams.clear();
    for (final listener in listenersToNotify) {
      try {
        listener();
      } catch (_) {
        // One watcher cannot prevent the remaining close cleanup.
      }
    }
    if (wasConnected) {
      try {
        onConnectionClosed?.call();
      } catch (_) {
        // Cleanup observers cannot keep a rejected socket logically active.
      }
      try {
        onConnectionChanged?.call(false);
      } catch (_) {
        // Observer failures cannot keep a rejected socket logically active.
      }
    }
  }

  int _addConnectionClosedListener(void Function() callback) {
    final token = _nextConnectionClosedListenerToken++;
    _connectionClosedListeners[token] = _ConnectionClosedListener(
      _connectionGeneration,
      callback,
    );
    return token;
  }

  void _removeConnectionClosedListener(int token) {
    _connectionClosedListeners.remove(token);
  }

  /// Keepalive loop mirroring the desktop `JsonRpcChannel.startHeartbeat`.
  /// Every [heartbeatInterval] sends a `gateway.ping` (answered cheaply on
  /// the gateway's WS reader thread, even while every agent is mid-turn);
  /// if nothing has been received for [heartbeatDeadline] the socket is
  /// declared half-open and torn down, which starts the owner's reconnect
  /// instead of leaving later RPCs parked on a dead pipe.
  void _startHeartbeat(int generation) {
    _stopHeartbeat();
    if (heartbeatInterval.inMilliseconds <= 0 ||
        heartbeatDeadline.inMilliseconds <= 0) {
      return;
    }
    _lastLivenessMs = DateTime.now().millisecondsSinceEpoch;
    _heartbeatTimer = Timer.periodic(heartbeatInterval, (_) {
      if (generation != _connectionGeneration || !_connected) return;
      final silenceMs = DateTime.now().millisecondsSinceEpoch - _lastLivenessMs;
      if (silenceMs >= heartbeatDeadline.inMilliseconds) {
        // Half-open socket (phone slept, NAT dropped the mapping, proxy
        // died): close it so the close path rejects pending calls and the
        // owner can reconnect on a fresh ticket. 4000 = private close
        // code (the channel rejects 1001).
        _channel?.sink.close(4000, 'heartbeat timeout');
        _handleClosedConnection(generation);
        return;
      }
      _heartbeatSeq++;
      try {
        _channel?.sink.add(
          jsonEncode({
            'jsonrpc': '2.0',
            'id': 'heartbeat-$_heartbeatSeq',
            'method': 'gateway.ping',
            'params': <String, dynamic>{},
          }),
        );
      } catch (_) {
        _channel?.sink.close(4000, 'heartbeat send failed');
        _handleClosedConnection(generation);
      }
    });
  }

  void _stopHeartbeat() {
    _heartbeatTimer?.cancel();
    _heartbeatTimer = null;
  }

  /// Produces the gateway `/api/ws` URL. Secured Desktop gateways use a
  /// single-use ticket; insecure legacy gateways still use a session token.
  static String buildWebSocketUrl(
    String baseUrl, {
    String? token,
    String? ticket,
  }) {
    final socketBase = baseUrl
        .replaceFirst('http://', 'ws://')
        .replaceFirst('https://', 'wss://');
    final uri = Uri.parse('$socketBase/api/ws');
    final credential = ticket?.trim().isNotEmpty == true
        ? {'ticket': ticket!.trim()}
        : token?.trim().isNotEmpty == true
        ? {'token': token!.trim()}
        : const <String, String>{};
    return uri.replace(queryParameters: credential).toString();
  }

  /// Adds the connection's Hermes profile to a JSON-RPC params map.
  ///
  /// A machine-level `hermes dashboard` / `hermes serve` hosts every profile
  /// on the machine and scopes each RPC by `params['profile']`
  /// (`_profile_db` / `_profile_scoped` on the server; `session.create` and
  /// `session.resume` store it on the session so later turns re-bind to that
  /// profile's home). The socket URL carries no profile. Hermes Desktop sends
  /// the field on every scoped request, so this does the same. A blank
  /// profile sends nothing and the server keeps its own default; a caller that
  /// already set `profile` wins.
  static Map<String, dynamic> withProfile(
    Map<String, dynamic> params,
    String? profile,
  ) {
    final name = profile?.trim() ?? '';
    if (name.isEmpty || params.containsKey('profile')) return params;
    return <String, dynamic>{...params, 'profile': name};
  }

  /// Handle inbound messages.
  void _handleMessage(dynamic msg, int generation) {
    if (generation != _connectionGeneration) return;
    // Any inbound frame proves the socket is alive ('any-inbound' liveness,
    // matching the desktop channel): streaming events keep the heartbeat
    // deadline reset even if the pong for one ping raced past it.
    _lastLivenessMs = DateTime.now().millisecondsSinceEpoch;
    try {
      Map<String, dynamic> data;
      if (msg is String) {
        data = jsonDecode(msg) as Map<String, dynamic>;
      } else if (msg is Map<String, dynamic>) {
        data = msg;
      } else {
        return;
      }

      final id = data['id'];
      final method = data['method'] as String?;
      final params = data['params'];

      // JSON-RPC is peer-to-peer. Hermes uses string IDs (`srq-...`) for
      // server→client requests so they cannot collide with our integer IDs.
      // Route these before the normal response path; treating them as an
      // unknown response silently drops clarify/approval/secret prompts.
      if (id is String && method != null && method != 'event') {
        _deliverServerRequest(
          id,
          method,
          params is Map<String, dynamic> ? params : const {},
        );
        return;
      }

      // Server-pushed events have the JSON-RPC method `event` and carry their
      // actual type/session/payload inside params.
      if (method == 'event' && id == null && params is Map<String, dynamic>) {
        if (params['type'] == 'gateway.ready') {
          _handleGatewayReady(data, generation);
          _advertiseServerRequestSupport();
          return;
        }
        final event = parseGatewayEvent(params);
        if (event != null) {
          if (event.type == 'session.replay_gap') {
            final gapSessionId = event.sessionId;
            if (gapSessionId != null && gapSessionId.isNotEmpty) {
              _rememberSessionReplayEpoch(
                gapSessionId,
                event.data['replay_epoch'],
              );
              _clearReplayState(gapSessionId);
              _abortReplayRound(gapSessionId);
              _reportReplayHole(gapSessionId);
              // A gap is a one-shot event, not a replay round: do not leave
              // its marker behind to swallow a second gap on this socket.
              _replayHoleReported.remove(
                _replayRoundKey(gapSessionId, _replayGeneration),
              );
            }
            return;
          }
          final rawGeneration = event.data['execution_generation'];
          final eventSessionId = event.sessionId;
          if (eventSessionId != null && rawGeneration is num) {
            _executionGenerations[eventSessionId] = rawGeneration.toInt();
          }
          final sessionId = event.sessionId;
          if (sessionId != null &&
              event.seq != null &&
              _replaying[sessionId] == _replayGeneration) {
            // This session's replay window is still in flight: park the frame
            // so it dispatches after the replayed gap instead of advancing the
            // watermark past events that are about to be delivered.
            _holdReplayFrame(sessionId, event);
            return;
          }
          if (_passSeqGate(event)) _deliverEvent(event);
        }
        return;
      }

      // Response to a request (has id, may have method for streaming completion)
      if (id != null) {
        final pending = _pending[id];
        if (pending != null) {
          _pending.remove(id);
          pending.timer?.cancel();
          if (method == null || params == null) {
            _streams.remove(id);
          }
          pending.completer.complete(data);
          // Internal request state is terminal before observers see the final
          // stream event. Observer failures cannot retain a pending request.
          if (method != null && params != null) {
            _dispatchStreamEvent(
              id,
              method,
              params is Map<String, dynamic> ? params : {},
            );
          }
          return;
        }
      }
    } catch (_) {
      // Ignore parse errors
    }
  }

  void _advertiseServerRequestSupport() {
    // Never claim support unless this socket can actually route the requests.
    // A recovery socket without a handler would otherwise make the gateway
    // send prompts that this client immediately rejects with -32601.
    if (_serverRequestsAdvertised || onServerRequest == null) return;
    _serverRequestsAdvertised = true;
    // This method is connection-scoped, not profile-scoped. Older gateways
    // answer -32601; deliberately ignore that response so they keep working.
    unawaited(
      send('client.capabilities', const {
        'server_requests': true,
      }, includeProfile: false).then<void>((_) {}, onError: (_, _) {}),
    );
  }

  void _deliverServerRequest(
    String id,
    String method,
    Map<String, dynamic> params, {
    bool replayed = false,
  }) {
    final request = GatewayServerRequest._(
      id: id,
      method: method,
      params: Map<String, dynamic>.from(params),
      replayed: replayed,
      respond: (result) => _sendServerResponse(id, result: result),
      fail: (code, message) =>
          _sendServerResponse(id, error: {'code': code, 'message': message}),
    );
    final listener = onServerRequest;
    if (listener == null) {
      request.fail(-32601, 'no handler for server request: $method');
      return;
    }
    try {
      if (!listener(request)) {
        request.fail(-32601, 'no handler for server request: $method');
      }
    } catch (_) {
      request.fail(-32603, 'server request handler crashed: $method');
    }
  }

  /// Re-deliver unanswered requests returned by `session.resume` or event
  /// replay after the caller has restored its runtime-to-local session map.
  void deliverOpenRequests(Iterable<dynamic> snapshots) {
    for (final raw in snapshots) {
      if (raw is! Map) continue;
      final entry = Map<String, dynamic>.from(raw);
      final id = entry['id'];
      final method = entry['method'];
      final rawParams = entry['params'];
      if (id is! String || method is! String) continue;
      _deliverServerRequest(
        id,
        method,
        rawParams is Map ? Map<String, dynamic>.from(rawParams) : const {},
        replayed: true,
      );
    }
  }

  bool _sendServerResponse(
    String id, {
    Map<String, dynamic>? result,
    Map<String, dynamic>? error,
  }) {
    final channel = _channel;
    if (channel == null || channel.closeCode != null) return false;
    channel.sink.add(
      jsonEncode({
        'jsonrpc': '2.0',
        'id': id,
        if (error != null) 'error': error else 'result': result ?? const {},
      }),
    );
    return true;
  }

  void _handleGatewayReady(Map<String, dynamic> data, int generation) {
    if (generation != _connectionGeneration) return;
    final frame = _deepFreezeJsonMap(data);
    final canonical = _canonicalJson(frame);
    final pinned = _gatewayReadyCanonical;
    if (pinned == null) {
      _gatewayReadyCanonical = canonical;
      _gatewayReadyFrame = frame;
      _wireProfile = wireProfileFromReady(frame);
      _lastKnownWireProfile = _wireProfile;
      // The greeting names the gateway process's seq numbering. Adopt it here,
      // on the frame this socket is pinned to, before the replay fetch decides
      // what to ask for.
      _adoptReplayEpoch(frame);
      final ready = _gatewayReadyCompleter;
      if (ready != null && !ready.isCompleted) ready.complete(frame);
      try {
        onGatewayReady?.call(frame);
      } catch (_) {
        // Capability observers cannot change the pinned socket authority.
      }
      return;
    }
    if (pinned == canonical) return;

    _gatewayReadyFailure = JsonRpcError(
      'gateway.ready',
      'Gateway ready frame changed on the active connection',
      reason: 'gateway_ready_drift',
    );
    final channel = _channel;
    _handleClosedConnection(generation);
    channel?.sink.close();
  }

  /// Parse one server-pushed `event` frame's params into a [StreamEvent], or
  /// null when the frame carries no usable type. Live and replayed frames are
  /// parsed here, so handlers cannot tell one from the other.
  static StreamEvent? parseGatewayEvent(Map<String, dynamic> params) {
    final rawType = params['type'];
    if (rawType is! String || rawType.isEmpty) return null;
    final payload = params['payload'];
    final data = payload is Map<String, dynamic>
        ? Map<String, dynamic>.from(payload)
        : <String, dynamic>{};
    final sessionCandidates = <Object?>[params['session_id'], params['sid']];
    String? sessionId;
    for (final candidate in sessionCandidates) {
      if (candidate is String &&
          candidate.isNotEmpty &&
          candidate.length <= 256 &&
          candidate.trim() == candidate &&
          !candidate.codeUnits.any(
            (unit) => unit < 32 || unit >= 127 && unit <= 159,
          )) {
        sessionId = candidate;
        break;
      }
    }
    if (sessionId != null && sessionId.isNotEmpty) {
      data['session_id'] = sessionId;
    }
    final rawTurnId = params['turn_id'];
    final rawSeq = params['seq'];
    final rawMessageId = params['message_id'];
    final turnId =
        rawTurnId is String &&
            rawTurnId.isNotEmpty &&
            rawTurnId.length <= 256 &&
            rawTurnId.trim() == rawTurnId &&
            !rawTurnId.codeUnits.any(
              (unit) => unit < 32 || unit >= 127 && unit <= 159,
            )
        ? rawTurnId
        : null;
    final messageId =
        rawMessageId is String &&
            rawMessageId.isNotEmpty &&
            rawMessageId.length <= 256 &&
            rawMessageId.trim() == rawMessageId &&
            !rawMessageId.codeUnits.any(
              (unit) => unit < 32 || unit >= 127 && unit <= 159,
            )
        ? rawMessageId
        : null;
    return StreamEvent(
      type: rawType,
      data: data,
      isComplete:
          rawType == 'message.complete' ||
          rawType == 'error' ||
          rawType == 'turn.end' ||
          rawType == 'turn.error',
      sessionId: sessionId,
      turnId: turnId,
      seq: rawSeq is int && rawSeq > 0 ? rawSeq : null,
      messageId: messageId,
      envelope: params,
    );
  }

  /// Wait for the capability-bearing greeting emitted by this exact socket.
  Future<Map<String, dynamic>> waitForGatewayReady({
    Duration timeout = const Duration(seconds: 15),
  }) {
    final failure = _gatewayReadyFailure;
    if (failure != null) return Future<Map<String, dynamic>>.error(failure);
    final frame = _gatewayReadyFrame;
    if (frame != null) return Future<Map<String, dynamic>>.value(frame);
    final ready = _gatewayReadyCompleter;
    if (ready == null) {
      throw StateError('connect must run before waiting for gateway.ready');
    }
    return ready.future.timeout(timeout);
  }

  /// Dispatch a server-pushed event to registered listeners.
  ///
  /// The single delivery path for live AND replayed frames: replay must not
  /// grow a second fan-out that could drift from this one.
  void _deliverEvent(StreamEvent event) {
    try {
      onStreamEvent?.call(event);
    } catch (_) {
      // Global observers cannot block the session-scoped listener chain.
    }
    final sessionId = event.sessionId;
    if (sessionId == null || sessionId.isEmpty) return;
    final listeners = _sessionStreams[sessionId];
    if (listeners == null) return;
    for (final listener in List<StreamCallback>.from(listeners)) {
      try {
        listener(event);
      } catch (_) {
        // One session observer cannot block other listeners or cleanup.
      }
    }
  }

  /// Bound on live frames parked per session while its replay is in flight.
  /// The hold only lives for one replay request; a pathological stream must not
  /// grow it without limit, so the oldest parked frame is dropped first — and
  /// that eviction is reported, since a dropped frame leaves a seq hole in the
  /// dispatched stream that nothing but a history re-read can repair.
  static const _maxReplayHoldPerSession = 256;

  /// Bound on the turn-scoped watermarks ([_lastSeenTurnSeq]). A turn's
  /// watermark only matters while that turn is live — recovery reconciles per
  /// turn and the gateway never renumbers a finished one — so evicting the
  /// oldest turn is safe. It keeps a long-lived client from holding one entry
  /// per turn ever seen (64 matches `GatewayTurnJournal.maxBindings`).
  static const _maxTurnWatermarks = 64;

  /// Replay is an optimization over a lossy reconnect: a window that outlives
  /// its socket (a hung session) is abandoned, not waited on.
  static const _replayRequestTimeout = Duration(seconds: 10);

  /// Seq gate shared by live and replayed frames: true when [event] advances
  /// its session's watermark. A frame without a session id or without a seq has
  /// no ordering contract to violate and always passes (legacy gateways,
  /// session-less global events).
  ///
  /// Frames carrying a `turn_id` are gated inside that turn's own numbering
  /// (see [_lastSeenTurnSeq]) — only frames with no turn scope, which is what
  /// the gateway's transport stream emits, move the per-session watermark that
  /// [fetchReplay] sends as `last_seen`.
  bool _passSeqGate(StreamEvent event) {
    final sessionId = event.sessionId;
    _rememberSessionReplayEpoch(
      sessionId,
      event.envelope['replay_epoch'] ?? event.data['replay_epoch'],
    );
    final seq = event.seq;
    if (sessionId == null || sessionId.isEmpty || seq == null) return true;
    final turnId = event.turnId;
    if (turnId != null && turnId.isNotEmpty) {
      final key = '$sessionId\u0000$turnId';
      final last = _lastSeenTurnSeq[key];
      if (last == null && _lastSeenTurnSeq.length >= _maxTurnWatermarks) {
        // A new turn while the map is full: drop the oldest turn's watermark,
        // which is the one least likely to still be reconciling.
        _lastSeenTurnSeq.remove(_lastSeenTurnSeq.keys.first);
      }
      if (seq <= (last ?? 0)) return false;
      _lastSeenTurnSeq[key] = seq;
      return true;
    }
    if (seq <= (_lastSeenSeq[sessionId] ?? 0)) return false;
    _lastSeenSeq[sessionId] = seq;
    return true;
  }

  /// Park one live frame while its session's replay window is in flight.
  void _holdReplayFrame(String sessionId, StreamEvent event) {
    final key = _replayRoundKey(sessionId, _replayGeneration);
    final held = _replayHold.putIfAbsent(key, () => <StreamEvent>[]);
    if (held.length >= _maxReplayHoldPerSession) {
      // Bounded hold: the oldest frame goes. Its seq is never delivered, so the
      // flush that follows will jump it — remember the hole for the round so the
      // caller is told to re-read history instead of trusting the watermarks.
      _replayHoldOverflowed.add(key);
      held.removeAt(0);
    }
    held.add(event);
  }

  /// Release this session's parked frames in arrival order, through the same
  /// seq gate: frames the replay window already delivered stay dropped. Reports
  /// the round's hole, if any, once the surviving frames are out.
  void _flushReplayHold(
    String sessionId,
    int generation, {
    bool reportOverflow = true,
  }) {
    final key = _replayRoundKey(sessionId, generation);
    final held = _replayHold.remove(key);
    final overflowed = _replayHoldOverflowed.remove(key);
    if (held != null) {
      for (final event in held) {
        if (generation != _replayGeneration) {
          _discardReplayHold(sessionId, generation);
          return;
        }
        if (_passSeqGate(event)) _deliverEvent(event);
      }
    }
    if (overflowed && reportOverflow) {
      _reportReplayHole(sessionId, generation: generation);
    }
    // This round is over: a later round starts from a clean slate.
    _replayHoleReported.remove(key);
  }

  /// Drop this session's parked frames without dispatching or reporting them.
  /// The round that parked them belongs to a socket that has been torn down or
  /// replaced, so its frames died with it; whatever was truly missed is asked
  /// for again from the watermark they never advanced.
  void _discardReplayHold(String sessionId, int generation) {
    final key = _replayRoundKey(sessionId, generation);
    _replayHold.remove(key);
    _replayHoldOverflowed.remove(key);
    _replayHoleReported.remove(key);
    _replayAborted.remove(key);
  }

  /// Mark the in-flight round for [sessionId] as superseded so its answer
  /// cannot re-dispatch a window after an explicit gap cleared the watermarks.
  void _abortReplayRound(String sessionId) {
    final generation = _replaying.remove(sessionId);
    if (generation == null) return;
    _replayAborted.add(_replayRoundKey(sessionId, generation));
    // Frames already parked for this round are live frames received before
    // the gap. The gap makes the replay answer unusable, not those frames:
    // flush them now so the new watermark can continue from them. Frames
    // arriving after this point see no barrier and dispatch normally.
    // The gap path reports its own hole immediately; an overflow report here
    // would make the same gap re-read history twice.
    _flushReplayHold(sessionId, generation, reportOverflow: false);
  }

  /// Tell the caller this session's stream has a hole no replay covered, so
  /// history has to be re-read. At most one report per round: a truncated window
  /// reports as it is skipped, a hold overflow reports at flush, and both mean
  /// the same thing. Observer failures cannot break the replay teardown.
  void _reportReplayHole(String sessionId, {int? generation}) {
    final key = _replayRoundKey(sessionId, generation ?? _replayGeneration);
    if (!_replayHoleReported.add(key)) return;
    try {
      onReplayTruncated?.call(sessionId);
    } catch (_) {
      // A hole observer cannot break the replay teardown.
    }
  }

  /// Record the gateway's replay epoch. A change means the gateway restarted
  /// and reset its in-process seq counters. Only sessions that have never
  /// reported their session-local epoch need their cursors dropped: a
  /// canonical session keeps its own numbering across a gateway restart.
  void _adoptReplayEpoch(Map<String, dynamic> readyFrame) {
    final params = readyFrame['params'];
    final payload = params is Map ? params['payload'] : null;
    final raw = payload is Map ? payload['replay_epoch'] : null;
    final epoch = raw is String ? raw.trim() : '';
    if (epoch.isEmpty || epoch == _replayEpoch) return;
    final changed = _replayEpoch != null;
    _replayEpoch = epoch;
    if (changed) {
      final sessionIds = <String>{..._lastSeenSeq.keys};
      for (final key in _lastSeenTurnSeq.keys) {
        final separator = key.indexOf('\u0000');
        if (separator > 0) sessionIds.add(key.substring(0, separator));
      }
      for (final sessionId in sessionIds) {
        if (!_sessionReplayEpochs.containsKey(sessionId)) {
          _clearReplayState(sessionId);
        }
      }
    }
  }

  /// Start this socket's replay window once its greeting has been folded in.
  ///
  /// `gateway.ready` carries `replay_epoch`, and adopting a *changed* epoch
  /// clears every watermark — so the fetch must not decide what to ask for
  /// before that frame has been processed, whatever order the handshake and the
  /// greeting arrive in (the greeting can beat `connect()`'s own completion).
  void _scheduleReplay(int generation) {
    unawaited(_replayWhenGreeted(generation));
  }

  Future<void> _replayWhenGreeted(int generation) async {
    if (_gatewayReadyFrame == null) {
      try {
        await waitForGatewayReady();
      } catch (_) {
        // Closed before its greeting: this socket has nothing to resume.
        return;
      }
    }
    if (generation != _connectionGeneration) return;
    try {
      await _fetchReplay();
    } catch (_) {
      // Replay is best-effort and can never fail a live connection.
    }
  }

  /// After a reconnect, ask the gateway to replay every event newer than our
  /// per-session watermarks (mirrors `fetchReplay` in the desktop
  /// json-rpc-gateway.ts). Replayed frames run through the SAME gate and
  /// delivery path as live ones, so de-duplication and ordering are shared.
  Future<void> _fetchReplay() async {
    if (_lastSeenSeq.isEmpty) return;
    // Snapshot: each window updates the watermark it is catching up.
    final entries = List<MapEntry<String, int>>.from(_lastSeenSeq.entries);
    final pending = <Future<void>>[];
    for (final entry in entries) {
      // Exactly one `session.events.since` per session per reconnect. A round
      // left over from an older socket is superseded rather than allowed to
      // block the new socket's catch-up.
      if (_replaying[entry.key] == _replayGeneration) continue;
      _replaying[entry.key] = _replayGeneration;
      pending.add(
        _fetchSessionReplay(
          entry.key,
          entry.value,
          generation: _replayGeneration,
        ),
      );
    }
    if (pending.isEmpty) return;
    // A hung session must not hold another one's replay: ask in parallel.
    await Future.wait(pending);
  }

  Future<void> _fetchSessionReplay(
    String sessionId,
    int lastSeen, {
    int? generation,
  }) async {
    // This window belongs to the round (and so to the socket) that started it.
    // [close] and the next [connect] bump the generation: a round whose
    // generation is gone must neither dispatch nor report anything, because the
    // client it would report to has moved on.
    final replayGeneration = generation ?? _replayGeneration;
    final roundKey = _replayRoundKey(sessionId, replayGeneration);
    try {
      final sessionEpoch = _sessionReplayEpochs[sessionId];
      final request = <String, dynamic>{
        'session_id': sessionId,
        'last_seen': lastSeen,
      };
      if (sessionEpoch != null && sessionEpoch.isNotEmpty) {
        request['replay_epoch'] = sessionEpoch;
      }
      final response = await send(
        'session.events.since',
        request,
        timeout: _replayRequestTimeout,
      );
      if (replayGeneration != _replayGeneration) return;
      final rawResult = response['result'];
      if (response['error'] != null || rawResult is! Map) return;
      final result = Map<String, dynamic>.from(rawResult);
      final openRequests = result['open_requests'];
      if (openRequests is List) {
        // Replay answers carry prompts raised while this socket was down. They
        // are needed before any epoch/truncation/abort early return below: a
        // skipped gap must not also hide a human prompt.
        deliverOpenRequests(openRequests);
      }
      if (_replayAborted.contains(roundKey)) return;
      final sessionAnswerEpoch =
          result['replay_epoch']?.toString().trim() ?? '';
      final processAnswerEpoch = result['epoch']?.toString().trim() ?? '';
      if (sessionAnswerEpoch.isNotEmpty) {
        final previous = _sessionReplayEpochs[sessionId];
        if (previous != null && previous != sessionAnswerEpoch) {
          _clearReplayState(sessionId);
          _sessionReplayEpochs[sessionId] = sessionAnswerEpoch;
          _reportReplayHole(sessionId, generation: replayGeneration);
          return;
        }
        _sessionReplayEpochs[sessionId] = sessionAnswerEpoch;
      } else if (processAnswerEpoch.isNotEmpty &&
          !_sessionReplayEpochs.containsKey(sessionId)) {
        if (_replayEpoch == null) {
          _replayEpoch = processAnswerEpoch;
        } else if (processAnswerEpoch != _replayEpoch) {
          // Legacy gateways number sequentially per process. A changed process
          // epoch invalidates every legacy cursor; canonical sessions keep
          // their own epoch and are left alone.
          _replayEpoch = processAnswerEpoch;
          for (final sid in List<String>.of(_lastSeenSeq.keys)) {
            if (!_sessionReplayEpochs.containsKey(sid)) {
              _clearReplayState(sid);
            }
          }
          return;
        }
      }
      if (result['snapshot_required'] == true) {
        // The retained tail is insufficient. Drop this session's cursor (both
        // seq spaces) and report the hole; keep the epoch so the next request
        // is not treated as epoch-less.
        _clearReplayState(sessionId);
        if (sessionAnswerEpoch.isNotEmpty) {
          _sessionReplayEpochs[sessionId] = sessionAnswerEpoch;
        }
        _reportReplayHole(sessionId, generation: replayGeneration);
        return;
      }
      if (result['truncated'] == true) {
        // The ring evicted part of the gap: the retained tail has a hole
        // (missing message prefix, tool state or terminal frame), so skip the
        // whole window and let the caller re-read history instead.
        _skipTruncatedWindow(sessionId, result, generation: replayGeneration);
        return;
      }
      final rawEvents = result['events'];
      if (rawEvents is! List) return;
      for (final rawEvent in rawEvents) {
        // A frame handler can close the client or replace its socket while a
        // window is being applied: the rest of that window died with it.
        if (replayGeneration != _replayGeneration) return;
        if (_replayAborted.contains(roundKey)) return;
        if (rawEvent is! Map) continue;
        // Built exactly like a live frame, `isComplete` included, so handlers
        // cannot tell a replayed event from a streamed one.
        final event = parseGatewayEvent(Map<String, dynamic>.from(rawEvent));
        if (event == null) continue;
        if (_passSeqGate(event)) _deliverEvent(event);
      }
    } catch (_) {
      // An older gateway answers -32601, a dropped socket rejects the call, a
      // hung one times out: none of it is worth surfacing, and the next
      // reconnect retries.
    } finally {
      // Frames parked for this session wait for the window above, so they flush
      // only once it has been applied (or abandoned) — never before the gap.
      if (_replaying[sessionId] == replayGeneration) {
        _replaying.remove(sessionId);
      }
      final aborted = _replayAborted.remove(roundKey);
      if (!aborted && replayGeneration == _replayGeneration) {
        _flushReplayHold(sessionId, replayGeneration);
      } else {
        // The socket this window belongs to was torn down or replaced while the
        // answer was in flight, or an explicit gap superseded it: its parked
        // frames died with it, and a newer round owns whatever is left to catch
        // up on.
        _discardReplayHold(sessionId, replayGeneration);
      }
    }
  }

  /// Advance the watermark past a truncated replay window without dispatching
  /// any of it, so the holed frames stay gone and only genuinely newer ones
  /// land. Reports the skip so the caller can re-read history.
  void _skipTruncatedWindow(
    String sessionId,
    Map<String, dynamic> result, {
    int? generation,
  }) {
    var head = _lastSeenSeq[sessionId] ?? 0;
    final latest = result['latest_seq'];
    if (latest is int && latest > head) head = latest;
    final rawEvents = result['events'];
    if (rawEvents is List) {
      for (final rawEvent in rawEvents) {
        if (rawEvent is! Map) continue;
        final seq = rawEvent['seq'];
        if (seq is int && seq > head) head = seq;
      }
    }
    _lastSeenSeq[sessionId] = head;
    _reportReplayHole(sessionId, generation: generation);
  }

  /// Dispatch a streaming event to a specific request's subscribers.
  void _dispatchStreamEvent(int id, String type, Map<String, dynamic> data) {
    final listeners = _streams.remove(id);
    if (listeners == null) return;
    final event = StreamEvent(
      type: type,
      data: data,
      isComplete: type == 'done' || type == 'error',
    );
    for (final listener in List<StreamCallback>.from(listeners)) {
      try {
        listener(event);
      } catch (_) {
        // Stream observers run only after internal completion and cleanup.
      }
    }
  }

  /// Reads the gateway's slash-command catalogue for [sessionId], or the
  /// profile default when the session is not bound yet.
  Future<SlashCommandCatalog> commandsCatalog(String? sessionId) async {
    final response = await send('commands.catalog', {'session_id': ?sessionId});
    final error = response['error'];
    if (error != null) {
      throw _gatewayResponseError(
        'commands.catalog',
        error,
        fallbackMessage: 'Gateway command catalogue failed',
      );
    }
    return SlashCommandCatalog.fromResult(response['result']);
  }

  /// Runs one slash command server-side. Never retried: the server owns the
  /// effects. [onSent] fires after the request is written.
  Future<SlashCommandResult> slashExec(
    String sessionId,
    String command, {
    void Function()? onSent,
  }) async {
    final response = await send('slash.exec', {
      'session_id': sessionId,
      'command': command,
    }, onSent: onSent);
    final error = response['error'];
    if (error != null) {
      throw _gatewayResponseError(
        'slash.exec',
        error,
        fallbackMessage: 'Gateway slash command failed',
      );
    }
    return SlashCommandResult.fromResult(response['result']);
  }

  /// Send a JSON-RPC method call and wait for response.
  Future<Map<String, dynamic>> send(
    String method,
    Map<String, dynamic> params, {
    Duration timeout = const Duration(seconds: 30),
    void Function()? onSent,
    bool includeProfile = true,
  }) async {
    if (!_connected || _channel == null) {
      throw Exception('Not connected');
    }

    final id = _nextId++;
    final completer = Completer<Map<String, dynamic>>();
    final timer = Timer(timeout, () {
      _pending.remove(id);
      if (!completer.isCompleted) {
        completer.completeError(JsonRpcError(method, 'Timeout'));
      }
    });

    _pending[id] = _Pending(method, completer, timer);
    try {
      _channel!.sink.add(
        jsonEncode({
          'jsonrpc': '2.0',
          'method': method,
          'params': includeProfile ? withProfile(params, _profile) : params,
          'id': id,
        }),
      );
    } catch (_) {
      timer.cancel();
      _pending.remove(id);
      rethrow;
    }
    try {
      onSent?.call();
    } catch (_) {
      // A local observer must not turn a successfully emitted RPC into an
      // apparent transport failure.
    }
    return completer.future;
  }

  /// Send a JSON-RPC method call and receive streaming events.
  /// Returns the final response when the stream completes.
  Future<Map<String, dynamic>> sendStreaming(
    String method,
    Map<String, dynamic> params, {
    StreamCallback? onEvent,
    Duration timeout = const Duration(seconds: 120),
  }) async {
    if (!_connected || _channel == null) {
      throw Exception('Not connected');
    }

    final id = _nextId++;
    if (onEvent != null) {
      _streams[id] = [onEvent];
    }
    final completer = Completer<Map<String, dynamic>>();
    final timer = Timer(timeout, () {
      _pending.remove(id);
      _streams.remove(id);
      if (!completer.isCompleted) {
        completer.completeError(JsonRpcError(method, 'Timeout'));
      }
    });

    _pending[id] = _Pending(method, completer, timer);
    _channel!.sink.add(
      jsonEncode({
        'jsonrpc': '2.0',
        'method': method,
        'params': withProfile(params, _profile),
        'id': id,
      }),
    );
    return completer.future;
  }

  /// Sends `prompt.submit`, then waits for the gateway's terminal turn event.
  /// The RPC acknowledgement only confirms that the turn was accepted; it is
  /// not the end of streamed model output.
  Future<void> submitPrompt(
    String message, {
    required String sessionId,
    required StreamCallback onEvent,
    void Function()? onSent,
    List<RemoteImageAttachment>? attachments,
    Duration timeout = const Duration(minutes: 10),
  }) async {
    final completion = Completer<void>();
    final terminalFuture = completion.future;
    // A close before the RPC acknowledgement rejects both the pending request
    // and this terminal watcher. Observe the secondary future immediately so
    // the request error remains the single surfaced failure.
    terminalFuture.ignore();
    late final StreamCallback listener;
    Timer? timer;
    // A replay window can carry the previous turn's terminal frame. Ignore
    // terminal frames until this prompt has actually been written, and ignore
    // generations older than the one the receipt names.
    var receiptSeen = false;
    int? acceptedGeneration;
    final closeListenerToken = _addConnectionClosedListener(() {
      if (!completion.isCompleted) {
        completion.completeError(
          JsonRpcError(
            'prompt.submit',
            'Desktop gateway connection closed',
            reason: 'connection_closed',
          ),
        );
      }
    });

    listener = (event) {
      if (event.isComplete && !completion.isCompleted) {
        if (!receiptSeen) return;
        final rawGeneration = event.data['execution_generation'];
        final eventGeneration = rawGeneration is num
            ? rawGeneration.toInt()
            : null;
        if (acceptedGeneration != null &&
            eventGeneration != null &&
            eventGeneration < acceptedGeneration) {
          return;
        }
        if (event.type == 'error' || event.type == 'turn.error') {
          completion.completeError(
            JsonRpcError(
              'prompt.submit',
              event.data['message']?.toString() ?? 'Gateway turn failed',
            ),
          );
        } else {
          completion.complete();
        }
      }
      try {
        onEvent(event);
      } catch (_) {
        // Terminal state and other session listeners remain authoritative.
      }
    };

    final listeners = _sessionStreams.putIfAbsent(sessionId, () => []);
    listeners.add(listener);
    timer = Timer(timeout, () {
      if (!completion.isCompleted) {
        completion.completeError(JsonRpcError('prompt.submit', 'Timeout'));
      }
    });

    try {
      final params = <String, dynamic>{
        'session_id': sessionId,
        'text': message,
      };
      if (_wireProfile == GatewayWireProfile.authority) {
        // The authority admitter keys the admission on submission_id; without
        // it the RPC is rejected as invalid_params before the turn starts.
        params['submission_id'] = const Uuid().v4();
        if (attachments != null && attachments.isNotEmpty) {
          // Explicit attachments are the authority contract that avoids the
          // legacy staged-image queue. `runtime.describe` (called before image
          // upload) negotiates this explicit-attachments profile on 1.0.0.
          params['attachments'] = [
            for (final attachment in attachments)
              {
                'path': attachment.path,
                'mime': attachment.mime ?? 'application/octet-stream',
              },
          ];
        }
      }
      final response = await send('prompt.submit', params, onSent: onSent);
      final error = response['error'];
      if (error != null) {
        throw _gatewayResponseError(
          'prompt.submit',
          error,
          fallbackMessage: 'Unknown error',
        );
      }
      final receipt = response['result'];
      receiptSeen = true;
      if (receipt is Map) {
        final rawGeneration = receipt['execution_generation'];
        if (rawGeneration is num) {
          acceptedGeneration = rawGeneration.toInt();
          _executionGenerations[sessionId] = rawGeneration.toInt();
        }
      }
      await terminalFuture;
    } finally {
      timer.cancel();
      _removeConnectionClosedListener(closeListenerToken);
      final current = _sessionStreams[sessionId];
      current?.remove(listener);
      if (current != null && current.isEmpty) {
        _sessionStreams.remove(sessionId);
      }
    }
  }

  /// Cooperatively interrupts the active turn for one gateway session.
  ///
  /// Authority rejects an interrupt without the latest `execution_generation`;
  /// legacy must not receive the field at all.
  Future<void> interruptSession(
    String sessionId, {
    int? executionGeneration,
    bool holdQueue = true,
  }) async {
    final params = <String, dynamic>{'session_id': sessionId};
    if (_wireProfile == GatewayWireProfile.authority) {
      if (executionGeneration == null) {
        throw StateError(
          'authority interrupt needs the latest execution_generation',
        );
      }
      params['execution_generation'] = executionGeneration;
      // A person's Stop pauses the owner FIFO; the next user submit resumes
      // it. Legacy gateways reject the unknown field, so authority only.
      if (holdQueue) params['hold_queue'] = true;
    }
    final response = await send('session.interrupt', params);
    final error = response['error'];
    if (error != null) {
      throw _gatewayResponseError(
        'session.interrupt',
        error,
        fallbackMessage: 'Gateway interrupt failed',
      );
    }
  }

  /// Resolves the single in-flight Hermes approval for one gateway session.
  Future<void> respondToApproval({
    required String sessionId,
    required String choice,
  }) async {
    const allowedChoices = {'once', 'session', 'always', 'deny'};
    if (!allowedChoices.contains(choice)) {
      throw ArgumentError.value(
        choice,
        'choice',
        'Unsupported approval choice',
      );
    }
    final response = await send('approval.respond', {
      'session_id': sessionId,
      'choice': choice,
    });
    final error = response['error'];
    if (error != null) {
      throw _gatewayResponseError(
        'approval.respond',
        error,
        fallbackMessage: 'Gateway approval failed',
      );
    }
  }

  Future<void> respondToSudo({
    required String requestId,
    required String password,
  }) {
    return _respondToSensitivePrompt(
      method: 'sudo.respond',
      requestId: requestId,
      valueKey: 'password',
      value: password,
    );
  }

  Future<void> respondToSecret({
    required String requestId,
    required String value,
  }) {
    return _respondToSensitivePrompt(
      method: 'secret.respond',
      requestId: requestId,
      valueKey: 'value',
      value: value,
    );
  }

  Future<Map<String, dynamic>> respondToClarify({
    required String requestId,
    required String answer,
    String? questionId,
    bool lockAnswer = false,
  }) async {
    if (requestId.trim().isEmpty) {
      throw ArgumentError.value(
        requestId,
        'requestId',
        'A Hermes request ID is required',
      );
    }
    final params = <String, dynamic>{'request_id': requestId, 'answer': answer};
    final hasQuestionId = questionId != null && questionId.trim().isNotEmpty;
    if (hasQuestionId) {
      params['question_id'] = questionId;
    }
    if (lockAnswer && !hasQuestionId) {
      throw ArgumentError('questionId is required to lock a clarify answer');
    }
    final method = lockAnswer ? 'clarify.lock' : 'clarify.respond';
    final response = await send(method, params);
    final error = response['error'];
    if (error != null) {
      throw _gatewayResponseError(
        method,
        error,
        fallbackMessage: 'Gateway clarification failed',
      );
    }
    final rawResult = response['result'];
    return rawResult is Map
        ? Map<String, dynamic>.from(rawResult)
        : const <String, dynamic>{};
  }

  Future<void> _respondToSensitivePrompt({
    required String method,
    required String requestId,
    required String valueKey,
    required String value,
  }) async {
    if (requestId.trim().isEmpty) {
      throw ArgumentError.value(
        requestId,
        'requestId',
        'A Hermes request ID is required',
      );
    }
    final response = await send(method, {
      'request_id': requestId,
      valueKey: value,
    });
    final error = response['error'];
    if (error != null) {
      throw _gatewayResponseError(
        method,
        error,
        fallbackMessage: 'Gateway response failed',
      );
    }
  }

  /// Resume an existing session while preserving retained turn state.
  Future<ResumedGatewaySession> resumeSessionDetails(
    String sessionId, {
    String? profile,
  }) async {
    if (_gatewayReadyFrame == null && !_greetingWaitAttempted) {
      _greetingWaitAttempted = true;
      try {
        await waitForGatewayReady(timeout: const Duration(seconds: 2));
      } catch (_) {
        // A greeting-less legacy socket keeps the retained/default profile.
      }
    }
    final result = await send('session.resume', {
      'session_id': sessionId,
      // A bot's canonical chat lives in ANOTHER profile's state.db; the
      // socket's default profile would resolve a same-named stored id there
      // (or create a second session) instead of resuming this one.
      if (profile != null && profile.trim().isNotEmpty)
        'profile': profile.trim(),
      // Session attachment must not carry the rendered transcript. Android
      // hydrates its visible history through bounded REST requests; returning
      // it here duplicates a potentially multi-megabyte transfer and can make
      // the attach RPC itself exceed the request deadline.
      'omit_messages': true,
      'defer_history': true,
      if (_wireProfile == GatewayWireProfile.legacyDashboard)
        'inline_images': false,
    });
    if (result['error'] != null) {
      throw _gatewayResponseError(
        'session.resume',
        result['error'],
        fallbackMessage: 'Unknown error',
      );
    }
    final rawPayload = result['result'];
    if (rawPayload is! Map) {
      throw StateError('session.resume succeeded without a result payload.');
    }
    final payload = Map<String, dynamic>.from(rawPayload);
    final runtimeSessionId = payload['session_id'] as String?;
    if (runtimeSessionId == null || runtimeSessionId.isEmpty) {
      throw StateError(
        'session.resume succeeded without a session_id — refusing to bind '
        'the caller-supplied id, which may not be the runtime session the '
        'gateway resumed.',
      );
    }
    _rememberSessionReplayEpoch(runtimeSessionId, payload['replay_epoch']);
    final rawInflight = payload['inflight'];
    final revision = (payload['revision'] as num?)?.toInt() ?? 0;
    final executionGeneration =
        (payload['execution_generation'] as num?)?.toInt() ?? 0;
    if (executionGeneration > 0) {
      _executionGenerations[runtimeSessionId] = executionGeneration;
    }
    return ResumedGatewaySession(
      runtimeSessionId: runtimeSessionId,
      running: payload['running'] as bool?,
      status: payload['status']?.toString(),
      inflight: rawInflight is Map
          ? Map<String, dynamic>.from(rawInflight)
          : null,
      openRequests: payload['open_requests'] is List
          ? List<dynamic>.from(payload['open_requests'] as List)
          : const [],
      prompts: payload['prompts'] is List
          ? List<dynamic>.from(payload['prompts'] as List)
          : const [],
      revision: revision,
      executionGeneration: executionGeneration,
      info: payload['info'] is Map
          ? Map<String, dynamic>.from(payload['info'] as Map)
          : const {},
    );
  }

  /// Backward-compatible runtime-id-only resume helper.
  Future<String> resumeSession(String sessionId) async {
    return (await resumeSessionDetails(sessionId)).runtimeSessionId;
  }

  /// Renames a session and returns the new authority revision, when the
  /// gateway is an authority listener.
  ///
  /// Legacy keeps using `session.title`; authority has no such handler and
  /// requires `session.mutate` with the current revision fence.
  Future<int?> setSessionTitle(
    String sessionId,
    String title, {
    int? expectedRevision,
    String? requestId,
  }) async {
    if (_wireProfile == GatewayWireProfile.authority) {
      final response = await send('session.mutate', {
        'session_id': sessionId,
        'request_id': requestId ?? const Uuid().v4(),
        'expected_revision': expectedRevision ?? 0,
        'operation': 'rename',
        'payload': {'title': title},
      }, includeProfile: false);
      final error = response['error'];
      if (error != null) {
        throw _gatewayResponseError(
          'session.mutate',
          error,
          fallbackMessage: 'Could not rename session',
        );
      }
      final result = response['result'];
      final revision = result is Map ? result['revision'] : null;
      return revision is num ? revision.toInt() : null;
    }
    final response = await send('session.title', {
      'session_id': sessionId,
      'title': title,
    });
    final error = response['error'];
    if (error != null) {
      throw _gatewayResponseError(
        'session.title',
        error,
        fallbackMessage: 'Could not rename session',
      );
    }
    return null;
  }

  Future<Map<String, dynamic>> branchSession(
    String sessionId, {
    required String name,
  }) async {
    final response = await send('session.branch', {
      'session_id': sessionId,
      'name': name,
    });
    final error = response['error'];
    if (error != null) {
      throw _gatewayResponseError(
        'session.branch',
        error,
        fallbackMessage: 'Could not branch session',
      );
    }
    final result = response['result'];
    if (result is Map<String, dynamic>) return result;
    throw JsonRpcError('session.branch', 'Gateway returned no branch');
  }

  /// Submit a message to the active session with streaming.
  /// Returns the final response and streams events via callback.
  Future<String> sendMessageStreaming(
    String message, {
    required String sessionId,
    StreamCallback? onEvent,
  }) async {
    await submitPrompt(
      message,
      sessionId: sessionId,
      onEvent: onEvent ?? (_) {},
    );
    return sessionId;
  }

  /// Submit a message to the active session (non-streaming, backward-compatible).
  Future<String> sendMessage(String message) async {
    throw UnsupportedError(
      'Use sendMessageStreaming with a gateway session ID instead.',
    );
  }

  /// `runtime.describe` marks this authority connection as an explicit
  /// attachment client on Hermes 1.0.0, so `image.attach_bytes` stages to the
  /// connection queue only for non-canonical clients. Best-effort: older
  /// gateways may answer -32601, and the explicit `prompt.submit` manifest is
  /// still accepted by the 0.23.x authority.
  Future<void> _ensureCanonicalAttachments() async {
    if (_wireProfile != GatewayWireProfile.authority) return;
    try {
      await send('runtime.describe', const {}, includeProfile: false);
    } catch (_) {
      // Older/legacy gateways keep their existing staging behavior.
    }
  }

  /// Stages one image through the stock authority `image.attach_bytes` RPC.
  ///
  /// The response only names a staged file. The legacy dashboard delivers it
  /// from the session's `attached_images` queue on the next text-only
  /// `prompt.submit`; canonical turn recovery additionally submits a manifest.
  /// This method alone must not be treated as "the model received the image".
  Future<RemoteImageAttachment> attachImageBytes({
    required String sessionId,
    required String dataUrl,
    String? filename,
  }) async {
    final comma = dataUrl.indexOf(',');
    final contentBase64 = comma >= 0 ? dataUrl.substring(comma + 1) : dataUrl;
    final params = <String, dynamic>{
      'session_id': sessionId,
      'content_base64': contentBase64,
      if (filename != null && filename.trim().isNotEmpty)
        'filename': filename.trim(),
    };
    await _ensureCanonicalAttachments();
    final response = await send('image.attach_bytes', params);
    final error = response['error'];
    if (error != null) {
      throw _gatewayResponseError(
        'image.attach_bytes',
        error,
        fallbackMessage: 'Unknown error',
      );
    }
    final result = response['result'];
    if (result is! Map<String, dynamic> || result['attached'] != true) {
      throw JsonRpcError(
        'image.attach_bytes',
        'Gateway did not attach the image',
      );
    }
    final path = result['path']?.toString() ?? '';
    if (path.isEmpty) {
      throw JsonRpcError(
        'image.attach_bytes',
        'Gateway returned no image path',
      );
    }
    return RemoteImageAttachment(
      name: result['name']?.toString() ?? filename ?? path.split('/').last,
      path: path,
      mime: result['mime']?.toString(),
    );
  }

  /// Drops an image previously staged through [attachImageBytes].
  ///
  /// The legacy dashboard keeps staged images in the session queue until the
  /// next turn starts. A rejected submit must detach them or they will be
  /// delivered with a later prompt.
  Future<void> detachImage({
    required String sessionId,
    required String path,
  }) async {
    final response = await send('image.detach', {
      'session_id': sessionId,
      'path': path,
    });
    final error = response['error'];
    if (error != null) {
      throw _gatewayResponseError(
        'image.detach',
        error,
        fallbackMessage: 'Unknown error',
      );
    }
  }

  /// Uploads one file or image to a remote Desktop gateway and returns the
  /// canonical `@file:` reference that must be included in the following turn.
  ///
  /// The wire params are exactly the stock gateway's `FileAttachParams`
  /// (`extra="forbid"`: session_id/profile/path/data_url/name). An earlier
  /// revision also sent `source_channel`/`source_profile`; those exist only
  /// in the repo's fixture gateway and stock Hermes rejects them with
  /// "invalid params for file.attach: source_channel: Extra inputs are not
  /// permitted", so they must never go on the wire.
  Future<RemoteFileAttachment> attachFile({
    required String sessionId,
    required String name,
    required String dataUrl,
    String path = '',
  }) async {
    final params = <String, dynamic>{
      'session_id': sessionId,
      'name': name,
      'path': path,
      'data_url': dataUrl,
    };
    final response = await send('file.attach', params);
    final error = response['error'];
    if (error != null) {
      throw _gatewayResponseError(
        'file.attach',
        error,
        fallbackMessage: 'Unknown error',
      );
    }
    final result = response['result'];
    if (result is! Map<String, dynamic> || result['attached'] != true) {
      throw JsonRpcError('file.attach', 'Gateway did not attach the file');
    }
    final refText = result['ref_text']?.toString() ?? '';
    if (refText.isEmpty) {
      throw JsonRpcError('file.attach', 'Gateway returned no file reference');
    }
    final atlasIntake = result['atlas_intake'];
    return RemoteFileAttachment(
      name: result['name']?.toString() ?? name,
      path: result['path']?.toString() ?? path,
      refText: refText,
      uploaded: result['uploaded'] == true,
      atlasIntakeAccepted: atlasIntake is Map<String, dynamic>
          ? atlasIntake['accepted'] == true
          : null,
      atlasIntakeStatus: atlasIntake is Map<String, dynamic>
          ? atlasIntake['status']?.toString()
          : null,
      atlasRelativePath: atlasIntake is Map<String, dynamic>
          ? atlasIntake['relative_path']?.toString()
          : null,
    );
  }

  /// Create a new chat session using the stock Hermes `session.create`
  /// contract.
  ///
  /// The gateway owns the new runtime session id. [workingDirectory] is sent
  /// as `cwd` so Hermes can associate the session with the matching Project.
  Future<CreatedGatewaySession> createSession({
    String? model,
    String? workingDirectory,
    String? profile,
    String? title,
    bool hidden = false,
    String? idempotencyKey,
    bool? cwdExplicit,
  }) async {
    final params = <String, dynamic>{};
    if (model != null) params['model'] = model;
    final cwd = workingDirectory?.trim();
    if (cwd != null && cwd.isNotEmpty) {
      params['cwd'] = cwd;
      // #52589 provenance: a deliberately chosen workspace (a Project folder)
      // must not be overridden by the target profile's configured terminal.cwd.
      // Older gateways reject the field; [DesktopGatewayClient] retries without.
      if (cwdExplicit != null) {
        params['cwd_explicit'] = cwdExplicit;
      }
    }
    if (profile != null && profile.trim().isNotEmpty) {
      params['profile'] = profile.trim();
    }
    if (title != null && title.trim().isNotEmpty) {
      params['title'] = title.trim();
    }
    if (hidden) {
      params['hidden'] = true;
    }
    if (idempotencyKey != null && idempotencyKey.trim().isNotEmpty) {
      final key = idempotencyKey.trim();
      if (_wireProfile == GatewayWireProfile.authority) {
        params['request_id'] = key;
      } else {
        params['idempotency_key'] = key;
      }
    }
    if (_wireProfile == GatewayWireProfile.authority) {
      params['source'] = 'cli';
    }
    final result = await send('session.create', params);
    if (result['error'] != null) {
      throw _gatewayResponseError(
        'session.create',
        result['error'],
        fallbackMessage: 'Unknown error',
      );
    }
    final payload = result['result'];
    if (payload is! Map) {
      throw JsonRpcError('session.create', 'Gateway returned no session');
    }
    final runtimeSessionId = payload['session_id']?.toString().trim() ?? '';
    final storedSessionId =
        payload['stored_session_id']?.toString().trim() ?? '';
    if (runtimeSessionId.isEmpty || storedSessionId.isEmpty) {
      throw JsonRpcError(
        'session.create',
        'Gateway returned incomplete session identities',
      );
    }
    final revision = (payload['revision'] as num?)?.toInt() ?? 0;
    final executionGeneration =
        (payload['execution_generation'] as num?)?.toInt() ?? 0;
    if (executionGeneration > 0) {
      _executionGenerations[runtimeSessionId] = executionGeneration;
    }
    return CreatedGatewaySession(
      runtimeSessionId: runtimeSessionId,
      storedSessionId: storedSessionId,
      revision: revision,
      executionGeneration: executionGeneration,
    );
  }

  /// Applies a model only to one live gateway session.  Hermes interprets the
  /// `--session` flag as a persistent per-session override; it must never be
  /// replaced with a profile-wide config write from the mobile client.
  Future<void> setSessionModel({
    required String sessionId,
    required String provider,
    required String model,
  }) async {
    final result = await send('config.set', {
      'session_id': sessionId,
      'key': 'model',
      'value': buildSessionModelValue(provider: provider, model: model),
    });
    if (result['error'] != null) {
      throw _gatewayResponseError(
        'config.set',
        result['error'],
        fallbackMessage: 'Model switch failed',
      );
    }
    final payload = result['result'];
    if (payload is Map && payload['confirm_required'] == true) {
      throw JsonRpcError(
        'config.set',
        payload['confirm_message']?.toString() ??
            'This model needs confirmation before it can be selected.',
      );
    }
  }

  /// Toggles this session's YOLO flag (`config.set key=yolo scope=session`).
  ///
  /// The returned value is the gateway's own answer: `true` means approvals are
  /// skipped for this session (either the flag, `approvals.mode=off`, or the
  /// process env — the server ORs all three).
  Future<bool> setSessionYolo({
    required String sessionId,
    required bool enabled,
  }) async {
    final result = await send('config.set', {
      'session_id': sessionId,
      'key': 'yolo',
      'value': enabled ? 'on' : 'off',
      'scope': 'session',
    });
    if (result['error'] != null) {
      throw _gatewayResponseError(
        'config.set',
        result['error'],
        fallbackMessage: 'Could not change YOLO mode',
      );
    }
    final payload = result['result'];
    if (payload is Map) {
      final value = payload['value'];
      if (value == '1' || value == 1 || value == true) return true;
      if (value == '0' || value == 0 || value == false) return false;
    }
    return enabled;
  }

  /// Returns the effective reasoning effort for one live gateway session.
  Future<String> getSessionReasoning(String sessionId) async {
    final response = await send('config.get', {
      'session_id': sessionId,
      'key': 'reasoning',
    });
    final error = response['error'];
    if (error != null) {
      throw _gatewayResponseError(
        'config.get',
        error,
        fallbackMessage: 'Could not read reasoning effort',
      );
    }
    final result = response['result'];
    if (result is! Map) {
      throw JsonRpcError('config.get', 'Gateway returned no reasoning effort');
    }
    return normalizeReasoningEffort(result['value']);
  }

  /// Applies reasoning effort only to one live gateway session.
  Future<void> setSessionReasoning({
    required String sessionId,
    required String effort,
  }) async {
    final normalized = effort.trim().toLowerCase();
    if (!validReasoningEfforts.contains(normalized)) {
      throw ArgumentError.value(
        effort,
        'effort',
        'Unsupported reasoning effort',
      );
    }
    final response = await send('config.set', {
      'session_id': sessionId,
      'key': 'reasoning',
      'value': normalized,
    });
    final error = response['error'];
    if (error != null) {
      throw _gatewayResponseError(
        'config.set',
        error,
        fallbackMessage: 'Reasoning effort switch failed',
      );
    }
  }

  static const validReasoningEfforts = <String>{
    'none',
    'minimal',
    'low',
    'medium',
    'high',
    'xhigh',
    'max',
    'ultra',
  };

  static String normalizeReasoningEffort(Object? value) {
    final normalized = value?.toString().trim().toLowerCase() ?? '';
    return validReasoningEfforts.contains(normalized) ? normalized : 'medium';
  }

  /// Builds the gateway `/model` value used for one live session.
  ///
  /// A bare `custom` provider represents the endpoint already stored in the
  /// profile's `model.base_url`; it is not a resolvable named provider before
  /// the deferred agent build finishes. Omitting the redundant provider flag
  /// lets Hermes resolve that endpoint from the active profile immediately.
  static String buildSessionModelValue({
    required String provider,
    required String model,
  }) {
    final normalizedProvider = provider.trim();
    final modelValue = model.trim();
    if (normalizedProvider.isEmpty || normalizedProvider == 'custom') {
      return '$modelValue --session';
    }
    return '$modelValue --provider $normalizedProvider --session';
  }

  bool get isConnected => _connected;

  /// The wire profile fixed by the current socket's `gateway.ready` frame.
  GatewayWireProfile get wireProfile => _wireProfile;

  /// Latest authority generation for [sessionId], if one has been observed.
  int? executionGenerationFor(String sessionId) =>
      _executionGenerations[sessionId];

  /// Close the connection.
  void close() {
    // A deliberate teardown is the one disconnect that means "start over": a
    // dropped or lost socket must keep its watermarks so the next connect can
    // replay the gap (see [_fetchReplay]). Clearing happens before the early
    // return below, so "close always clears" holds even when the socket is
    // already gone — a teardown is a teardown.
    _lastSeenSeq.clear();
    _lastSeenTurnSeq.clear();
    _sessionReplayEpochs.clear();
    _replayHold.clear();
    _replayHoldOverflowed.clear();
    _replayHoleReported.clear();
    _replayAborted.clear();
    _replaying.clear();
    // Rounds still in flight belong to the socket being torn down: their
    // completion must not flush parked frames into the closed client.
    _replayGeneration++;
    _wireProfile = GatewayWireProfile.legacyDashboard;
    _lastKnownWireProfile = null;
    _greetingWaitAttempted = false;
    if (!_connected && _channel == null) return;
    final generation = _connectionGeneration;
    final channel = _channel;
    _handleClosedConnection(generation);
    channel?.sink.close();
  }
}

class _Pending {
  final String method;
  final Completer<Map<String, dynamic>> completer;
  final Timer? timer;
  _Pending(this.method, this.completer, this.timer);
}

class _ConnectionClosedListener {
  final int generation;
  final void Function() callback;

  const _ConnectionClosedListener(this.generation, this.callback);
}
