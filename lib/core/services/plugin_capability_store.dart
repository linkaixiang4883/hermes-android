import 'package:flutter/foundation.dart';

import '../models/plugin_capability.dart';
import 'connection_manager.dart';

typedef PluginListLoader = Future<List<dynamic>> Function();
typedef PluginEnabledLoader = Future<bool> Function();
typedef PluginClock = DateTime Function();

/// One-shot, cached capability probe for a dashboard plugin.
///
/// It never polls. A stale [PluginCapabilitySnapshot] is useful only for the
/// `available` / `unavailable` states that have a stable answer; transient
/// failures leave [PluginCapabilitySnapshot.fetchedAt] null so the next
/// explicit refresh can try again.
class PluginCapabilityStore extends ChangeNotifier {
  PluginCapabilityStore({
    required this.pluginId,
    required this.loadPlugins,
    required this.loadEnabled,
    this.cacheTtl = const Duration(minutes: 5),
    PluginClock? clock,
  }) : _clock = clock ?? DateTime.now;

  final String pluginId;
  final PluginListLoader loadPlugins;
  final PluginEnabledLoader loadEnabled;
  final Duration cacheTtl;
  final PluginClock _clock;

  PluginCapabilitySnapshot _snapshot = const PluginCapabilitySnapshot.idle();
  Future<void>? _inFlight;
  bool _inFlightForce = false;
  bool _disposed = false;

  PluginCapabilitySnapshot get snapshot => _snapshot;

  Future<void> refresh({bool force = false}) {
    final existing = _inFlight;
    if (existing != null) {
      if (force && !_inFlightForce) {
        return existing.then((_) => refresh(force: true));
      }
      return existing;
    }
    _inFlightForce = force;
    final future = _refresh(force);
    _inFlight = future;
    return future.whenComplete(() {
      if (identical(_inFlight, future)) {
        _inFlight = null;
        _inFlightForce = false;
      }
    });
  }

  Future<void> _refresh(bool force) async {
    bool enabled;
    try {
      enabled = await loadEnabled();
    } catch (_) {
      _set(
        const PluginCapabilitySnapshot(
          status: PluginCapabilityStatus.unavailable,
          reason: PluginCapabilityReason.probeFailed,
        ),
      );
      return;
    }
    if (_disposed) return;
    if (!enabled) {
      _set(
        const PluginCapabilitySnapshot(status: PluginCapabilityStatus.disabled),
      );
      return;
    }

    final current = _snapshot;
    final fetchedAt = current.fetchedAt;
    if (!force &&
        fetchedAt != null &&
        _clock().difference(fetchedAt) < cacheTtl &&
        (current.status == PluginCapabilityStatus.available ||
            current.status == PluginCapabilityStatus.unavailable)) {
      return;
    }

    _set(
      const PluginCapabilitySnapshot(status: PluginCapabilityStatus.loading),
    );
    try {
      final rows = await loadPlugins();
      if (_disposed) return;
      Map<String, dynamic>? match;
      for (final row in rows) {
        if (row is! Map) continue;
        final entry = Map<String, dynamic>.from(row);
        if (entry['name'] == pluginId) {
          match = entry;
          break;
        }
      }
      final now = _clock();
      if (match == null || match['has_api'] != true) {
        _set(
          PluginCapabilitySnapshot(
            status: PluginCapabilityStatus.unavailable,
            reason: PluginCapabilityReason.notEnabled,
            fetchedAt: now,
          ),
        );
        return;
      }
      _set(
        PluginCapabilitySnapshot(
          status: PluginCapabilityStatus.available,
          version: match['version']?.toString(),
          fetchedAt: now,
        ),
      );
    } on DashboardHttpException catch (error) {
      if (error.statusCode == 401 || error.statusCode == 403) {
        _set(
          const PluginCapabilitySnapshot(
            status: PluginCapabilityStatus.unavailable,
            reason: PluginCapabilityReason.authRequired,
          ),
        );
      } else {
        _set(
          const PluginCapabilitySnapshot(
            status: PluginCapabilityStatus.unavailable,
            reason: PluginCapabilityReason.probeFailed,
          ),
        );
      }
    } catch (_) {
      _set(
        const PluginCapabilitySnapshot(
          status: PluginCapabilityStatus.unavailable,
          reason: PluginCapabilityReason.probeFailed,
        ),
      );
    }
  }

  void _set(PluginCapabilitySnapshot snapshot) {
    if (_disposed) return;
    _snapshot = snapshot;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
