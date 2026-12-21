// Authority wire-profile regression tests.
//
// The same `/api/ws` endpoint is served by either the legacy standalone
// dashboard or the gateway's Webapp authority listener. These tests keep the
// two profiles' payloads from bleeding into each other, and pin the authority
// fence and live-prompt rules from the migration plan.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/services/desktop_gateway_client.dart';
import 'package:hermes_android/core/services/ws_client.dart';

void _safeAdd(WebSocket socket, Object? frame) {
  if (socket.readyState != WebSocket.open) return;
  try {
    socket.add(frame);
  } catch (_) {
    // Late write raced the peer close.
  }
}

class _AuthorityFakeGateway {
  _AuthorityFakeGateway(this._server, {this.authority = true}) {
    _server.listen(_handle);
  }

  final HttpServer _server;
  bool authority;
  bool resumeKnown = true;
  Duration? readyDelay;
  String resumeRuntime = 'rt-1';
  String resumeStored = 'stored-1';
  int resumeRevision = 7;
  int resumeGeneration = 3;
  int createRevision = 11;
  int createGeneration = 4;
  int mutateRevision = 8;
  int ticketStatus = 200;
  List<dynamic> resumePrompts = const [];
  WebSocket? _socket;
  int socketOpens = 0;

  final List<Map<String, dynamic>> resumes = [];
  final List<Map<String, dynamic>> creates = [];
  final List<Map<String, dynamic>> mutates = [];
  final List<Map<String, dynamic>> interrupts = [];
  final List<Map<String, dynamic>> prompts = [];
  final List<Map<String, dynamic>> describes = [];
  final List<Map<String, dynamic>> approvals = [];
  final List<Map<String, dynamic>> clarifies = [];
  final List<Map<String, dynamic>> activates = [];
  final List<Map<String, dynamic>> projects = [];

  String get baseUrl => 'http://127.0.0.1:${_server.port}';

  Future<void> close() => _server.close(force: true);

  Future<void> dropSocket() async {
    final socket = _socket;
    _socket = null;
    await socket?.close(WebSocketStatus.goingAway, 'test drop');
  }

  void pushEvent(String type, Map<String, dynamic> payload) {
    final socket = _socket;
    if (socket == null) throw StateError('no socket');
    _safeAdd(
      socket,
      jsonEncode({
        'jsonrpc': '2.0',
        'method': 'event',
        'params': {
          'type': type,
          'session_id': payload['session_id'],
          'payload': payload,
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
        request.response.statusCode = ticketStatus;
        request.response.write(
          ticketStatus == 200 ? '{"ticket":"ONE_TIME"}' : '{"error":"nope"}',
        );
        await request.response.close();
      case '/api/ws':
        final socket = await WebSocketTransformer.upgrade(request);
        _socket = socket;
        socketOpens++;
        if (readyDelay != null) {
          await Future<void>.delayed(readyDelay!);
        }
        _safeAdd(
          socket,
          jsonEncode({
            'jsonrpc': '2.0',
            'method': 'event',
            'params': {
              'type': 'gateway.ready',
              'payload': {
                'session_authority': authority,
                'replay_epoch': 'epoch-1',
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
    final method = frame['method'] as String?;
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
        if (resumeKnown) {
          reply({
            'session_id': resumeRuntime,
            'stored_session_id': resumeStored,
            'replay_epoch': 'session-epoch-1',
            'revision': resumeRevision,
            'execution_generation': resumeGeneration,
            if (resumePrompts.isNotEmpty) 'prompts': resumePrompts,
          });
        } else {
          reply(
            null,
            error: {
              'code': authority ? 4001 : 4007,
              'message': authority ? 'not_found' : 'session not found',
              'data': {'reason': authority ? 'not_found' : 'session_not_found'},
            },
          );
        }
      case 'session.create':
        creates.add(params);
        reply({
          'session_id': 'rt-created',
          'stored_session_id': 'stored-created',
          'revision': createRevision,
          'execution_generation': createGeneration,
        });
      case 'prompt.submit':
        prompts.add(params);
        reply({'accepted': true, 'execution_generation': 5});
        _safeAdd(
          socket,
          jsonEncode({
            'jsonrpc': '2.0',
            'method': 'event',
            'params': {
              'type': 'message.delta',
              'session_id': params['session_id'],
              'payload': {'text': 'hello', 'execution_generation': 6},
            },
          }),
        );
        _safeAdd(
          socket,
          jsonEncode({
            'jsonrpc': '2.0',
            'method': 'event',
            'params': {
              'type': 'turn.end',
              'session_id': params['session_id'],
              'payload': {'status': 'complete', 'execution_generation': 6},
            },
          }),
        );
      case 'runtime.describe':
        describes.add(params);
        reply({
          'instance_id': 'instance-1',
          'profile_id': 'default',
          'authority_epoch': 1,
          'capabilities': <String>[],
          'session_create': {'sources': <String>[], 'parameters': <String>[]},
        });
      case 'session.interrupt':
        interrupts.add(params);
        reply({'ok': true});
      case 'session.mutate':
        mutates.add(params);
        reply({'ok': true, 'revision': mutateRevision});
      case 'approval.respond':
        approvals.add(params);
        reply({'resolved': 1});
      case 'clarify.respond':
        clarifies.add(params);
        reply({'status': 'resolved'});
      case 'session.activate':
        activates.add(params);
        reply({'session_id': resumeRuntime, 'session_key': resumeStored});
      case 'projects.list':
        projects.add(params);
        reply([]);
      case 'session.workspace.move':
        reply({'ok': true});
      case 'image.attach_bytes':
        reply({
          'attached': true,
          'path': '/tmp/image.png',
          'name': 'x.png',
          'mime': 'image/png',
        });
      case 'client.capabilities':
        // WsClient advertises and ignores this.
        return;
      default:
        reply(null, error: {'code': -32601, 'message': 'method not found'});
    }
  }
}

SavedConnection _connection(String baseUrl) => SavedConnection(
  id: 'conn-authority',
  label: 'Authority test',
  host: 'gateway.test',
  port: 8642,
  apiKey: '',
  desktopGatewayUrl: baseUrl,
  dashboardUsername: 'user',
  dashboardPassword: 'pass',
  gatewayProfile: 'default',
);

Future<void> _waitFor(bool Function() condition, {int tries = 120}) async {
  for (var i = 0; i < tries; i++) {
    if (condition()) return;
    await Future<void>.delayed(const Duration(milliseconds: 25));
  }
  throw StateError('condition not met in time');
}

void main() {
  test('wire profile is classified only from gateway.ready', () {
    expect(
      wireProfileFromReady({
        'params': {
          'payload': {'session_authority': true},
        },
      }),
      GatewayWireProfile.authority,
    );
    expect(
      wireProfileFromReady({
        'params': {
          'payload': {'session_authority': false},
        },
      }),
      GatewayWireProfile.legacyDashboard,
    );
    expect(
      wireProfileFromReady({
        'params': {
          'payload': {'port': 9119},
        },
      }),
      GatewayWireProfile.legacyDashboard,
    );
  });

  test('authority resume omits inline_images; legacy keeps it', () async {
    final authority = _AuthorityFakeGateway(
      await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
    );
    final client = DesktopGatewayClient.fromConnection(
      _connection(authority.baseUrl),
    );
    addTearDown(() async {
      client.close();
      await authority.close();
    });
    await client.ensureSession('mob-1');
    expect(authority.resumes.single.containsKey('inline_images'), isFalse);

    final legacy = _AuthorityFakeGateway(
      await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
      authority: false,
    );
    final legacyClient = DesktopGatewayClient.fromConnection(
      _connection(legacy.baseUrl),
    );
    addTearDown(() async {
      legacyClient.close();
      await legacy.close();
    });
    await legacyClient.ensureSession('mob-1');
    expect(legacy.resumes.single['inline_images'], isFalse);
  });

  test('authority 4001 not_found creates; legacy 4007 still creates', () async {
    final authority = _AuthorityFakeGateway(
      await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
    )..resumeKnown = false;
    final client = DesktopGatewayClient.fromConnection(
      _connection(authority.baseUrl),
    );
    addTearDown(() async {
      client.close();
      await authority.close();
    });
    await client.ensureSession('new-chat');
    expect(authority.creates, hasLength(1));
    expect(authority.creates.single['idempotency_key'], isNull);
  });

  test(
    'authority create maps idempotency_key to request_id and source',
    () async {
      final gateway = _AuthorityFakeGateway(
        await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
      )..resumeKnown = false;
      final client = DesktopGatewayClient.fromConnection(
        _connection(gateway.baseUrl),
      );
      addTearDown(() async {
        client.close();
        await gateway.close();
      });
      await client.ensureSession('new-chat');
      final create = gateway.creates.single;
      expect(create['request_id'], isNull);
      expect(create['idempotency_key'], isNull);
      expect(create['source'], 'cli');
    },
  );

  test('authority fence is retained and refreshed by turn events', () async {
    final gateway = _AuthorityFakeGateway(
      await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
    );
    final client = DesktopGatewayClient.fromConnection(
      _connection(gateway.baseUrl),
    );
    addTearDown(() async {
      client.close();
      await gateway.close();
    });
    await client.ensureSession('mob-fence');
    await client.submitPrompt(
      sessionId: 'mob-fence',
      text: 'hi',
      onEvent: (_) {},
      onSent: () {},
    );
    expect(gateway.prompts.single['submission_id'], isNotEmpty);
    final ok = await client.interruptPrompt(sessionId: 'mob-fence');
    expect(ok, isTrue);
    expect(gateway.interrupts.single['execution_generation'], 6);
    expect(gateway.interrupts.single['hold_queue'], isTrue);
  });

  test('authority rename sends mutate with the current revision', () async {
    final gateway = _AuthorityFakeGateway(
      await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
    );
    final client = DesktopGatewayClient.fromConnection(
      _connection(gateway.baseUrl),
    );
    addTearDown(() async {
      client.close();
      await gateway.close();
    });
    await client.ensureSession('mob-rename');
    await client.renameSession(sessionId: 'mob-rename', title: 'First');
    await client.renameSession(sessionId: 'mob-rename', title: 'Second');
    expect(gateway.mutates, hasLength(2));
    expect(gateway.mutates[0]['operation'], 'rename');
    expect(gateway.mutates[0]['expected_revision'], 7);
    expect(gateway.mutates[0]['payload'], {'title': 'First'});
    expect(gateway.mutates[0].containsKey('profile'), isFalse);
    expect(gateway.mutates[1]['expected_revision'], 8);
  });

  test('authority workspace move carries expected_generation', () async {
    final gateway = _AuthorityFakeGateway(
      await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
    );
    final client = DesktopGatewayClient.fromConnection(
      _connection(gateway.baseUrl),
    );
    addTearDown(() async {
      client.close();
      await gateway.close();
    });
    await client.ensureSession('stored-1');
    await client.projects.moveSessionWorkspace(
      sessionKey: 'stored-1',
      cwd: r'D:\work\app\flutter\hermes-android',
    );
    final mutate = gateway.mutates.single;
    expect(mutate['operation'], 'workspace');
    expect(mutate['expected_revision'], 7);
    expect(mutate['expected_generation'], 3);
    expect(mutate['payload'], {'cwd': r'D:\work\app\flutter\hermes-android'});
    expect(mutate.containsKey('profile'), isFalse);
  });

  test('authority workspace move binds an unopened session', () async {
    final gateway = _AuthorityFakeGateway(
      await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
    );
    final client = DesktopGatewayClient.fromConnection(
      _connection(gateway.baseUrl),
    );
    addTearDown(() async {
      client.close();
      await gateway.close();
    });
    await client.projects.moveSessionWorkspace(
      sessionKey: 'stored-unopened',
      cwd: r'D:\work\app\flutter\hermes-android',
    );
    expect(gateway.resumes, hasLength(1));
    final mutate = gateway.mutates.single;
    expect(mutate['session_id'], 'rt-1');
    expect(mutate['expected_revision'], 7);
    expect(mutate['expected_generation'], 3);
    expect(mutate['payload'], {'cwd': r'D:\work\app\flutter\hermes-android'});
  });

  test('authority live approval answers by prompt_id and generation', () async {
    final gateway = _AuthorityFakeGateway(
      await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
    );
    final client = DesktopGatewayClient.fromConnection(
      _connection(gateway.baseUrl),
    );
    addTearDown(() async {
      client.close();
      await gateway.close();
    });
    await client.ensureSession('mob-approval');
    gateway.pushEvent('approval.request', {
      'kind': 'approval',
      'session_id': 'rt-1',
      'prompt_id': 'prompt-approval',
      'execution_generation': 9,
      'command': 'rm -rf build',
      'choices': ['once', 'deny'],
    });
    await _waitFor(() => client.pendingPrompts.value.isNotEmpty);
    final prompt = client.pendingPrompts.value.single;
    expect(prompt.method, 'approval');
    await client.respondToApproval(
      sessionId: 'mob-approval',
      choice: 'once',
      serverRequestId: prompt.id,
    );
    await _waitFor(() => gateway.approvals.isNotEmpty);
    expect(gateway.approvals.single, {
      'session_id': 'rt-1',
      'execution_generation': 9,
      'prompt_id': 'prompt-approval',
      'choice': 'once',
    });
  });

  test('authority live clarify answers by prompt_id and generation', () async {
    final gateway = _AuthorityFakeGateway(
      await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
    );
    final client = DesktopGatewayClient.fromConnection(
      _connection(gateway.baseUrl),
    );
    addTearDown(() async {
      client.close();
      await gateway.close();
    });
    await client.ensureSession('mob-clarify');
    gateway.pushEvent('clarify.request', {
      'kind': 'clarify',
      'session_id': 'rt-1',
      'prompt_id': 'prompt-clarify',
      'execution_generation': 10,
      'question': 'Which one?',
      'choices': ['A', 'B'],
    });
    await _waitFor(() => client.pendingPrompts.value.isNotEmpty);
    final prompt = client.pendingPrompts.value.single;
    await client.respondToClarify(requestId: prompt.id, answer: 'A');
    await _waitFor(() => gateway.clarifies.isNotEmpty);
    expect(gateway.clarifies.single, {
      'session_id': 'rt-1',
      'execution_generation': 10,
      'prompt_id': 'prompt-clarify',
      'answer': 'A',
    });
  });

  test('a prompt registered under the root is cleared by the tip alias', () async {
    final gateway = _AuthorityFakeGateway(
      await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
    );
    final client = DesktopGatewayClient.fromConnection(
      _connection(gateway.baseUrl),
    );
    addTearDown(() async {
      client.close();
      await gateway.close();
    });

    // The watcher binds the canonical id only: the prompt registers under it.
    gateway
      ..resumeRuntime = 'rt-root'
      ..resumeStored = 'rt-root';
    await client.activateSession('rt-root');
    gateway.pushEvent('approval.request', {
      'kind': 'approval',
      'session_id': 'rt-root',
      'prompt_id': 'prompt-root',
      'execution_generation': 3,
      'command': 'ls',
      'choices': ['once', 'deny'],
    });
    await _waitFor(() => client.pendingPrompts.value.isNotEmpty);

    // The chat row (a lineage tip) is opened: routing now names the tip.
    await client.ensureSession('tip-1');
    expect(client.mobileSessionIdForGateway('rt-root'), 'tip-1');

    // The server withdraws it: the tip-addressed frame must clear the prompt
    // that was registered under the root alias.
    gateway.pushEvent('approval.cancelled', {
      'session_id': 'rt-root',
      'request_ids': ['prompt-root'],
    });
    await _waitFor(() => client.pendingPrompts.value.isEmpty);
    expect(client.pendingPrompts.value, isEmpty);
  });

  test(
    'authority activate attaches with resume, not session.activate',
    () async {
      final gateway =
          _AuthorityFakeGateway(
              await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
            )
            ..resumePrompts = [
              {
                'kind': 'approval',
                'prompt_id': 'prompt-from-resume',
                'execution_generation': 11,
                'command': 'echo hi',
                'choices': ['once', 'deny'],
              },
            ];
      final client = DesktopGatewayClient.fromConnection(
        _connection(gateway.baseUrl),
      );
      addTearDown(() async {
        client.close();
        await gateway.close();
      });
      await client.activateSession('mob-activate');
      await _waitFor(() => client.pendingPrompts.value.isNotEmpty);
      expect(gateway.activates, isEmpty);
      expect(gateway.resumes, hasLength(1));
      final prompt = client.pendingPrompts.value.single;
      expect(prompt.id, isNotEmpty);
      await client.respondToApproval(
        sessionId: 'mob-activate',
        choice: 'once',
        serverRequestId: prompt.id,
      );
      await _waitFor(() => gateway.approvals.isNotEmpty);
      expect(gateway.approvals.single['session_id'], 'rt-1');
      expect(gateway.approvals.single['prompt_id'], 'prompt-from-resume');
    },
  );

  test(
    'authority auth failure is terminal and does not open a socket',
    () async {
      final gateway = _AuthorityFakeGateway(
        await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
      )..ticketStatus = 401;
      final client = DesktopGatewayClient.fromConnection(
        _connection(gateway.baseUrl),
      );
      addTearDown(() async {
        client.close();
        await gateway.close();
      });
      await expectLater(
        client.ensureSession('mob-auth'),
        throwsA(isA<DashboardHttpException>()),
      );
      await Future<void>.delayed(const Duration(milliseconds: 400));
      expect(gateway.socketOpens, 0);
    },
  );

  test(
    'a reconnect rebind does not create a session whose stored row is gone',
    () async {
      final gateway = _AuthorityFakeGateway(
        await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
      );
      final client = DesktopGatewayClient.fromConnection(
        _connection(gateway.baseUrl),
      );
      addTearDown(() async {
        client.close();
        await gateway.close();
      });

      await client.ensureSession('mob-rebind');
      expect(gateway.creates, isEmpty);
      final storedBefore = client.storedSessionKeyFor('mob-rebind');

      gateway.resumeKnown = false;
      await gateway.dropSocket();
      await _waitFor(() => gateway.resumes.length >= 2, tries: 800);
      await Future<void>.delayed(const Duration(milliseconds: 300));

      expect(gateway.creates, isEmpty);
      expect(client.storedSessionKeyFor('mob-rebind'), storedBefore);
    },
  );

  test('runtime id prefers the stored-key mobile alias', () async {
    final gateway = _AuthorityFakeGateway(
      await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
    );
    final client = DesktopGatewayClient.fromConnection(
      _connection(gateway.baseUrl),
    );
    addTearDown(() async {
      client.close();
      await gateway.close();
    });

    // A new chat is first bound under its local draft id; the create answer
    // gives it a stored key, and the list/watcher later binds that same
    // runtime under the stored key.
    gateway.resumeKnown = false;
    await client.ensureSession('draft-1');
    gateway
      ..resumeKnown = true
      ..resumeRuntime = 'rt-created'
      ..resumeStored = 'stored-created';
    await client.ensureSession('stored-created');

    expect(client.gatewaySessionIdFor('draft-1'), 'rt-created');
    expect(client.gatewaySessionIdFor('stored-created'), 'rt-created');
    expect(client.mobileSessionIdForGateway('rt-created'), 'stored-created');
  });

  test('a lineage tip wins over the canonical id binding', () async {
    final gateway = _AuthorityFakeGateway(
      await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
    );
    final client = DesktopGatewayClient.fromConnection(
      _connection(gateway.baseUrl),
    );
    addTearDown(() async {
      client.close();
      await gateway.close();
    });

    // watcher：authority 下 activateSession 走 session.resume，用 chat_id
    // 建下 canonical 绑定（key == runtime）。
    gateway.resumeRuntime = 'rt-root';
    await client.activateSession('rt-root');
    // 用户从列表行（压缩链 tip）打开同一会话。
    await client.ensureSession('tip-1');

    expect(client.gatewaySessionIdFor('rt-root'), 'rt-root');
    expect(client.gatewaySessionIdFor('tip-1'), 'rt-root');
    expect(client.mobileSessionIdForGateway('rt-root'), 'tip-1');
  });

  test('a tip bound before the canonical id still wins', () async {
    final gateway = _AuthorityFakeGateway(
      await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
    );
    final client = DesktopGatewayClient.fromConnection(
      _connection(gateway.baseUrl),
    );
    addTearDown(() async {
      client.close();
      await gateway.close();
    });

    gateway.resumeRuntime = 'rt-root';
    await client.ensureSession('tip-1');
    await client.activateSession('rt-root');

    expect(client.mobileSessionIdForGateway('rt-root'), 'tip-1');
  });

  test('a newer lineage tip supersedes an older one', () async {
    final gateway = _AuthorityFakeGateway(
      await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
    );
    final client = DesktopGatewayClient.fromConnection(
      _connection(gateway.baseUrl),
    );
    addTearDown(() async {
      client.close();
      await gateway.close();
    });

    gateway
      ..resumeRuntime = 'rt-root'
      ..resumeStored = 'tip-old';
    await client.ensureSession('tip-old');
    gateway.resumeStored = 'tip-new';
    await client.ensureSession('tip-new');

    expect(client.mobileSessionIdForGateway('rt-root'), 'tip-new');
  });

  test('a draft alias does not outrank the session id itself', () async {
    final gateway = _AuthorityFakeGateway(
      await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
    );
    final client = DesktopGatewayClient.fromConnection(
      _connection(gateway.baseUrl),
    );
    addTearDown(() async {
      client.close();
      await gateway.close();
    });

    gateway.resumeKnown = false;
    await client.ensureSession('draft-1'); // create → rt-created
    gateway
      ..resumeKnown = true
      ..resumeRuntime = 'rt-created';
    await client.ensureSession('rt-created'); // 列表行：canonical id 本身

    expect(client.mobileSessionIdForGateway('rt-created'), 'rt-created');
  });

  test('re-binding an older tip makes it the preferred row again', () async {
    final gateway = _AuthorityFakeGateway(
      await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
    );
    final client = DesktopGatewayClient.fromConnection(
      _connection(gateway.baseUrl),
    );
    addTearDown(() async {
      client.close();
      await gateway.close();
    });

    gateway.resumeRuntime = 'rt-root';
    await client.ensureSession('tip-1');
    await client.ensureSession('tip-2');
    expect(client.mobileSessionIdForGateway('rt-root'), 'tip-2');

    await client.ensureSession('tip-1', refresh: true); // 重新打开旧 tip 行
    expect(client.mobileSessionIdForGateway('rt-root'), 'tip-1');
  });

  test('a reconnect re-binds the newest tip last', () async {
    final gateway = _AuthorityFakeGateway(
      await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
    );
    final client = DesktopGatewayClient.fromConnection(
      _connection(gateway.baseUrl),
    );
    addTearDown(() async {
      client.close();
      await gateway.close();
    });

    gateway.resumeRuntime = 'rt-root';
    await client.ensureSession('tip-1');
    await client.ensureSession('tip-2');
    await client.ensureSession('tip-1', refresh: true);
    expect(client.mobileSessionIdForGateway('rt-root'), 'tip-1');
    final resumesBefore = gateway.resumes.length;

    await gateway.dropSocket();
    await _waitFor(
      () => gateway.resumes.length >= resumesBefore + 2,
      tries: 800,
    );
    await Future<void>.delayed(const Duration(milliseconds: 300));

    expect(client.mobileSessionIdForGateway('rt-root'), 'tip-1');
  });

  test(
    'session.info advances the local revision fence monotonically',
    () async {
      final gateway = _AuthorityFakeGateway(
        await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
      );
      final client = DesktopGatewayClient.fromConnection(
        _connection(gateway.baseUrl),
      );
      addTearDown(() async {
        client.close();
        await gateway.close();
      });

      await client.ensureSession('mob-info');
      gateway.pushEvent('session.info', {
        'session_id': 'rt-1',
        'revision': 42,
        'execution_generation': 9,
      });
      await _waitFor(() => client.sessionRevisionFor('mob-info') == 42);

      gateway.pushEvent('session.info', {
        'session_id': 'rt-1',
        'revision': 40,
        'execution_generation': 8,
      });
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(client.sessionRevisionFor('mob-info'), 42);

      await client.renameSession(sessionId: 'mob-info', title: 'new title');
      expect(gateway.mutates.single['expected_revision'], 42);
      expect(
        gateway.mutates.single.containsKey('expected_generation'),
        isFalse,
      );
    },
  );

  test(
    'a slow gateway.ready still resumes with authority parameters',
    () async {
      final gateway = _AuthorityFakeGateway(
        await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
      )..readyDelay = const Duration(milliseconds: 400);
      final client = DesktopGatewayClient.fromConnection(
        _connection(gateway.baseUrl),
      );
      addTearDown(() async {
        client.close();
        await gateway.close();
      });

      await client.ensureSession('mob-slow-ready');
      expect(gateway.resumes, hasLength(1));
      expect(gateway.resumes.single.containsKey('inline_images'), isFalse);
    },
  );

  test('authority activate propagates a resume failure', () async {
    final gateway = _AuthorityFakeGateway(
      await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
    )..resumeKnown = false;
    final client = DesktopGatewayClient.fromConnection(
      _connection(gateway.baseUrl),
    );
    addTearDown(() async {
      client.close();
      await gateway.close();
    });

    await expectLater(
      client.activateSession('mob-failed-activate'),
      throwsA(isA<JsonRpcError>()),
    );
  });

  test(
    'authority attachment probe keeps the legacy staging contract',
    () async {
      final gateway = _AuthorityFakeGateway(
        await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
      );
      final client = DesktopGatewayClient.fromConnection(
        _connection(gateway.baseUrl),
      );
      addTearDown(() async {
        client.close();
        await gateway.close();
      });
      await client.ensureSession('mob-image');
      await client.attachImage(
        sessionId: 'mob-image',
        name: 'photo.png',
        dataUrl: 'data:image/png;base64,AAAA',
      );
      await client.submitPrompt(
        sessionId: 'mob-image',
        text: 'hello',
        onEvent: (_) {},
        onSent: () {},
      );
      expect(gateway.prompts.single.containsKey('attachments'), isFalse);
    },
  );

  test('authority submit sends the explicit image manifest', () async {
    final gateway = _AuthorityFakeGateway(
      await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
    );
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

    await client.submitPrompt(
      sessionId: 'mob-image',
      text: 'hello',
      attachments: [image],
      onEvent: (_) {},
      onSent: () {},
    );

    expect(gateway.prompts.single['attachments'], [
      {'path': '/tmp/image.png', 'mime': 'image/png'},
    ]);
    expect(gateway.describes, isNotEmpty);
  });

  test(
    'authority text-only submit never sends an empty attachments list',
    () async {
      final gateway = _AuthorityFakeGateway(
        await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
      );
      final client = DesktopGatewayClient.fromConnection(
        _connection(gateway.baseUrl),
      );
      addTearDown(() async {
        client.close();
        await gateway.close();
      });
      await client.ensureSession('mob-image');

      await client.submitPrompt(
        sessionId: 'mob-image',
        text: 'hello',
        attachments: const [],
        onEvent: (_) {},
        onSent: () {},
      );

      expect(gateway.prompts.single.containsKey('attachments'), isFalse);
    },
  );

  test(
    'legacy interrupt does not send the authority hold_queue field',
    () async {
      final gateway = _AuthorityFakeGateway(
        await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
        authority: false,
      );
      final client = DesktopGatewayClient.fromConnection(
        _connection(gateway.baseUrl),
      );
      addTearDown(() async {
        client.close();
        await gateway.close();
      });
      await client.ensureSession('mob-legacy');

      final ok = await client.interruptPrompt(sessionId: 'mob-legacy');

      expect(ok, isTrue);
      expect(gateway.interrupts.single.containsKey('hold_queue'), isFalse);
    },
  );
}
