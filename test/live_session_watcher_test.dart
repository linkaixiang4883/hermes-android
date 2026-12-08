import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/services/live_session_watcher.dart';
import 'package:hermes_android/core/services/ws_client.dart';

List<Map<String, dynamic>> _rows(List<(String, String, String)> rows) => [
  for (final (id, title, status) in rows)
    {'id': id, 'title': title, 'status': status},
];

void main() {
  test('attaches only running sessions and never twice', () async {
    final activated = <String>[];
    var rows = _rows([
      ('s-idle', 'Idle chat', 'idle'),
      ('s-working', 'Working chat', 'working'),
      ('s-waiting', 'Waiting chat', 'waiting'),
    ]);
    final watcher = LiveSessionWatcher(
      activeSessionLoader: () async => rows,
      sessionActivator: (id) async => activated.add(id),
    );

    await watcher.tick();
    expect(activated, ['s-working', 's-waiting']);
    expect(watcher.titleFor('s-working'), 'Working chat');

    await watcher.tick();
    expect(activated, ['s-working', 's-waiting'], reason: 'no re-attach');

    // A session that went idle and runs again needs a fresh attach.
    rows = _rows([
      ('s-working', 'Working chat', 'idle'),
      ('s-waiting', 'Waiting chat', 'working'),
    ]);
    await watcher.tick();
    expect(activated, ['s-working', 's-waiting'], reason: 'idle detaches');
    rows = _rows([('s-working', 'Working chat', 'working')]);
    await watcher.tick();
    expect(activated, ['s-working', 's-waiting', 's-working']);
  });

  test(
    'resetAttachments makes the next tick re-attach a running session',
    () async {
      final activated = <String>[];
      final watcher = LiveSessionWatcher(
        activeSessionLoader: () async =>
            _rows([('s-working', 'Working chat', 'working')]),
        sessionActivator: (id) async => activated.add(id),
      );

      await watcher.tick();
      expect(activated, ['s-working']);

      // A new socket starts with no session attachments; the watcher must not
      // keep believing the old attach is still valid.
      watcher.resetAttachments();
      await watcher.tick();

      expect(activated, ['s-working', 's-working']);
    },
  );

  test('activates by the stored key, not the runtime id', () async {
    final activated = <String>[];
    final watcher = LiveSessionWatcher(
      activeSessionLoader: () async => [
        {
          'id': 'runtime-1',
          'session_key': '20260101_000000_abcdef',
          'title': 'Stored chat',
          'status': 'working',
        },
      ],
      sessionActivator: (id) async => activated.add(id),
    );

    await watcher.tick();

    // The watcher must hand the app's identity to activateSession: that is
    // what the registry stores, what a notification tap resolves, and what
    // Activity opens. The runtime id is only the server-side instance name.
    expect(activated, ['20260101_000000_abcdef']);
    expect(watcher.titleFor('20260101_000000_abcdef'), 'Stored chat');
    expect(watcher.titleFor('runtime-1'), 'Stored chat');
  });

  test('one refused attach does not stop the rest', () async {
    final activated = <String>[];
    final watcher = LiveSessionWatcher(
      activeSessionLoader: () async =>
          _rows([('bad', 'Finalized', 'working'), ('good', 'Live', 'working')]),
      sessionActivator: (id) async {
        if (id == 'bad') throw StateError('4007');
        activated.add(id);
      },
    );
    await watcher.tick();
    expect(activated, ['good']);
  });

  test('a row that disappears can be attached again when it returns', () async {
    final activated = <String>[];
    var rows = _rows([('s-working', 'Working chat', 'working')]);
    final watcher = LiveSessionWatcher(
      activeSessionLoader: () async => rows,
      sessionActivator: (id) async => activated.add(id),
    );

    await watcher.tick();
    expect(activated, ['s-working']);

    rows = _rows([('other', 'Other chat', 'idle')]);
    await watcher.tick();
    rows = _rows([('s-working', 'Working chat', 'working')]);
    await watcher.tick();

    expect(activated, ['s-working', 's-working']);
  });

  test(
    'a terminal attach refusal is retried after the row reappears',
    () async {
      var attempts = 0;
      var rows = _rows([('gone', 'Gone chat', 'working')]);
      final watcher = LiveSessionWatcher(
        activeSessionLoader: () async => rows,
        sessionActivator: (id) async {
          attempts++;
          throw JsonRpcError('session.activate', 'not_found', code: 4001);
        },
      );

      await watcher.tick();
      await watcher.tick();
      expect(
        attempts,
        1,
        reason: 'a terminal refusal is cached for this socket',
      );

      rows = _rows([('other', 'Other chat', 'idle')]);
      await watcher.tick();
      rows = _rows([('gone', 'Gone chat', 'working')]);
      await watcher.tick();
      expect(attempts, 2, reason: 'a row that disappeared must be retryable');
    },
  );

  test('a failed poll leaves state alone', () async {
    final watcher = LiveSessionWatcher(
      activeSessionLoader: () async => throw StateError('offline'),
      sessionActivator: (_) async {},
    );
    await watcher.tick(); // must not throw
    expect(watcher.attachedSessions, isEmpty);
  });
}
