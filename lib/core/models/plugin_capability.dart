/// Capability state for one optional dashboard plugin.
enum PluginCapabilityStatus { idle, loading, available, unavailable, disabled }

enum PluginCapabilityReason { none, notEnabled, probeFailed, authRequired }

class PluginCapabilitySnapshot {
  const PluginCapabilitySnapshot({
    required this.status,
    this.version,
    this.reason = PluginCapabilityReason.none,
    this.fetchedAt,
  });

  const PluginCapabilitySnapshot.idle()
    : status = PluginCapabilityStatus.idle,
      version = null,
      reason = PluginCapabilityReason.none,
      fetchedAt = null;

  final PluginCapabilityStatus status;
  final String? version;
  final PluginCapabilityReason reason;
  final DateTime? fetchedAt;
}
