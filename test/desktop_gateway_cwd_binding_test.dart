// The Project folder must survive every way a new chat can reach the gateway.
//
// A Project chat is filed by being CREATED in its project's folder
// (`session.create {cwd}`), and creation can be driven by any call that needs
// the session first: the open-time preflight, the first prompt, an attachment,
// a model change. These tests pin the two ends of that contract:
//
// * a preflight that fails transiently must not lose the folder — the call
//   that creates the session afterwards still carries it (the Hermes
//   automation review of upstream PR #102 named exactly this leak); and
// * a chat that already exists on the gateway is never re-homed: the folder
//   only ever rides a CREATE.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/models/connection.dart';
import 'package:hermes_android/core/services/desktop_gateway_client.dart';
import 'package:hermes_android/core/services/ws_client.dart' show StreamEvent;

/// Writes a server frame only while the socket is still open.
///
/// Fixture replies are fire-and-forget: under the load of a full parallel test
/// run a reply can be produced after the peer has closed the socket, and
/// dart:io then throws `Bad state: StreamSink is closed` out of the socket's
/// listener -- which kills that listener and leaves the client waiting on an
/// answer that can never arrive. A late frame is dropped instead, exactly as a
/// gateway whose peer is already gone would behave.
void _safeAdd(WebSocket socket, Object? frame) {
  if (socket.readyState != WebSocket.open) return;
  try {
    socket.add(frame);
  } catch (_) {
    // Closed between the check above and the write: same late-write race.
  }
}

/// A minimal gateway: REST for the WebSocket ticket, then JSON-RPC over the
/// socket. Records every `session.create` / `session.resume` and answers with
/// the stock-Hermes shapes the client expects.
class _FakeGateway {
  _FakeGateway(this._server) {
    _server.listen(_handle);
  }

  final HttpServer _server;
  final List<Map<String, dynamic>> creates = [];
  final List<Map<String, dynamic>> resumes = [];
  final List<Map<String, dynamic>> controls = [];
  final List<Map<String, dynamic>> images = [];
  final List<Map<String, dynamic>> detaches = [];
  final List<Map<String, dynamic>> prompts = [];
  WebSocket? _socket;

  /// Answers the first `session.create` with an error, then succeeds.
  bool failFirstCreate = false;

  /// Rejects the first create that carries `cwd_explicit` (older gateway),
  /// then accepts the retry without it.
  bool rejectCwdExplicitOnce = false;

  /// When set, `session.resume` succeeds for this id instead of 4007.
  String? liveSessionId;

  /// What a successful resume reports: the runtime id and the stored key.
  /// They differ in production, and keeping them distinct is what exposes a
  /// routing map that was wiped by a reconnect.
  String resumeRuntimeId = 'runtime-1';
  String resumeStoredId = 'stored-1';

  /// How many WebSocket connections this fixture has accepted.
  int socketOpens = 0;

  String get baseUrl => 'http://127.0.0.1:${_server.port}';

  Future<void> close() => _server.close(force: true);

  /// Drops the live socket without closing the fixture, as a network blip
  /// would: the client must reconnect on its own.
  void dropSocket() => _socket?.close();

  /// Pushes one approval server-request frame, as the gateway does when a tool
  /// needs a human while a client is attached.
  void pushApproval({
    String id = 'srq-replay1',
    String sessionId = 'runtime-1',
    String command = 'rm -rf build',
  }) {
    final socket = _socket;
    if (socket == null) throw StateError('no socket yet');
    _safeAdd(
      socket,
      jsonEncode({
        'jsonrpc': '2.0',
        'id': id,
        'method': 'approval',
        'params': {
          'session_id': sessionId,
          'command': command,
          'choices': ['once', 'session', 'deny'],
        },
      }),
    );
  }

  Future<void> _handle(HttpRequest request) async {
    switch (request.uri.path) {
      case '/auth/password-login':
        await request.drain<void>();
        request.response
          ..statusCode = 200
          ..headers.set('set-cookie', 'hermes_session_at=TOK; Path=/')
          ..write('{"ok":true}');
        await request.response.close();
      case '/api/auth/ws-ticket':
        await request.drain<void>();
        request.response
          ..statusCode = 200
          ..write('{"ticket":"ONE_TIME"}');
        await request.response.close();
      case '/api/ws':
        final socket = await WebSocketTransformer.upgrade(request);
        _socket = socket;
        socketOpens++;
        _safeAdd(
          socket,
          jsonEncode({
            'jsonrpc': '2.0',
            'method': 'event',
            'params': {
              'type': 'gateway.ready',
              'payload': {
                'heartbeat': true,
                'replay_epoch': 'legacy-process-1',
              },
            },
          }),
        );
        socket.listen((raw) {
          _answer(socket, jsonDecode(raw as String) as Map<String, dynamic>);
        });
      default:
        request.response.statusCode = 404;
        await request.response.close();
    }
  }

  void _answer(WebSocket socket, Map<String, dynamic> frame) {
    final method = frame['method'];
    final params = (frame['params'] as Map?)?.cast<String, dynamic>() ?? {};

    void reply(Object? result, {Map<String, dynamic>? error}) {
      _safeAdd(
        socket,
        jsonEncode({
          'jsonrpc': '2.0',
          'id': frame['id'],
          if (error != null) 'error': error else 'result': result,
        }),
      );
    }

    switch (method) {
      case 'session.resume':
        resumes.add(params);
        final live = liveSessionId;
        if (live != null && params['session_id'] == live) {
          reply({
            'session_id': resumeRuntimeId,
            'stored_session_id': resumeStoredId,
          });
        } else {
          reply(null, error: {'code': 4007, 'message': 'session not found'});
        }
      case 'session.create':
        creates.add(params);
        if (rejectCwdExplicitOnce && params.containsKey('cwd_explicit')) {
          rejectCwdExplicitOnce = false;
          reply(
            null,
            error: {
              'code': -32602,
              'message':
                  'invalid params for session.create: cwd_explicit: Extra inputs are not permitted',
            },
          );
        } else if (failFirstCreate) {
          failFirstCreate = false;
          reply(null, error: {'code': -32603, 'message': 'gateway hiccup'});
        } else {
          reply({'session_id': 'runtime-1', 'stored_session_id': 'stored-1'});
        }
      case 'config.set':
        controls.add(params);
        reply({
          'key': params['key'],
          'value': params['value'] == 'on' ? '1' : '0',
          'scope': 'session',
        });
      case 'file.attach':
        reply({
          'attached': true,
          'ref_text': '@file:one',
          'name': params['name'],
          'path': '',
        });
      case 'image.attach_bytes':
        images.add(params);
        reply({
          'attached': true,
          'path': '/tmp/hermes/image.png',
          'name': params['filename'] ?? 'image.png',
        });
      case 'image.detach':
        detaches.add(params);
        reply({'detached': true, 'count': 0});
      case 'prompt.submit':
        prompts.add(params);
        reply({'accepted': true});
        _safeAdd(
          socket,
          jsonEncode({
            'jsonrpc': '2.0',
            'method': 'event',
            'params': {
              'type': 'turn.end',
              'session_id': params['session_id'],
              'payload': {'status': 'complete'},
            },
          }),
        );
      case 'client.capabilities':
        // WsClient advertises server-request support on every socket and
        // ignores the answer, so the fixture stays silent rather than
        // writing a frame that can race a socket close.
        return;
      default:
        reply(null, error: {'code': -32601, 'message': 'method not found'});
    }
  }
}

SavedConnection _connection(String baseUrl) => SavedConnection(
  id: 'conn-1',
  label: 'Test gateway',
  // The override host must differ from [host]: that is what makes the client
  // treat [baseUrl] as the gateway origin instead of falling back to the
  // default dashboard topology (port 9119).
  host: 'gateway.test',
  port: 8642,
  apiKey: 'test-key-0123456789',
  desktopGatewayUrl: baseUrl,
  dashboardUsername: 'misha',
  dashboardPassword: 'secret',
);

Future<void> _waitFor(bool Function() condition, {int tries = 100}) async {
  for (var i = 0; i < tries; i++) {
    if (condition()) return;
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
  throw StateError('condition not met in time');
}

void main() {
  test(
    'a prompt arriving after a reconnect still routes to its chat',
    () async {
      final gateway = _FakeGateway(
        await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
      );
      gateway.liveSessionId = 'mob-1';
      final client = DesktopGatewayClient.fromConnection(
        _connection(gateway.baseUrl),
      );
      addTearDown(() async {
        client.close();
        await gateway.close();
      });

      await client.ensureSession('mob-1');
      expect(client.pendingPrompts.value, isEmpty);

      gateway.dropSocket();
      await _waitFor(
        () =>
            gateway.socketOpens >= 2 &&
            client.connectionState == DesktopConnectionState.connected,
      );

      gateway.pushApproval(sessionId: 'runtime-1');
      await _waitFor(() => client.pendingPrompts.value.isNotEmpty);

      expect(client.pendingPrompts.value.single.mobileSessionId, 'mob-1');
    },
  );

  test(
    'legacy image staging never attaches a manifest to prompt.submit',
    () async {
      final gateway = _FakeGateway(
        await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
      );
      gateway.liveSessionId = 'mob-image';
      final client = DesktopGatewayClient.fromConnection(
        _connection(gateway.baseUrl),
      );
      addTearDown(() async {
        client.close();
        await gateway.close();
      });

      await client.ensureSession('mob-image');
      final image = await client.attachImage(
        sessionId: 'mob-image',
        name: 'photo.png',
        dataUrl: 'data:image/png;base64,AAAA',
      );
      expect(image.path, '/tmp/hermes/image.png');
      expect(gateway.images.single['session_id'], 'runtime-1');

      await client.submitPrompt(
        sessionId: 'mob-image',
        text: 'hello',
        onEvent: (_) {},
        onSent: () {},
      );

      expect(gateway.prompts, hasLength(1));
      expect(gateway.prompts.single, {
        'session_id': 'runtime-1',
        'text': 'hello',
      });

      await client.detachImage(sessionId: 'mob-image', path: image.path);
      expect(gateway.detaches.single, {
        'session_id': 'runtime-1',
        'path': '/tmp/hermes/image.png',
      });
    },
  );

  test('a chat can read its prompt before the session is ever bound', () async {
    final gateway = _FakeGateway(
      await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
    );
    final client = DesktopGatewayClient.fromConnection(
      _connection(gateway.baseUrl),
    );
    addTearDown(() async {
      client.close();
      await gateway.close();
    });

    // The socket is up, but resume AND create both fail, so this chat has no
    // runtime mapping. The prompt names the chat by its own id.
    gateway.failFirstCreate = true;
    await expectLater(client.ensureSession('mob-1'), throwsA(anything));
    gateway.pushApproval(sessionId: 'mob-1');
    await _waitFor(() => client.pendingPrompts.value.isNotEmpty);

    expect(client.pendingPrompts.value.single.mobileSessionId, isNull);
    final visible = client.pendingPromptEventsForSession('mob-1');
    expect(visible, hasLength(1));
    expect(visible.single.event.type, 'approval.request');
  });

  test('a failed preflight keeps the Project folder for the call that creates '
      'the session', () async {
    final gateway = _FakeGateway(
      await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
    );
    gateway.failFirstCreate = true;
    final client = DesktopGatewayClient.fromConnection(
      _connection(gateway.baseUrl),
    );
    addTearDown(() async {
      client.close();
      await gateway.close();
    });

    // The open-time preflight — the gateway hiccups on its first create.
    await expectLater(
      client.ensureSession('mob-1', workingDirectory: '/srv/p1'),
      throwsA(anything),
    );

    // The first action after the failure drives the retry that creates the
    // session. It must still be born in the project's folder.
    final attachment = await client.attachFile(
      sessionId: 'mob-1',
      name: 'notes.txt',
      dataUrl: 'data:text/plain;base64,aGk=',
    );

    expect(attachment.refText, '@file:one');
    expect(gateway.creates, hasLength(2));
    expect(gateway.creates.first, {'cwd': '/srv/p1', 'cwd_explicit': true});
    expect(gateway.creates.last, {'cwd': '/srv/p1', 'cwd_explicit': true});
  });

  test(
    'a failed preflight keeps the profile for the call that creates it',
    () async {
      final gateway = _FakeGateway(
        await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
      );
      gateway.failFirstCreate = true;
      final client = DesktopGatewayClient.fromConnection(
        _connection(gateway.baseUrl),
      );
      addTearDown(() async {
        client.close();
        await gateway.close();
      });

      await expectLater(
        client.ensureSession('mob-profile', profile: 'bot-a'),
        throwsA(anything),
      );
      await client.attachFile(
        sessionId: 'mob-profile',
        name: 'notes.txt',
        dataUrl: 'data:text/plain;base64,aGk=',
      );

      expect(gateway.creates, hasLength(2));
      expect(gateway.creates.first['profile'], 'bot-a');
      expect(gateway.creates.last['profile'], 'bot-a');
    },
  );

  test(
    'a first send with no preflight still creates inside the Project folder',
    () async {
      final gateway = _FakeGateway(
        await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
      );
      final client = DesktopGatewayClient.fromConnection(
        _connection(gateway.baseUrl),
      );
      addTearDown(() async {
        client.close();
        await gateway.close();
      });

      // No ensureSession at all: the draft's first contact is the prompt. The
      // submit path must still carry the Project folder into session.create.
      try {
        await client.submitPrompt(
          sessionId: 'mob-draft',
          text: 'hello',
          workingDirectory: '/srv/p2',
          onEvent: (_) {},
          onSent: () {},
        );
      } catch (_) {
        // prompt.submit itself is unanswered by this fixture; the assertion is
        // about the create that precedes it.
      }

      expect(gateway.creates.single, {'cwd': '/srv/p2', 'cwd_explicit': true});
    },
  );

  test(
    'an older gateway rejects cwd_explicit; the create is retried without it',
    () async {
      final gateway = _FakeGateway(
        await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
      );
      gateway.rejectCwdExplicitOnce = true;
      final client = DesktopGatewayClient.fromConnection(
        _connection(gateway.baseUrl),
      );
      addTearDown(() async {
        client.close();
        await gateway.close();
      });

      await client.ensureSession('mob-old', workingDirectory: '/srv/p3');

      expect(gateway.creates, hasLength(2));
      expect(gateway.creates.first, {'cwd': '/srv/p3', 'cwd_explicit': true});
      expect(gateway.creates.last, {'cwd': '/srv/p3'});
    },
  );

  test('session YOLO toggles through config.set and is remembered', () async {
    final gateway = _FakeGateway(
      await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
    );
    final client = DesktopGatewayClient.fromConnection(
      _connection(gateway.baseUrl),
    );
    addTearDown(() async {
      client.close();
      await gateway.close();
    });

    final enabled = await client.setSessionYolo(
      sessionId: 'mob-yolo',
      enabled: true,
    );

    expect(enabled, isTrue);
    expect(gateway.controls.single, {
      'session_id': 'runtime-1',
      'key': 'yolo',
      'value': 'on',
      'scope': 'session',
    });
    expect(client.sessionYoloFor('mob-yolo'), isTrue);

    final disabled = await client.setSessionYolo(
      sessionId: 'mob-yolo',
      enabled: false,
    );
    expect(disabled, isFalse);
    expect(gateway.controls.last['value'], 'off');
  });

  test(
    'a prompt raised with no mounted screen is replayed to the next one',
    () async {
      final gateway = _FakeGateway(
        await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
      );
      final client = DesktopGatewayClient.fromConnection(
        _connection(gateway.baseUrl),
      );
      addTearDown(() async {
        client.close();
        await gateway.close();
      });

      await client.ensureSession('mob-replay');
      gateway.pushApproval();
      await Future<void>.delayed(const Duration(milliseconds: 150));

      expect(client.pendingPrompts.value, hasLength(1));
      final prompt = client.pendingPrompts.value.single;
      expect(prompt.method, 'approval');
      expect(prompt.wireRequestId, 'srq-replay1');

      final seen = <StreamEvent>[];
      client.addAsyncEventListener((mobileId, event) => seen.add(event));
      client.replayServerRequestsForSession('mob-replay');

      expect(seen.single.type, 'approval.request');
      expect(seen.single.data['server_request_id'], prompt.id);
      expect(
        client.respondToPromptWireId('srq-replay1', {'choice': 'once'}),
        isTrue,
      );
      expect(client.pendingPrompts.value, isEmpty);
    },
  );

  test('a turn ending drops prompts that can no longer be answered', () async {
    final gateway = _FakeGateway(
      await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
    );
    final client = DesktopGatewayClient.fromConnection(
      _connection(gateway.baseUrl),
    );
    addTearDown(() async {
      client.close();
      await gateway.close();
    });

    await client.ensureSession('mob-stale');
    gateway.pushApproval(id: 'srq-stale', sessionId: 'runtime-1');
    await Future<void>.delayed(const Duration(milliseconds: 150));
    expect(client.pendingPrompts.value, hasLength(1));

    client.dismissPromptsForSession('mob-stale');

    expect(client.pendingPrompts.value, isEmpty);
    expect(client.ownsServerRequest('srq-stale', 'approval'), isFalse);
  });

  test(
    'a stale registry key is never sent to the gateway as a wire id',
    () async {
      final gateway = _FakeGateway(
        await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
      );
      final client = DesktopGatewayClient.fromConnection(
        _connection(gateway.baseUrl),
      );
      addTearDown(() async {
        client.close();
        await gateway.close();
      });

      await expectLater(
        client.respondToClarify(
          requestId: '1.1:srq-dead',
          answer: 'x',
          questionId: 'q',
        ),
        throwsA(isA<StateError>()),
      );
      await expectLater(
        client.respondToSudo(requestId: '1.1:srq-dead', password: 'x'),
        throwsA(isA<StateError>()),
      );
      await expectLater(
        client.respondToSecret(requestId: '1.1:srq-dead', value: 'x'),
        throwsA(isA<StateError>()),
      );
    },
  );

  test(
    'closing the client clears prompts that can no longer be answered',
    () async {
      final gateway = _FakeGateway(
        await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
      );
      final client = DesktopGatewayClient.fromConnection(
        _connection(gateway.baseUrl),
      );
      addTearDown(() async {
        client.close();
        await gateway.close();
      });

      await client.ensureSession('mob-close');
      gateway.pushApproval();
      await _waitFor(() => client.pendingPrompts.value.isNotEmpty);

      client.close();
      expect(client.pendingPrompts.value, isEmpty);
    },
  );

  test('a chat that already exists is never re-homed by the remembered '
      'folder', () async {
    final gateway = _FakeGateway(
      await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
    );
    gateway.liveSessionId = 'mob-2';
    final client = DesktopGatewayClient.fromConnection(
      _connection(gateway.baseUrl),
    );
    addTearDown(() async {
      client.close();
      await gateway.close();
    });

    await client.ensureSession('mob-2', workingDirectory: '/srv/p2');
    await client.attachFile(
      sessionId: 'mob-2',
      name: 'notes.txt',
      dataUrl: 'data:text/plain;base64,aGk=',
    );

    // Resuming an existing chat never creates — and never moves — anything:
    // the folder is only ever applied at creation.
    expect(gateway.creates, isEmpty);
    expect(gateway.resumes, hasLength(1));
  });
}
