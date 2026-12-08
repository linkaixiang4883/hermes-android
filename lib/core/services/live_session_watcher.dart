import 'dart:async';

import 'package:flutter/foundation.dart';

import 'desktop_gateway_client.dart';
import 'ws_client.dart' show JsonRpcError;

/// Keeps this client attached to the sessions that are RUNNING.
///
/// The gateway routes a session's events only to that session's transport, so
/// "notifications for any session" is not free: it requires an attachment.
/// The desktop gets it by opening chats; this watcher gets it without a UI by
/// polling `session.active_list` and calling
/// `session.activate {omit_messages: true}` for every non-idle session.
///
/// Idle sessions are skipped (nothing streams, so there is nothing to hear),
/// and the attached set is dropped on reconnect because a new socket starts
/// with no attachments.
class LiveSessionWatcher {
  LiveSessionWatcher({
    this.client,
    this.interval = const Duration(seconds: 5),
    this.onTitlesChanged,
    @visibleForTesting this.activeSessionLoader,
    @visibleForTesting this.sessionActivator,
  });

  final DesktopGatewayClient? client;
  final Duration interval;
  final VoidCallback? onTitlesChanged;

  /// Test seams: resolve the same two calls without a socket.
  final Future<List<Map<String, dynamic>>> Function()? activeSessionLoader;
  final Future<void> Function(String sessionId)? sessionActivator;

  Timer? _timer;
  bool _running = false;
  Future<void>? _tickInFlight;
  final Set<String> _attached = <String>{};
  final Set<String> _gone = <String>{};
  final Map<String, String> _titles = <String, String>{};

  /// Gateway runtime session id -> title, learned from the active list.
  String? titleFor(String gatewaySessionId) => _titles[gatewaySessionId];

  @visibleForTesting
  Set<String> get attachedSessions => Set.unmodifiable(_attached);

  void start() {
    if (_running) return;
    _running = true;
    _timer = Timer.periodic(interval, (_) => unawaited(tick()));
    unawaited(tick());
  }

  void stop() {
    _running = false;
    _timer?.cancel();
    _timer = null;
  }

  /// A new socket has no attachments; the next tick re-establishes them.
  void resetAttachments() {
    _attached.clear();
    _gone.clear();
  }

  Future<void> tick() {
    final inFlight = _tickInFlight;
    if (inFlight != null) return inFlight;
    final future = _tick();
    _tickInFlight = future;
    return future.whenComplete(() {
      if (identical(_tickInFlight, future)) _tickInFlight = null;
    });
  }

  Future<void> _tick() async {
    try {
      final rows = await (activeSessionLoader ?? client!.listActiveSessions)();
      final activeIds = <String>{};
      for (final row in rows) {
        final runtimeId = row['id']?.toString() ?? '';
        if (runtimeId.isEmpty) continue;
        final storedKey = (row['session_key'] ?? '').toString().trim();
        activeIds.add(storedKey.isNotEmpty ? storedKey : runtimeId);
      }
      // A session can disappear from active_list without an idle row (reclaim,
      // LRU eviction). Forget both caches so a later reappearance can attach;
      // otherwise _attached/_gone outlive the row for the whole socket.
      _attached.removeWhere((id) => !activeIds.contains(id));
      _gone.removeWhere((id) => !activeIds.contains(id));
      var titlesChanged = false;
      for (final row in rows) {
        final runtimeId = row['id']?.toString() ?? '';
        if (runtimeId.isEmpty) continue;
        // `id` in this list is the RUNTIME id; the stored key is what the app,
        // the notification tap and Activity use. Activate by the stored key so
        // the registry records `stored -> runtime` (the direction every other
        // surface needs), and keep the title under BOTH ids because the prompt
        // notifier looks it up by the runtime id while a tapped row names the
        // stored one.
        final storedKey = (row['session_key'] ?? '').toString().trim();
        final activationId = storedKey.isNotEmpty ? storedKey : runtimeId;
        final title = (row['title'] ?? '').toString();
        if (title.isNotEmpty) {
          for (final key in {runtimeId, if (storedKey.isNotEmpty) storedKey}) {
            if (_titles[key] != title) {
              _titles[key] = title;
              titlesChanged = true;
            }
          }
        }
        if ((row['status'] ?? '').toString() == 'idle') {
          // No turn is running; nothing to receive and no approval can exist.
          _attached.remove(activationId);
          continue;
        }
        if (_gone.contains(activationId)) continue;
        if (_attached.contains(activationId)) continue;
        try {
          await (sessionActivator ?? client!.activateSession)(activationId);
          _attached.add(activationId);
        } on JsonRpcError catch (error) {
          if (error.code == 4001 || error.code == 4007) {
            // The row names a session the gateway no longer has. Retrying every
            // tick cannot make it exist; a new socket gets a fresh chance.
            _gone.add(activationId);
          }
        } catch (_) {
          // A transient attach failure (or a compute-host session) cannot be
          // watched from this client. Never let one row kill the whole tick.
        }
      }
      if (titlesChanged) onTitlesChanged?.call();
    } catch (_) {
      // A failed poll leaves the previous attachments alone; the next tick
      // retries. Connection loss clears them via [resetAttachments].
    }
  }
}
