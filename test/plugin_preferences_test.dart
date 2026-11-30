import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/services/plugin_preferences.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('defaults to disabled and persists per connection/plugin', () async {
    expect(await PluginPreferences.isEnabled('c1', 'user-todo'), isFalse);

    await PluginPreferences.setEnabled('c1', 'user-todo', true);
    expect(await PluginPreferences.isEnabled('c1', 'user-todo'), isTrue);
    expect(await PluginPreferences.isEnabled('c2', 'user-todo'), isFalse);
    expect(await PluginPreferences.isEnabled('c1', 'other'), isFalse);
  });

  test('can be turned off again', () async {
    await PluginPreferences.setEnabled('c1', 'user-todo', true);
    await PluginPreferences.setEnabled('c1', 'user-todo', false);
    expect(await PluginPreferences.isEnabled('c1', 'user-todo'), isFalse);
  });
}
