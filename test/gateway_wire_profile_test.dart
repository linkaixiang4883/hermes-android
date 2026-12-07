import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/services/gateway_wire_profile.dart';

void main() {
  test('classifies only an explicit authority greeting as authority', () {
    expect(
      wireProfileFromReady({
        'params': {
          'payload': {'session_authority': true},
        },
      }),
      GatewayWireProfile.authority,
    );
    expect(
      wireProfileFromReady({
        'params': {
          'payload': {'session_authority': false},
        },
      }),
      GatewayWireProfile.legacyDashboard,
    );
    expect(
      wireProfileFromReady({
        'params': {
          'payload': {'session_authority': 'true'},
        },
      }),
      GatewayWireProfile.legacyDashboard,
    );
  });
}
