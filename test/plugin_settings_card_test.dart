import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/models/connection.dart';
import 'package:hermes_android/core/services/plugin_capability_store.dart';
import 'package:hermes_android/core/services/plugin_preferences.dart';
import 'package:hermes_android/core/widgets/plugin_settings_card.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/l10n_test_utils.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('toggles the local plugin preference', (tester) async {
    final connection = SavedConnection(
      id: 'conn-1',
      label: 'test',
      host: '127.0.0.1',
      port: 8642,
      apiKey: '',
    );
    final store = PluginCapabilityStore(
      pluginId: 'user-todo',
      loadEnabled: () async => true,
      loadPlugins: () async => [
        {'name': 'user-todo', 'version': '0.3.1', 'has_api': true},
      ],
    );
    addTearDown(store.dispose);

    await tester.pumpWidget(
      testAppWithL10n(
        Scaffold(
          body: PluginSettingsCard(
            connection: connection,
            userTodoCapability: store,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('plugin-settings-card')), findsOneWidget);
    expect(await PluginPreferences.isEnabled('conn-1', 'user-todo'), isFalse);
    expect(find.textContaining('Leave the profile blank'), findsOneWidget);

    await tester.tap(find.byKey(const Key('user-todo-enabled')));
    await tester.pumpAndSettle();

    expect(await PluginPreferences.isEnabled('conn-1', 'user-todo'), isTrue);
    expect(find.textContaining('Detected'), findsOneWidget);
  });

  testWidgets('does not render a dead recheck button without a store', (
    tester,
  ) async {
    final connection = SavedConnection(
      id: 'conn-2',
      label: 'test',
      host: '127.0.0.1',
      port: 8642,
      apiKey: '',
    );
    await tester.pumpWidget(
      testAppWithL10n(
        Scaffold(body: PluginSettingsCard(connection: connection)),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('plugin-settings-card')), findsOneWidget);
    expect(find.text('Check again'), findsNothing);
  });
}
