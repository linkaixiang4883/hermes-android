/// Which JSON-RPC wire profile a gateway socket is speaking.
///
/// The same `/api/ws` endpoint can be served either by the legacy standalone
/// `hermes dashboard` (legacy method set) or by the gateway's Webapp listener
/// (`session_authority` in `gateway.ready`). The two profiles accept different
/// parity-sensitive parameters, so the profile is fixed once per socket from
/// the ready frame and never inferred from a port, a method table, or a prior
/// connection.
enum GatewayWireProfile { legacyDashboard, authority }

/// Classifies a `gateway.ready` notification frame.
///
/// Only `params.payload.session_authority == true` means authority. A missing
/// field, a false value, or a malformed frame is legacy: that is the behavior
/// of every gateway that predates the authority listener.
GatewayWireProfile wireProfileFromReady(Map<String, dynamic> frame) {
  final params = frame['params'];
  final payload = params is Map ? params['payload'] : null;
  return payload is Map && payload['session_authority'] == true
      ? GatewayWireProfile.authority
      : GatewayWireProfile.legacyDashboard;
}
