import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/services/desktop_gateway_client.dart';

void main() {
  test('bridges lifecycle and change signals onto the async event stream', () {
    for (final type in const [
      'approval.cancelled',
      'session.reclaimed',
      'sessions.changed',
      'projects.changed',
      'groups.changed',
    ]) {
      expect(
        DesktopGatewayClient.shouldBridgeAsyncEvent(type),
        isTrue,
        reason: '$type must reach listeners instead of dying at the socket',
      );
    }
  });

  test('matches approval UUIDs, wire ids, and registry keys', () {
    const registryKey = 'dash.1:srq-aaaaaaaaaaaa';
    const wireId = 'srq-aaaaaaaaaaaa';
    const approvalId = '0123456789abcdef0123456789abcdef';

    expect(
      DesktopGatewayClient.promptMatchesRequestIds(
        registryKey: registryKey,
        wireId: wireId,
        approvalId: approvalId,
        wanted: {approvalId},
      ),
      isTrue,
      reason: 'approval.cancelled.request_ids carries the queue UUID',
    );
    expect(
      DesktopGatewayClient.promptMatchesRequestIds(
        registryKey: registryKey,
        wireId: wireId,
        approvalId: approvalId,
        wanted: {wireId},
      ),
      isTrue,
    );
    expect(
      DesktopGatewayClient.promptMatchesRequestIds(
        registryKey: registryKey,
        wireId: wireId,
        approvalId: approvalId,
        wanted: {registryKey},
      ),
      isTrue,
    );
    expect(
      DesktopGatewayClient.promptMatchesRequestIds(
        registryKey: registryKey,
        wireId: wireId,
        approvalId: approvalId,
        wanted: const {'unrelated'},
      ),
      isFalse,
    );
  });
}
