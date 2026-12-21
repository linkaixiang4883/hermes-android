import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/services/mobile_connector_client.dart';
import 'package:hermes_android/core/widgets/mobile_connector_status_card.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'support/l10n_test_utils.dart';

DashboardClient _dashboard(MockClient mock) => DashboardClient(
  host: 'dashboard.test',
  port: 9119,
  proxied: true,
  httpClient: mock,
);

String _setupBody() => jsonEncode({
  'protocol_version': 2,
  'plugin_version': '2.0.4',
  'state': 'ready',
  'profiles': ['default'],
});

String _pairBody({required bool paired, String? source}) => jsonEncode({
  'paired': paired,
  'install_id': paired ? 'install-abc-123' : null,
  'relay_url': paired ? 'https://relay.example.test' : null,
  'source': source,
  'notifications_ready': false,
});

Widget _harness(DashboardClient dashboard, {String? profile}) =>
    testAppWithL10n(
      Scaffold(
        body: MobileConnectorStatusCard(
          client: MobileConnectorClient(dashboard: dashboard, profile: profile),
        ),
      ),
    );

void main() {
  testWidgets('shows the plugin version and not-paired state', (tester) async {
    final dashboard = _dashboard(
      MockClient((request) async {
        if (request.url.path.endsWith('/setup')) {
          return http.Response(_setupBody(), 200);
        }
        return http.Response(_pairBody(paired: false), 200);
      }),
    );
    addTearDown(dashboard.close);

    await tester.pumpWidget(_harness(dashboard));
    await tester.pumpAndSettle();

    expect(
      find.byKey(const Key('mobile-connector-status-card')),
      findsOneWidget,
    );
    expect(find.text('2.0.4 · protocol v2 · ready'), findsOneWidget);
    expect(find.text('Not paired · push not configured'), findsOneWidget);
  });

  testWidgets('shows paired state and the gateway-only wording', (
    tester,
  ) async {
    final dashboard = _dashboard(
      MockClient((request) async {
        if (request.url.path.endsWith('/setup')) {
          return http.Response(_setupBody(), 200);
        }
        return http.Response(_pairBody(paired: true, source: 'plugin'), 200);
      }),
    );
    addTearDown(dashboard.close);

    await tester.pumpWidget(_harness(dashboard));
    await tester.pumpAndSettle();

    expect(
      find.text('Gateway paired (plugin) · this app has no push yet'),
      findsOneWidget,
    );
    expect(find.textContaining('install-abc-123'), findsNothing);
  });

  testWidgets('a 404 setup shows the unavailable state', (tester) async {
    final dashboard = _dashboard(
      MockClient((request) async {
        return http.Response(jsonEncode({'detail': 'Not Found'}), 404);
      }),
    );
    addTearDown(dashboard.close);

    await tester.pumpWidget(_harness(dashboard));
    await tester.pumpAndSettle();

    expect(
      find.text('Hermes Mobile plugin not installed or not enabled'),
      findsOneWidget,
    );
  });

  testWidgets('an error shows a retry that re-requests', (tester) async {
    var setupAttempts = 0;
    final dashboard = _dashboard(
      MockClient((request) async {
        if (request.url.path.endsWith('/setup')) {
          setupAttempts += 1;
          if (setupAttempts == 1) {
            return http.Response(jsonEncode({'detail': 'boom'}), 500);
          }
          return http.Response(_setupBody(), 200);
        }
        return http.Response(_pairBody(paired: false), 200);
      }),
    );
    addTearDown(dashboard.close);

    await tester.pumpWidget(_harness(dashboard));
    await tester.pumpAndSettle();

    expect(find.text('Could not read connector status'), findsOneWidget);
    expect(find.byKey(const Key('mobile-connector-retry')), findsOneWidget);

    await tester.tap(find.byKey(const Key('mobile-connector-retry')));
    await tester.pumpAndSettle();

    expect(setupAttempts, 2);
    expect(find.text('2.0.4 · protocol v2 · ready'), findsOneWidget);
  });

  testWidgets('a missing pair status shows the not-paired line', (
    tester,
  ) async {
    final dashboard = _dashboard(
      MockClient((request) async {
        if (request.url.path.endsWith('/setup')) {
          return http.Response(_setupBody(), 200);
        }
        return http.Response(jsonEncode({'detail': 'Not Found'}), 404);
      }),
    );
    addTearDown(dashboard.close);

    await tester.pumpWidget(_harness(dashboard));
    await tester.pumpAndSettle();

    expect(find.text('2.0.4 · protocol v2 · ready'), findsOneWidget);
    expect(find.text('Not paired · push not configured'), findsOneWidget);
  });

  testWidgets('a failing pair status shows the error and retry', (
    tester,
  ) async {
    final dashboard = _dashboard(
      MockClient((request) async {
        if (request.url.path.endsWith('/setup')) {
          return http.Response(_setupBody(), 200);
        }
        return http.Response(jsonEncode({'detail': 'boom'}), 500);
      }),
    );
    addTearDown(dashboard.close);

    await tester.pumpWidget(_harness(dashboard));
    await tester.pumpAndSettle();

    expect(find.text('Could not read connector status'), findsOneWidget);
    expect(find.byKey(const Key('mobile-connector-retry')), findsOneWidget);
  });
}
