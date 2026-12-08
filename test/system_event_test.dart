import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/utils/system_event.dart';

void main() {
  test('parses a background-process completion and detects failure', () {
    final event = SystemEvent.parse(
      content:
          '[IMPORTANT: Background process proc_abc completed normally '
          '(exit code 0).\nOutput:\nall good',
      identity: '42',
    );

    expect(event, isNotNull);
    final parsed = event!;
    expect(parsed.kind, SystemEventKind.background);
    expect(parsed.identity, '42');
    expect(parsed.failed, isFalse);
    expect(parsed.summary, contains('exit code 0'));
    expect(parsed.details, contains('all good'));
  });

  test('parses a failed background-process completion', () {
    final event = SystemEvent.parse(
      content:
          '[IMPORTANT: Background process proc_x exited with an error '
          '(exit code 2).',
      identity: '43',
    );

    expect(event, isNotNull);
    expect(event!.failed, isTrue);
  });

  test('parses a heartbeat as a background system event', () {
    final event = SystemEvent.parse(
      content:
          '[Background process proc_h heartbeat #7 — still running after 2m]\n'
          'Command: tail -f log',
      identity: '46',
    );
    expect(event, isNotNull);
    expect(event!.kind, SystemEventKind.background);
    expect(event.summary, contains('heartbeat #7'));
    expect(event.failed, isFalse);
  });

  test('marks a failed asynchronous delegation', () {
    final event = SystemEvent.parse(
      content:
          '[ASYNC DELEGATION COMPLETE — child]\n'
          'Status: error\n'
          'Result: boom',
      identity: '47',
    );
    expect(event, isNotNull);
    expect(event!.kind, SystemEventKind.async);
    expect(event.failed, isTrue);
  });

  test('parses goal scaffolding without touching normal user text', () {
    final goal = SystemEvent.parse(
      content:
          '[Goal set] Continue with the goal you were just given; there is no '
          'need to re-read it.',
      identity: 'goal-1',
    );
    expect(goal, isNotNull);
    expect(goal!.kind, SystemEventKind.goal);

    expect(
      SystemEvent.parse(content: 'Please ship the feature', identity: '44'),
      isNull,
    );
  });

  test('uses the typed process_complete display headline', () {
    final event = SystemEvent.parse(
      content:
          '[IMPORTANT: 2 background process results arrived while this '
          'session was busy. Treat them as one batch.]',
      identity: '48',
      displayKind: 'process_complete',
      displayMetadata: {'display_text': '2 Background Processes Finished'},
    );

    expect(event, isNotNull);
    expect(event!.kind, SystemEventKind.background);
    expect(event.summary, '2 Background Processes Finished');
    expect(event.failed, isFalse);
  });

  test('recognizes the legacy batch background-process prefix', () {
    final event = SystemEvent.parse(
      content:
          '[IMPORTANT: 2 background process results arrived while this '
          'session was busy. Treat them as one batch.]',
      identity: '49',
    );

    expect(event, isNotNull);
    expect(event!.kind, SystemEventKind.background);
    expect(event.summary, contains('2 background process results'));
  });

  test('recognizes a legacy background-subagent batch', () {
    final event = SystemEvent.parse(
      content:
          '[IMPORTANT: 2 background subagent delegations completed for this '
          'session. Treat these results as one batch.]',
      identity: '51',
    );

    expect(event, isNotNull);
    expect(event!.kind, SystemEventKind.background);
    expect(event.summary, contains('background subagent delegations'));
  });

  test('does not hide skill-bundle notices as process events', () {
    expect(
      SystemEvent.parse(
        content:
            '[IMPORTANT: The user has invoked the "docs-workflow" skill '
            'bundle, loading 2 skills together.]',
        identity: '50',
      ),
      isNull,
    );
  });

  test('parses asynchronous completion prefixes', () {
    final event = SystemEvent.parse(
      content: '[ASYNC DELEGATION COMPLETE] child result',
      identity: '45',
    );
    expect(event, isNotNull);
    expect(event!.kind, SystemEventKind.async);
    expect(event.summary, startsWith('[ASYNC DELEGATION COMPLETE]'));
  });
}
