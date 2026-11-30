import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/models/user_todo.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/services/user_todo_client.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

DashboardClient _dashboard(MockClient mock) => DashboardClient(
  host: 'dashboard.test',
  port: 9119,
  proxied: true,
  httpClient: mock,
);

void main() {
  test('page sends status/limit/profile and parses counts', () async {
    final client = _dashboard(
      MockClient((request) async {
        expect(request.url.path, '/api/plugins/user-todo/items');
        expect(request.url.queryParameters['status'], 'open');
        expect(request.url.queryParameters['limit'], '500');
        expect(request.url.queryParameters['profile'], 'peter');
        return http.Response(
          jsonEncode({
            'items': [
              {'id': 1, 'title': 'ship it', 'status': 'open'},
            ],
            'counts': {'open': 1, 'done': 0, 'archived': 0, 'total': 1},
            'total': 1,
            'projects': ['hermes-android'],
          }),
          200,
        );
      }),
    );
    addTearDown(client.close);
    final todos = UserTodoClient(dashboard: client, profile: ' peter ');

    final page = await todos.page();

    expect(page.items.single.title, 'ship it');
    expect(page.counts.open, 1);
    expect(page.projects, ['hermes-android']);
  });

  test('blank profile sends no profile query', () async {
    final client = _dashboard(
      MockClient((request) async {
        expect(request.url.queryParameters.containsKey('profile'), isFalse);
        expect(request.url.queryParameters.containsKey('q'), isFalse);
        expect(request.url.queryParameters.containsKey('project'), isFalse);
        return http.Response(jsonEncode({'items': [], 'total': 0}), 200);
      }),
    );
    addTearDown(client.close);
    final todos = UserTodoClient(dashboard: client, profile: '   ');

    await todos.page();
  });

  test('archive/reopen/delete hit their endpoints', () async {
    final calls = <String>[];
    final client = _dashboard(
      MockClient((request) async {
        calls.add('${request.method} ${request.url.path}');
        if (request.method == 'DELETE') {
          return http.Response(jsonEncode({'ok': true, 'deleted': true}), 200);
        }
        return http.Response(
          jsonEncode({
            'ok': true,
            'item': {'id': 4, 'title': 'item', 'status': 'open'},
          }),
          200,
        );
      }),
    );
    addTearDown(client.close);
    final todos = UserTodoClient(dashboard: client);

    await todos.archive(4);
    await todos.reopen(4);
    await todos.delete(4);

    expect(calls, [
      'POST /api/plugins/user-todo/items/4/archive',
      'POST /api/plugins/user-todo/items/4/reopen',
      'DELETE /api/plugins/user-todo/items/4',
    ]);
  });

  test('counts reads the flat object and projects unwraps its list', () async {
    final client = _dashboard(
      MockClient((request) async {
        if (request.url.path.endsWith('/counts')) {
          return http.Response(
            jsonEncode({'open': 2, 'done': 1, 'archived': 0, 'total': 3}),
            200,
          );
        }
        expect(request.url.path, '/api/plugins/user-todo/projects');
        return http.Response(
          jsonEncode({
            'ok': true,
            'projects': ['a', 'b'],
          }),
          200,
        );
      }),
    );
    addTearDown(client.close);
    final todos = UserTodoClient(dashboard: client);

    final counts = await todos.counts();
    final projects = await todos.projects();

    expect(counts.open, 2);
    expect(counts.total, 3);
    expect(projects, ['a', 'b']);
  });

  test('actions parse the item envelope and hit the right path', () async {
    final calls = <String>[];
    final client = _dashboard(
      MockClient((request) async {
        calls.add('${request.method} ${request.url.path}');
        return http.Response(
          jsonEncode({
            'ok': true,
            'item': {'id': 4, 'title': 'done', 'status': 'done'},
          }),
          200,
        );
      }),
    );
    addTearDown(client.close);
    final todos = UserTodoClient(dashboard: client, profile: 'sol');

    final item = await todos.complete(4);

    expect(item.id, 4);
    expect(item.status.name, 'done');
    expect(calls, ['POST /api/plugins/user-todo/items/4/complete']);
  });

  test('create posts the trimmed payload and parses the item', () async {
    late Map<String, dynamic> body;
    final client = _dashboard(
      MockClient((request) async {
        expect(request.method, 'POST');
        expect(request.url.path, '/api/plugins/user-todo/items');
        body = jsonDecode(request.body) as Map<String, dynamic>;
        return http.Response(
          jsonEncode({
            'ok': true,
            'item': {'id': 13, 'title': 'new', 'status': 'open'},
          }),
          200,
        );
      }),
    );
    addTearDown(client.close);
    final todos = UserTodoClient(dashboard: client, profile: 'peter');

    final item = await todos.create(
      title: '  new  ',
      priority: UserTodoPriority.high,
      kind: UserTodoKind.decision,
      dueAt: DateTime(2026, 12, 1),
      project: ' hermes-android ',
    );

    expect(item.id, 13);
    expect(body['title'], 'new');
    expect(body['priority'], 'high');
    expect(body['kind'], 'decision');
    expect(
      body['due_at'],
      '${DateTime(2026, 12, 1).millisecondsSinceEpoch ~/ 1000}',
    );
    expect(body['project'], 'hermes-android');
  });

  test(
    'update patches only supplied fields and can clear the due date',
    () async {
      late Map<String, dynamic> body;
      final client = _dashboard(
        MockClient((request) async {
          expect(request.method, 'PATCH');
          expect(request.url.path, '/api/plugins/user-todo/items/4');
          body = jsonDecode(request.body) as Map<String, dynamic>;
          return http.Response(
            jsonEncode({
              'ok': true,
              'item': {'id': 4, 'title': 'edited', 'status': 'open'},
            }),
            200,
          );
        }),
      );
      addTearDown(client.close);
      final todos = UserTodoClient(dashboard: client);

      final item = await todos.update(4, title: ' edited ', clearDue: true);

      expect(item.title, 'edited');
      expect(body['title'], 'edited');
      expect(body.containsKey('due_at'), isTrue);
      expect(body['due_at'], isNull);
      expect(body.containsKey('priority'), isFalse);
    },
  );

  test('a 404 action is typed for the screen to classify', () async {
    final client = _dashboard(
      MockClient((_) async => http.Response('missing', 404)),
    );
    addTearDown(client.close);
    final todos = UserTodoClient(dashboard: client);

    await expectLater(
      todos.complete(4),
      throwsA(
        isA<DashboardHttpException>().having(
          (error) => error.statusCode,
          'statusCode',
          404,
        ),
      ),
    );
  });
}
