import 'dart:convert';

import 'connection_manager.dart';

int _asInt(Object? value) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  return int.tryParse('$value') ?? 0;
}

String _asString(Object? value) {
  if (value is String) return value;
  return value == null ? '' : '$value';
}

String? _asNullableString(Object? value) {
  if (value is String) return value;
  return null;
}

bool _asBool(Object? value) => value == true;

String _requireString(Map<String, dynamic> json, String key) {
  final value = json[key];
  if (value is String && value.isNotEmpty) return value;
  throw FormatException('Missing $key in the mobile connector response');
}

/// `/setup` payload of the `hermes-mobile-app-connector` dashboard plugin.
class MobileConnectorSetup {
  const MobileConnectorSetup({
    required this.protocolVersion,
    required this.pluginVersion,
    required this.state,
    required this.profiles,
  });

  factory MobileConnectorSetup.fromJson(Map<String, dynamic> json) {
    final profiles = json['profiles'];
    return MobileConnectorSetup(
      protocolVersion: _asInt(json['protocol_version']),
      pluginVersion: _asString(json['plugin_version']),
      state: _asString(json['state']),
      profiles: profiles is List
          ? profiles.map((value) => value.toString()).toList(growable: false)
          : const [],
    );
  }

  final int protocolVersion;
  final String pluginVersion;
  final String state;
  final List<String> profiles;
}

/// `GET /pair` status (never carries secrets).
class MobileConnectorPairStatus {
  const MobileConnectorPairStatus({
    required this.paired,
    required this.installId,
    required this.relayUrl,
    required this.source,
    required this.notificationsReady,
  });

  factory MobileConnectorPairStatus.fromJson(Map<String, dynamic> json) {
    return MobileConnectorPairStatus(
      paired: _asBool(json['paired']),
      installId: _asNullableString(json['install_id']),
      relayUrl: _asNullableString(json['relay_url']),
      source: _asNullableString(json['source']),
      notificationsReady: _asBool(json['notifications_ready']),
    );
  }

  final bool paired;
  final String? installId;
  final String? relayUrl;
  final String? source;
  final bool notificationsReady;
}

/// `POST /pair` result (contains secrets; never render in UI).
class MobileConnectorPairResult {
  const MobileConnectorPairResult({
    required this.installKey,
    required this.installId,
    required this.previewKey,
    required this.relayUrl,
    required this.source,
    required this.notificationsReady,
  });

  factory MobileConnectorPairResult.fromJson(Map<String, dynamic> json) {
    return MobileConnectorPairResult(
      installKey: _requireString(json, 'install_key'),
      installId: _requireString(json, 'install_id'),
      previewKey: _requireString(json, 'preview_key'),
      relayUrl: _requireString(json, 'relay_url'),
      source: _requireString(json, 'source'),
      notificationsReady: _asBool(json['notifications_ready']),
    );
  }

  final String installKey;
  final String installId;
  final String previewKey;
  final String relayUrl;
  final String source;
  final bool notificationsReady;
}

/// Thin REST adapter for the `hermes-mobile-app-connector` dashboard plugin.
///
/// Setup and pair status are read-only probes; [pair] and [unpair] exist for
/// the push phases but the Settings card does not expose them yet.
class MobileConnectorClient {
  MobileConnectorClient({required this.dashboard, this.profile});

  final DashboardClient dashboard;
  final String? profile;

  static const _prefix = 'plugins/hermes-mobile-app-connector';

  Map<String, String> get _scope {
    final value = profile?.trim();
    return value == null || value.isEmpty ? const {} : {'profile': value};
  }

  /// Returns null when the plugin routes are not mounted (not installed or
  /// enabled); other failures propagate.
  Future<MobileConnectorSetup?> setup() async {
    // `/setup` reports the plugin state for the whole gateway, so it takes no
    // `profile` query parameter.
    final json = await _getOrNull('$_prefix/setup', scoped: false);
    return json == null ? null : MobileConnectorSetup.fromJson(json);
  }

  /// Returns null when the plugin routes are not mounted; a 404 for an unknown
  /// profile surfaces as an error.
  Future<MobileConnectorPairStatus?> pairStatus() async {
    final json = await _getOrNull('$_prefix/pair');
    return json == null ? null : MobileConnectorPairStatus.fromJson(json);
  }

  /// The plugin rejects this unless `relay_url` is an https endpoint.
  Future<MobileConnectorPairResult> pair({
    required String relayUrl,
    String? installKey,
  }) async {
    final json = await dashboard.apiPost(
      '$_prefix/pair',
      queryParameters: _scope,
      body: {'relay_url': relayUrl, 'install_key': ?installKey},
    );
    return MobileConnectorPairResult.fromJson(json);
  }

  /// Deletes the pairing, then re-reads the authoritative status because
  /// [DashboardClient.apiDelete] discards the response body.
  Future<MobileConnectorPairStatus?> unpair() async {
    await dashboard.apiDelete('$_prefix/pair', queryParameters: _scope);
    return pairStatus();
  }

  Future<Map<String, dynamic>?> _getOrNull(
    String endpoint, {
    bool scoped = true,
  }) async {
    try {
      return await dashboard.apiGet(
        endpoint,
        queryParameters: scoped ? _scope : null,
      );
    } on DashboardHttpException catch (error) {
      if (error.statusCode == 404 && _isUnmountedRoute(error.body)) return null;
      rethrow;
    }
  }

  /// An unmounted plugin route answers with the framework's 404
  /// (`{"detail":"Not Found"}`); the plugin uses other 404 details for problems
  /// that must not read as "plugin not installed", such as an unknown profile.
  static bool _isUnmountedRoute(String? body) {
    final text = body?.trim() ?? '';
    if (text.isEmpty) return true;
    try {
      final decoded = jsonDecode(text);
      if (decoded is Map) {
        final detail = decoded['detail'];
        return detail == null || detail == 'Not Found';
      }
    } on FormatException {
      return true;
    }
    return true;
  }
}
