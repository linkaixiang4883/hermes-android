import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/services/mobile_connector_client.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

DashboardClient _dashboard(MockClient mock) => DashboardClient(
  host: 'dashboard.test',
  port: 9119,
  proxied: true,
  httpClient: mock,
);

const _setupPath = '/api/plugins/hermes-mobile-app-connector/setup';
const _pairPath = '/api/plugins/hermes-mobile-app-connector/pair';

void main() {
  test('setup parses protocol version and profiles', () async {
    final dashboard = _dashboard(
      MockClient((request) async {
        expect(request.url.path, _setupPath);
        expect(request.url.queryParameters.containsKey('profile'), isFalse);
        return http.Response(
          jsonEncode({
            'protocol_version': 2,
            'plugin_version': '2.0.4',
            'state': 'ready',
            'profiles': ['default'],
          }),
          200,
        );
      }),
    );
    addTearDown(dashboard.close);

    final setup = await MobileConnectorClient(dashboard: dashboard).setup();

    expect(setup, isNotNull);
    expect(setup!.protocolVersion, 2);
    expect(setup.pluginVersion, '2.0.4');
    expect(setup.state, 'ready');
    expect(setup.profiles, ['default']);
  });

  test('a 404 from setup means the plugin is not installed', () async {
    final dashboard = _dashboard(
      MockClient((request) async {
        expect(request.method, 'GET');
        expect(request.url.path, _setupPath);
        return http.Response(jsonEncode({'detail': 'Not Found'}), 404);
      }),
    );
    addTearDown(dashboard.close);

    final setup = await MobileConnectorClient(dashboard: dashboard).setup();

    expect(setup, isNull);
  });

  test('a 500 from setup propagates', () async {
    final dashboard = _dashboard(
      MockClient((request) async {
        return http.Response(jsonEncode({'detail': 'boom'}), 500);
      }),
    );
    addTearDown(dashboard.close);

    await expectLater(
      MobileConnectorClient(dashboard: dashboard).setup(),
      throwsA(
        isA<DashboardHttpException>().having(
          (error) => error.statusCode,
          'statusCode',
          500,
        ),
      ),
    );
  });

  test('pair status parses unpaired and the profile query', () async {
    final dashboard = _dashboard(
      MockClient((request) async {
        expect(request.url.path, _pairPath);
        expect(request.url.queryParameters['profile'], 'peter');
        return http.Response(
          jsonEncode({
            'paired': false,
            'install_id': null,
            'relay_url': null,
            'source': null,
            'notifications_ready': false,
          }),
          200,
        );
      }),
    );
    addTearDown(dashboard.close);

    final status = await MobileConnectorClient(
      dashboard: dashboard,
      profile: ' peter ',
    ).pairStatus();

    expect(status, isNotNull);
    expect(status!.paired, isFalse);
    expect(status.installId, isNull);
    expect(status.relayUrl, isNull);
    expect(status.source, isNull);
    expect(status.notificationsReady, isFalse);
  });

  test('a 404 from pair status means the plugin is not installed', () async {
    final dashboard = _dashboard(
      MockClient((request) async {
        expect(request.method, 'GET');
        expect(request.url.path, _pairPath);
        return http.Response(jsonEncode({'detail': 'Not Found'}), 404);
      }),
    );
    addTearDown(dashboard.close);

    final status = await MobileConnectorClient(
      dashboard: dashboard,
    ).pairStatus();

    expect(status, isNull);
  });

  test('pair posts relay_url and install_key', () async {
    final key = List.filled(32, 'k').join();
    final dashboard = _dashboard(
      MockClient((request) async {
        expect(request.method, 'POST');
        expect(request.url.path, _pairPath);
        expect(request.url.queryParameters['profile'], 'peter');
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        expect(body['relay_url'], 'https://relay.example.test');
        expect(body['install_key'], key);
        return http.Response(
          jsonEncode({
            'install_key': key,
            'install_id': 'a' * 64,
            'preview_key': 'cHJldmlldw==',
            'relay_url': 'https://relay.example.test',
            'source': 'plugin',
            'notifications_ready': true,
          }),
          200,
        );
      }),
    );
    addTearDown(dashboard.close);

    final result = await MobileConnectorClient(
      dashboard: dashboard,
      profile: 'peter',
    ).pair(relayUrl: 'https://relay.example.test', installKey: key);

    expect(result.installKey, key);
    expect(result.installId, 'a' * 64);
    expect(result.previewKey, 'cHJldmlldw==');
    expect(result.relayUrl, 'https://relay.example.test');
    expect(result.source, 'plugin');
    expect(result.notificationsReady, isTrue);
  });

  test('unpair deletes then re-reads the status', () async {
    final calls = <String>[];
    final dashboard = _dashboard(
      MockClient((request) async {
        calls.add('${request.method} ${request.url.path}');
        expect(request.url.queryParameters['profile'], 'peter');
        if (request.method == 'DELETE') {
          return http.Response('{}', 200);
        }
        return http.Response(
          jsonEncode({
            'paired': false,
            'install_id': null,
            'relay_url': null,
            'source': null,
            'notifications_ready': false,
          }),
          200,
        );
      }),
    );
    addTearDown(dashboard.close);

    final status = await MobileConnectorClient(
      dashboard: dashboard,
      profile: 'peter',
    ).unpair();

    expect(calls, ['DELETE $_pairPath', 'GET $_pairPath']);
    expect(status, isNotNull);
    expect(status!.paired, isFalse);
  });

  test('unpair stops when the delete fails', () async {
    var requests = 0;
    final dashboard = _dashboard(
      MockClient((request) async {
        requests += 1;
        return http.Response(jsonEncode({'detail': 'busy'}), 503);
      }),
    );
    addTearDown(dashboard.close);

    await expectLater(
      MobileConnectorClient(dashboard: dashboard).unpair(),
      throwsA(
        isA<DashboardHttpException>().having(
          (error) => error.statusCode,
          'statusCode',
          503,
        ),
      ),
    );
    expect(requests, 1);
  });

  test('setup sends no profile query even when a profile is set', () async {
    final dashboard = _dashboard(
      MockClient((request) async {
        expect(request.url.path, _setupPath);
        expect(request.url.queryParameters, isEmpty);
        return http.Response(
          jsonEncode({
            'protocol_version': 2,
            'plugin_version': '2.0.4',
            'state': 'ready',
            'profiles': ['default'],
          }),
          200,
        );
      }),
    );
    addTearDown(dashboard.close);

    final setup = await MobileConnectorClient(
      dashboard: dashboard,
      profile: 'peter',
    ).setup();

    expect(setup, isNotNull);
  });

  test('a blank profile sends no profile query', () async {
    final dashboard = _dashboard(
      MockClient((request) async {
        expect(request.url.queryParameters.containsKey('profile'), isFalse);
        return http.Response(
          jsonEncode({
            'paired': false,
            'install_id': null,
            'relay_url': null,
            'source': null,
            'notifications_ready': false,
          }),
          200,
        );
      }),
    );
    addTearDown(dashboard.close);

    await MobileConnectorClient(
      dashboard: dashboard,
      profile: '   ',
    ).pairStatus();
  });

  test('a 404 for an unknown profile is not a missing plugin', () async {
    final dashboard = _dashboard(
      MockClient((request) async {
        return http.Response(
          jsonEncode({'detail': "Profile 'peter' does not exist."}),
          404,
        );
      }),
    );
    addTearDown(dashboard.close);

    await expectLater(
      MobileConnectorClient(
        dashboard: dashboard,
        profile: 'peter',
      ).pairStatus(),
      throwsA(
        isA<DashboardHttpException>().having(
          (error) => error.statusCode,
          'statusCode',
          404,
        ),
      ),
    );
  });

  test('pair omits install_key when it is not provided', () async {
    final key = List.filled(32, 'k').join();
    final dashboard = _dashboard(
      MockClient((request) async {
        final contentType = request.headers['content-type'] ?? '';
        expect(contentType, startsWith('application/json'));
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        expect(body.containsKey('install_key'), isFalse);
        return http.Response(
          jsonEncode({
            'install_key': key,
            'install_id': 'a' * 64,
            'preview_key': 'cHJldmlldw==',
            'relay_url': 'https://relay.example.test',
            'source': 'plugin',
            'notifications_ready': true,
          }),
          200,
        );
      }),
    );
    addTearDown(dashboard.close);

    final result = await MobileConnectorClient(
      dashboard: dashboard,
    ).pair(relayUrl: 'https://relay.example.test');

    expect(result.installKey, key);
  });

  test('a 500 from pair status propagates', () async {
    final dashboard = _dashboard(
      MockClient((request) async {
        return http.Response(jsonEncode({'detail': 'boom'}), 500);
      }),
    );
    addTearDown(dashboard.close);

    await expectLater(
      MobileConnectorClient(dashboard: dashboard).pairStatus(),
      throwsA(
        isA<DashboardHttpException>().having(
          (error) => error.statusCode,
          'statusCode',
          500,
        ),
      ),
    );
  });

  test('a pair result without its secrets is rejected', () async {
    final dashboard = _dashboard(
      MockClient((request) async {
        return http.Response(
          jsonEncode({
            'install_key': List.filled(32, 'k').join(),
            'install_id': 'a' * 64,
            'relay_url': 'https://relay.example.test',
            'source': 'plugin',
            'notifications_ready': true,
          }),
          200,
        );
      }),
    );
    addTearDown(dashboard.close);

    await expectLater(
      MobileConnectorClient(
        dashboard: dashboard,
      ).pair(relayUrl: 'https://relay.example.test'),
      throwsA(isA<FormatException>()),
    );
  });
}
