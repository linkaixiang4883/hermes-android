import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/services/dashboard_rest_client.dart';
import 'package:hermes_android/core/services/hermes_rest_client.dart';
import 'package:hermes_android/core/utils/chat_history_paging.dart';

DashboardRestClient _client(MockClient httpClient, {String? profile = 'sol'}) {
  return DashboardRestClient(
    DashboardClient(
      host: 'dashboard.test',
      port: 9119,
      proxied: true,
      gatewayProfile: profile,
      httpClient: httpClient,
    ),
    gatewayProfile: profile,
  );
}

void main() {
  test('reads the dashboard sessions envelope with recency and profile', () async {
    late Uri seen;
    final client = _client(
      MockClient((request) async {
        seen = request.url;
        return http.Response(
          jsonEncode({
            'sessions': [
              {'id': 's1', 'title': 'One', 'last_active': 10, 'profile': 'sol'},
            ],
            'total': 2,
            'limit': 1,
            'offset': 0,
            'storage': <String, String>{},
          }),
          200,
        );
      }),
    );

    final page = await client.getSessionsPage(limit: 1);

    expect(seen.host, 'dashboard.test');
    expect(seen.port, 9119);
    expect(seen.queryParameters['order'], 'recent');
    expect(seen.queryParameters['limit'], '1');
    expect(seen.queryParameters['profile'], 'sol');
    expect(page.sessions.single.id, 's1');
    expect(page.hasMore, isTrue);
  });

  test('keeps hidden rows for paging and prefers display_content', () async {
    late Uri seen;
    final client = _client(
      MockClient((request) async {
        seen = request.url;
        return http.Response(
          jsonEncode({
            'messages': [
              {'role': 'user', 'content': 'hello'},
              {'role': 'system', 'content': 'scaffold', 'display_kind': 'hidden'},
              {
                'role': 'assistant',
                'content': 'raw storage form',
                'display_content': 'display form',
              },
            ],
            'pagination': {'limit': 10, 'offset': 0},
          }),
          200,
        );
      }),
    );

    final messages = await client.getMessages(
      's1',
      limit: 10,
      latest: true,
      includeCompacted: true,
    );

    expect(seen.queryParameters['include_compacted'], 'true');
    expect(messages, hasLength(3));
    expect(messages.last['content'], 'display form');
    expect(messages.last['raw_content'], 'raw storage form');
    expect(
      messages.any((message) => message['display_kind'] == 'hidden'),
      isTrue,
    );
  });

  test('a full dashboard page with a hidden row still advances the offset', () async {
    final offsets = <int>[];
    final client = _client(
      MockClient((request) async {
        final offset = int.tryParse(request.url.queryParameters['offset'] ?? '0') ?? 0;
        offsets.add(offset);
        final rows = offset == 0
            ? <Map<String, dynamic>>[
                {'id': 1, 'role': 'assistant', 'content': 'tail'},
                for (var i = 2; i <= 100; i++)
                  {
                    'role': 'system',
                    'content': 'compaction scaffold',
                    'display_kind': 'hidden',
                  },
              ]
            : <Map<String, dynamic>>[
                {'id': 200, 'role': 'user', 'content': 'prompt'},
                {'id': 201, 'role': 'assistant', 'content': 'answer'},
              ];
        return http.Response(
          jsonEncode({
            'messages': rows,
            'pagination': {'limit': 100, 'offset': offset},
          }),
          200,
        );
      }),
    );

    final merged = await loadRecentChatHistory(
      loadPage: (offset) => client.getMessages(
        's1',
        limit: 100,
        offset: offset,
        latest: true,
        includeCompacted: true,
      ),
    );

    expect(offsets, [0, 100]);
    expect(merged, hasLength(102));
  });

  test('reads the bare dashboard session object', () async {
    final client = _client(
      MockClient((request) async {
        expect(request.url.path, '/api/sessions/s1');
        return http.Response(
          jsonEncode({'id': 's1', 'title': 'One', 'message_count': 3}),
          200,
        );
      }),
    );

    final session = await client.getSessionById('s1');

    expect(session?.id, 's1');
    expect(session?.title, 'One');
  });

  test('maps search lineage_root onto Session.lineageRootId', () async {
    final client = _client(
      MockClient((request) async {
        expect(request.url.path, '/api/sessions/search');
        expect(request.url.queryParameters['q'], 'Old pin');
        return http.Response(
          jsonEncode({
            'results': [
              {
                'id': 'tip-id',
                'session_id': 'tip-id',
                'lineage_root': 'root-id',
                'title': 'Old pin',
                'last_active': 5,
              },
            ],
          }),
          200,
        );
      }),
    );

    final page = await client.getSessionsPage(title: 'Old pin');

    expect(page.sessions, hasLength(1));
    expect(page.sessions.single.id, 'tip-id');
    expect(page.sessions.single.lineageRootId, 'root-id');
  });

  test('resolves the compressed session tip', () async {
    final client = _client(
      MockClient((request) async {
        expect(request.url.path, '/api/sessions/root/latest-descendant');
        return http.Response(jsonEncode({'session_id': 'tip'}), 200);
      }),
    );

    expect(await client.resolveLatestDescendant('root'), 'tip');
  });

  test('derives is_internal_child from model_config on detail', () async {
    final client = _client(
      MockClient((_) async => http.Response(
        jsonEncode({
          'id': 'child',
          'title': 'Delegate child',
          'model_config': jsonEncode({'_delegate_from': 'parent'}),
        }),
        200,
      )),
    );

    final row = await client.getSession('child');

    expect(row['is_internal_child'], isTrue);
  });

  test('treats a dashboard 404 delete as already removed', () async {
    final client = _client(
      MockClient((_) async => http.Response('{"detail":"not found"}', 404)),
    );

    await client.deleteSession('gone');
  });

  test('does not silently support model REST writes', () async {
    final client = _client(MockClient((_) async => http.Response('{}', 200)));

    expect(
      () => client.setSessionModel(
        sessionId: 's1',
        provider: 'p',
        model: 'm',
      ),
      throwsA(isA<UnsupportedError>()),
    );
  });

  test('pins through the 0.23.x fence and verifies an exact read-back', () async {
    final requests = <String>[];
    Map<String, dynamic>? patchBody;
    final client = _client(
      MockClient((request) async {
        requests.add('${request.method} ${request.url.path}?${request.url.query}');
        if (request.url.path == '/api/sessions/s1/mutation-snapshot') {
          return http.Response(
            jsonEncode({
              'session_id': 's1',
              'exists': true,
              'runtime_revision': 4,
              'runtime_generation': 9,
            }),
            200,
          );
        }
        if (request.method == 'PATCH') {
          expect(request.url.path, '/api/sessions/s1');
          expect(request.url.queryParameters['profile'], isNull);
          patchBody = Map<String, dynamic>.from(jsonDecode(request.body) as Map);
          return http.Response(
            jsonEncode({
              'ok': true,
              'session_id': 's1',
              'revision': 5,
              'execution_generation': 9,
              'operation': 'sidebar',
              'pinned': true,
            }),
            200,
          );
        }
        expect(request.url.path, '/api/sessions/s1');
        expect(request.url.queryParameters['profile'], 'sol');
        return http.Response(
          jsonEncode({'id': 's1', 'title': 'One', 'pinned': 1}),
          200,
        );
      }),
    );

    expect(
      await client.setSessionPinned(sessionId: 's1', pinned: true),
      isTrue,
    );
    expect(requests, hasLength(3));
    expect(requests.first, startsWith('GET /api/sessions/s1/mutation-snapshot'));
    expect(requests[1], startsWith('PATCH /api/sessions/s1'));
    expect(patchBody, containsPair('pinned', true));
    expect(patchBody, containsPair('expected_revision', 4));
    expect(patchBody, containsPair('profile', 'sol'));
    expect(patchBody!['request_id'], isA<String>());
  });

  test('does not fake a pin when the PATCH response disagrees', () async {
    final client = _client(
      MockClient((request) async {
        if (request.method == 'PATCH') {
          return http.Response(
            jsonEncode({
              'session': {'id': 's1', 'pinned': false},
            }),
            200,
          );
        }
        return http.Response(jsonEncode({'id': 's1', 'pinned': false}), 200);
      }),
    );

    expect(
      () => client.setSessionPinned(sessionId: 's1', pinned: true),
      throwsA(isA<FormatException>()),
    );
  });

  test('maps unsupported pin PATCH to SyncedPinsUnsupportedException', () async {
    final client = _client(
      MockClient((request) async {
        if (request.url.path == '/api/sessions/s1/mutation-snapshot') {
          return http.Response(
            jsonEncode({
              'session_id': 's1',
              'exists': true,
              'runtime_revision': 1,
              'runtime_generation': 2,
            }),
            200,
          );
        }
        return http.Response(
          jsonEncode({'detail': 'unsupported_session_field'}),
          400,
        );
      }),
    );

    expect(
      () => client.setSessionPinned(sessionId: 's1', pinned: true),
      throwsA(isA<SyncedPinsUnsupportedException>()),
    );
  });

  test('archives with a single atomic PATCH and verifies the read-back', () async {
    final bodies = <Map<String, dynamic>>[];
    final client = _client(
      MockClient((request) async {
        if (request.url.path == '/api/sessions/s1/mutation-snapshot') {
          return http.Response(
            jsonEncode({
              'session_id': 's1',
              'exists': true,
              'runtime_revision': 2,
              'runtime_generation': 3,
            }),
            200,
          );
        }
        if (request.method == 'PATCH') {
          bodies.add(Map<String, dynamic>.from(jsonDecode(request.body) as Map));
          return http.Response(
            jsonEncode({
              'ok': true,
              'session_id': 's1',
              'revision': 3,
              'execution_generation': 3,
              'operation': 'sidebar',
              'archived': true,
              'pinned': false,
            }),
            200,
          );
        }
        return http.Response(
          jsonEncode({'id': 's1', 'archived': 1, 'pinned': 0}),
          200,
        );
      }),
    );

    expect(
      await client.setSessionArchived(
        sessionId: 's1',
        archived: true,
        clearPin: true,
      ),
      isTrue,
    );
    expect(bodies, hasLength(1));
    expect(bodies.single, containsPair('archived', true));
    expect(bodies.single, containsPair('pinned', false));
    expect(bodies.single, containsPair('expected_revision', 2));
    expect(bodies.single, containsPair('profile', 'sol'));
    expect(bodies.single['request_id'], isA<String>());
  });

  test('normalizes raw detail flags to bool', () async {
    final client = _client(
      MockClient((_) async => http.Response(
        jsonEncode({'id': 's1', 'pinned': 1, 'archived': 0, 'hidden': 1}),
        200,
      )),
    );

    final row = await client.getSession('s1');

    expect(row['pinned'], isTrue);
    expect(row['archived'], isFalse);
    expect(row['hidden'], isTrue);
  });

  test('deletes with revision and generation fences', () async {
    late Uri deleteUri;
    final client = _client(
      MockClient((request) async {
        if (request.url.path == '/api/sessions/s1/mutation-snapshot') {
          return http.Response(
            jsonEncode({
              'session_id': 's1',
              'exists': true,
              'runtime_revision': 3,
              'runtime_generation': 7,
            }),
            200,
          );
        }
        deleteUri = request.url;
        return http.Response(jsonEncode({'ok': true}), 200);
      }),
    );

    await client.deleteSession('s1');

    expect(deleteUri.queryParameters['profile'], 'sol');
    expect(deleteUri.queryParameters['request_id'], isNotEmpty);
    expect(deleteUri.queryParameters['expected_revision'], '3');
    expect(deleteUri.queryParameters['expected_generation'], '7');
  });

  test('uses zero fences for an absent delete', () async {
    late Uri deleteUri;
    final client = _client(
      MockClient((request) async {
        if (request.url.path == '/api/sessions/gone/mutation-snapshot') {
          return http.Response(
            jsonEncode({
              'session_id': 'gone',
              'exists': false,
              'runtime_revision': 0,
              'runtime_generation': null,
            }),
            200,
          );
        }
        deleteUri = request.url;
        return http.Response(
          jsonEncode({'ok': true, 'already_absent': true}),
          200,
        );
      }),
    );

    await client.deleteSession('gone');

    expect(deleteUri.queryParameters['expected_revision'], '0');
    expect(deleteUri.queryParameters['expected_generation'], '0');
  });

  test('retries a revision conflict with a fresh snapshot and request id', () async {
    var snapshotCalls = 0;
    final deleteQueries = <Map<String, String>>[];
    final client = _client(
      MockClient((request) async {
        if (request.url.path == '/api/sessions/s1/mutation-snapshot') {
          snapshotCalls++;
          return http.Response(
            jsonEncode({
              'session_id': 's1',
              'exists': true,
              'runtime_revision': snapshotCalls == 1 ? 3 : 4,
              'runtime_generation': 7,
            }),
            200,
          );
        }
        deleteQueries.add(request.url.queryParameters);
        if (deleteQueries.length == 1) {
          return http.Response(
            jsonEncode({'detail': 'revision_conflict'}),
            409,
          );
        }
        return http.Response(jsonEncode({'ok': true}), 200);
      }),
    );

    await client.deleteSession('s1');

    expect(deleteQueries, hasLength(2));
    expect(deleteQueries.first['expected_revision'], '3');
    expect(deleteQueries.last['expected_revision'], '4');
    expect(
      deleteQueries.first['request_id'],
      isNot(deleteQueries.last['request_id']),
    );
    expect(snapshotCalls, 2);
  });

  test('does not swallow a 404 when the row still exists', () async {
    final client = _client(
      MockClient((request) async {
        if (request.url.path == '/api/sessions/s1/mutation-snapshot') {
          return http.Response(
            jsonEncode({
              'session_id': 's1',
              'exists': true,
              'runtime_revision': 1,
              'runtime_generation': 2,
            }),
            200,
          );
        }
        return http.Response(jsonEncode({'detail': 'not_found'}), 404);
      }),
    );

    expect(
      () => client.deleteSession('s1'),
      throwsA(isA<SessionNotFoundException>()),
    );
  });

  test('archives first, then unpins only when the detail read is still pinned', () async {
    final patchBodies = <Map<String, dynamic>>[];
    var detailReads = 0;
    final client = _client(
      MockClient((request) async {
        if (request.url.path == '/api/sessions/s1/mutation-snapshot') {
          return http.Response(
            jsonEncode({
              'session_id': 's1',
              'exists': true,
              'runtime_revision': patchBodies.length + 1,
              'runtime_generation': 2,
            }),
            200,
          );
        }
        if (request.method == 'PATCH') {
          patchBodies.add(
            Map<String, dynamic>.from(jsonDecode(request.body) as Map),
          );
          final pinning = patchBodies.last.containsKey('pinned');
          return http.Response(
            jsonEncode({
              'ok': true,
              'session_id': 's1',
              'revision': patchBodies.length + 1,
              'execution_generation': 2,
              'operation': 'sidebar',
              'archived': patchBodies.last['archived'] ?? true,
              if (pinning) 'pinned': patchBodies.last['pinned'],
            }),
            200,
          );
        }
        detailReads++;
        return http.Response(
          jsonEncode({
            'id': 's1',
            'archived': 1,
            'pinned': detailReads >= 2 ? 0 : 1,
          }),
          200,
        );
      }),
    );

    expect(
      await client.setSessionArchived(
        sessionId: 's1',
        archived: true,
        clearPin: false,
      ),
      isTrue,
    );
    expect(patchBodies, hasLength(2));
    expect(patchBodies.first['archived'], true);
    expect(patchBodies.first.containsKey('pinned'), isFalse);
    expect(patchBodies.last, containsPair('pinned', false));
  });
}
