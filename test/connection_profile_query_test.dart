import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/models/connection.dart';

void main() {
  SavedConnection connection({String? profile}) => SavedConnection(
    id: 'c1',
    label: 'local',
    host: '127.0.0.1',
    port: 8642,
    apiKey: '',
    gatewayProfile: profile,
  );

  test('blank profile adds no query parameter', () {
    expect(connection().profileQuery, isEmpty);
    expect(connection(profile: '   ').profileQuery, isEmpty);
  });

  test('non-empty profile is trimmed and sent', () {
    expect(connection(profile: ' peter ').profileQuery, {'profile': 'peter'});
  });
}
