import 'package:shared_preferences/shared_preferences.dart';

/// Per-device, per-connection plugin switches. Never sent to the server; the
/// server-side `plugins.enabled` remains the source of truth for whether the
/// plugin exists at all.
abstract final class PluginPreferences {
  static const _prefix = 'hermes_plugin';

  static String keyFor(String connectionId, String pluginId) =>
      '$_prefix.$pluginId.enabled.$connectionId';

  static Future<bool> isEnabled(String connectionId, String pluginId) async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(keyFor(connectionId, pluginId)) ?? false;
  }

  static Future<void> setEnabled(
    String connectionId,
    String pluginId,
    bool enabled,
  ) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(keyFor(connectionId, pluginId), enabled);
  }
}
