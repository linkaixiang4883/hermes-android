import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/utils/chat_history_paging.dart';

Map<String, dynamic> _row(
  int id,
  String role, {
  String content = 'text',
  String? kind,
}) => {'id': id, 'role': role, 'content': content, 'display_kind': ?kind};

Map<String, dynamic> _tool(int id) => _row(id, 'tool', content: '{"ok":true}');

void main() {
  test(
    'stops after the first page when it already has a user and prose',
    () async {
      final page = <Map<String, dynamic>>[
        _row(1, 'user', content: 'question'),
        for (var i = 2; i <= 8; i++) _row(i, 'assistant', content: 'answer $i'),
        for (var i = 9; i <= 100; i++) _tool(i),
      ];
      var calls = 0;

      final merged = await loadRecentChatHistory(
        loadPage: (offset) async {
          calls += 1;
          expect(offset, 0);
          return page;
        },
      );

      expect(calls, 1);
      expect(merged, hasLength(100));
      expect(merged.first['id'], 1);
    },
  );

  test('pages back while a tool-heavy tail has no user row', () async {
    final tail = <Map<String, dynamic>>[
      _row(599, 'assistant', content: 'done'),
      for (var i = 500; i <= 598; i++) _tool(i),
    ];
    final older = <Map<String, dynamic>>[
      _row(400, 'user', content: 'the prompt'),
      _row(401, 'assistant', content: 'the reply'),
      for (var i = 402; i <= 499; i++) _tool(i),
    ];
    final offsets = <int>[];

    final merged = await loadRecentChatHistory(
      loadPage: (offset) async {
        offsets.add(offset);
        return offset == 0 ? tail : older;
      },
    );

    expect(offsets, [0, 100]);
    expect(merged, hasLength(200));
    expect(
      merged.map((row) => row['id']).toList(),
      List<int>.generate(200, (index) => 400 + index),
    );
    expect(
      merged.any((row) => row['role'] == 'user' && row['id'] == 400),
      isTrue,
    );
  });

  test('pages past a full page whose visible rows are hidden', () async {
    final tail = <Map<String, dynamic>>[
      _row(100, 'assistant', content: 'tail'),
      for (var i = 1; i <= 99; i++)
        _row(i, 'system', content: 'scaffold', kind: 'hidden'),
    ];
    final older = <Map<String, dynamic>>[
      _row(200, 'user', content: 'older prompt'),
      _row(201, 'assistant', content: 'older answer'),
    ];
    final offsets = <int>[];

    final merged = await loadRecentChatHistory(
      loadPage: (offset) async {
        offsets.add(offset);
        return offset == 0 ? tail : older;
      },
    );

    expect(offsets, [0, 100]);
    expect(merged, hasLength(102));
  });

  test('stops at a short page even when prose is thin', () async {
    final page = [for (var i = 1; i <= 12; i++) _tool(i)];
    var calls = 0;

    final merged = await loadRecentChatHistory(
      loadPage: (offset) async {
        calls += 1;
        return page;
      },
    );

    expect(calls, 1);
    expect(merged, hasLength(12));
  });

  test('dedupes overlapping pages and keeps durable id order', () async {
    final tail = <Map<String, dynamic>>[
      _row(299, 'assistant', content: 'tail answer'),
      for (var i = 100; i <= 198; i++) _tool(i),
    ];
    final older = <Map<String, dynamic>>[
      _row(50, 'user', content: 'older prompt'),
      _row(51, 'assistant', content: 'older answer'),
      for (var i = 52; i <= 149; i++) _tool(i),
    ];

    final merged = await loadRecentChatHistory(
      loadPage: (offset) async => offset == 0 ? tail : older,
    );

    final ids = merged.map((row) => row['id'] as int).toList();
    expect(ids, hasLength(150));
    expect(ids.first, 50);
    expect(ids.last, 299);
    expect(ids.toSet(), hasLength(ids.length));
  });

  test('does not let injected background rows satisfy the user-row gate', () async {
    final tail = <Map<String, dynamic>>[
      _row(
        100,
        'user',
        content:
            '[IMPORTANT: Background process proc_x completed normally '
            '(exit code 0).\nOutput:\ndone',
      ),
      for (var i = 1; i <= 99; i++) _tool(i),
    ];
    final older = <Map<String, dynamic>>[
      _row(200, 'user', content: 'human prompt'),
      _row(201, 'assistant', content: 'answer'),
    ];
    final offsets = <int>[];

    final merged = await loadRecentChatHistory(
      loadPage: (offset) async {
        offsets.add(offset);
        return offset == 0 ? tail : older;
      },
    );

    expect(offsets, [0, 100]);
    expect(merged.any((row) => row['content'] == 'human prompt'), isTrue);
  });

  test('merges an older page with current rows using one contract', () {
    final older = <Map<String, dynamic>>[
      _row(10, 'user', content: 'old'),
      _row(11, 'assistant', content: 'old reply'),
      {'role': 'user', 'content': 'no-id older'},
    ];
    final current = <Map<String, dynamic>>[
      _row(11, 'assistant', content: 'newer reply'),
      _row(12, 'user', content: 'tail'),
      {'role': 'assistant', 'content': 'no-id current'},
    ];

    final merged = mergeChatHistoryRows(older, current);

    expect(
      merged.where((row) => row['id'] == 11).single['content'],
      'newer reply',
    );
    expect(merged.map((row) => row['id']).whereType<int>().toList(), [
      10,
      11,
      12,
    ]);
    expect(
      merged.where((row) => row['id'] == null).map((row) => row['content']),
      ['no-id older', 'no-id current'],
    );
  });

  test('caps the number of pages fetched', () async {
    var calls = 0;
    final merged = await loadRecentChatHistory(
      loadPage: (offset) async {
        calls += 1;
        return [
          for (var i = 0; i < chatHistoryPageSize; i++)
            _tool(offset * 1000 + i + 1),
        ];
      },
    );

    expect(calls, chatHistoryMaxPages);
    expect(merged, hasLength(chatHistoryMaxPages * chatHistoryPageSize));
  });
}
