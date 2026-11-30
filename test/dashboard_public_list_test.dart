import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  test('public list skips auth and parses a bare list', () async {
    final client = DashboardClient(
      host: 'dashboard.test',
      port: 9119,
      httpClient: MockClient((request) async {
        expect(request.url.path, '/api/dashboard/plugins');
        expect(request.headers['cookie'], isNull);
        expect(request.headers['x-hermes-session-token'], isNull);
        return http.Response(
          jsonEncode([
            {'name': 'user-todo', 'has_api': true},
          ]),
          200,
        );
      }),
    );
    addTearDown(client.close);

    final rows = await client.apiGetPublicList('dashboard/plugins');

    expect(rows, hasLength(1));
    expect((rows.single as Map)['name'], 'user-todo');
  });

  test('public list throws a typed status for a non-200 response', () async {
    final client = DashboardClient(
      host: 'dashboard.test',
      port: 9119,
      httpClient: MockClient((_) async => http.Response('missing', 404)),
    );
    addTearDown(client.close);

    await expectLater(
      client.apiGetPublicList('dashboard/plugins'),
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
