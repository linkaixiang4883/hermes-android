import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  test('accepts the Webapp gateway-suffixed session cookie', () async {
    final client = DashboardClient(
      host: 'gateway.test',
      port: 9119,
      username: 'user',
      password: 'secret',
      httpClient: MockClient((request) async {
        if (request.url.path == '/auth/password-login') {
          return http.Response(
            '{"ok":true}',
            200,
            headers: {
              'set-cookie':
                  'hermes_session_at_abc123=TOK123; Path=/; HttpOnly; SameSite=Lax, '
                  'hermes_webapp_signin_abc123=BIND; Path=/; HttpOnly; SameSite=Lax',
            },
          );
        }
        if (request.url.path == '/api/auth/ws-ticket') {
          expect(
            request.headers['cookie'],
            'hermes_session_at_abc123=TOK123; hermes_webapp_signin_abc123=BIND',
          );
          return http.Response('{"ticket":"ONE_TIME"}', 200);
        }
        return http.Response('not found', 404);
      }),
    );
    addTearDown(client.close);

    expect(await client.mintWebSocketTicket(), 'ONE_TIME');
  });

  test('still accepts the standalone bare session cookie', () async {
    final client = DashboardClient(
      host: 'gateway.test',
      port: 9119,
      username: 'user',
      password: 'secret',
      httpClient: MockClient((request) async {
        if (request.url.path == '/auth/password-login') {
          return http.Response(
            '{"ok":true}',
            200,
            headers: {'set-cookie': 'hermes_session_at=TOK456; Path=/'},
          );
        }
        if (request.url.path == '/api/auth/ws-ticket') {
          expect(request.headers['cookie'], 'hermes_session_at=TOK456');
          return http.Response('{"ticket":"ONE_TIME"}', 200);
        }
        return http.Response('not found', 404);
      }),
    );
    addTearDown(client.close);

    expect(await client.mintWebSocketTicket(), 'ONE_TIME');
  });
}
