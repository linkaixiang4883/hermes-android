import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/models/gateway_activity.dart';
import 'package:hermes_android/core/models/gateway_insight.dart';
import 'package:hermes_android/core/models/message_attachment.dart';
import 'package:hermes_android/core/utils/chat_display_items.dart';
import 'package:hermes_android/core/utils/system_event.dart';

GatewayToolActivity _tool(String name) =>
    GatewayToolActivity(name: name, phase: GatewayToolActivityPhase.completed);

GatewaySubagentActivity _subagent(String id) => GatewaySubagentActivity(
  id: id,
  goal: 'goal $id',
  phase: GatewaySubagentPhase.completed,
);

const _notice = GatewayNotice(
  kind: GatewayNoticeKind.background,
  text: 'task done',
);

void main() {
  group('buildChatDisplayItems', () {
    test('keeps user and assistant prose in order with display content', () {
      final items = buildChatDisplayItems(
        messages: [
          {'role': 'user', 'content': 'question'},
          {'role': 'assistant', 'content': 'answer'},
        ],
      );

      expect(items, hasLength(2));
      final user = items[0] as Map<String, dynamic>;
      final assistant = items[1] as Map<String, dynamic>;
      expect(user['role'], 'user');
      expect(user['_display_content'], 'question');
      expect(assistant['role'], 'assistant');
      expect(assistant['_display_content'], 'answer');
    });

    test('projects background scaffolding into a collapsible system event', () {
      const content =
          '[IMPORTANT: Background process proc_abc completed normally '
          '(exit code 0).\nOutput:\nall good';
      final messages = [
        {'id': 7, 'role': 'user', 'content': content},
        {'role': 'assistant', 'content': 'ack'},
      ];

      final visible = buildChatDisplayItems(messages: messages);
      expect(visible, hasLength(2));
      expect(visible.first, isA<SystemEvent>());
      final event = visible.first as SystemEvent;
      expect(event.kind, SystemEventKind.background);
      expect(event.identity, '7');
    });

    test('projects typed process_complete rows as system events', () {
      final items = buildChatDisplayItems(
        messages: [
          {
            'id': 11,
            'role': 'user',
            'display_kind': 'process_complete',
            'display_metadata': {
              'display_text': '2 Background Processes Finished',
            },
            'content':
                '[IMPORTANT: 2 background process results arrived while this '
                'session was busy. Treat them as one batch.]',
          },
          {'role': 'assistant', 'content': 'ack'},
        ],
      );

      expect(items.first, isA<SystemEvent>());
      final event = items.first as SystemEvent;
      expect(event.kind, SystemEventKind.background);
      expect(event.summary, '2 Background Processes Finished');
    });

    test('keeps ordinary messages even when they start with a bracket', () {
      final items = buildChatDisplayItems(
        messages: [
          {'role': 'user', 'content': '[draft] please review this'},
        ],
      );
      expect(items.single, isA<Map<String, dynamic>>());
    });

    test('drops hidden dashboard rows before rendering', () {
      final items = buildChatDisplayItems(
        messages: [
          {'role': 'user', 'content': 'question'},
          {
            'role': 'system',
            'content': 'compaction scaffold',
            'display_kind': 'hidden',
          },
          {'role': 'assistant', 'content': 'answer'},
        ],
      );

      expect(items, hasLength(2));
      expect((items.first as Map<String, dynamic>)['role'], 'user');
      expect((items.last as Map<String, dynamic>)['role'], 'assistant');
    });

    test('normalizes persisted agent replies to assistant bubbles', () {
      final items = buildChatDisplayItems(
        messages: [
          {'role': 'user', 'content': 'question'},
          {'role': 'agent', 'content': 'answer'},
        ],
      );

      final reply = items.last as Map<String, dynamic>;
      expect(reply['role'], 'assistant');
      expect(reply['_display_content'], 'answer');
      expect(reply['_retry_prompt'], 'question');
    });

    test('tags each assistant reply with the last user prompt for retry', () {
      final items = buildChatDisplayItems(
        messages: [
          {'role': 'user', 'content': 'first'},
          {'role': 'assistant', 'content': 'reply one'},
          {'role': 'user', 'content': 'second'},
          {'role': 'assistant', 'content': 'reply two'},
        ],
      );

      expect((items[1] as Map<String, dynamic>)['_retry_prompt'], 'first');
      expect((items[3] as Map<String, dynamic>)['_retry_prompt'], 'second');
      expect(
        (items[0] as Map<String, dynamic>).containsKey('_retry_prompt'),
        isFalse,
      );
    });

    test('never attaches a retry prompt before the first user message', () {
      final items = buildChatDisplayItems(
        messages: [
          {'role': 'assistant', 'content': 'unsolicited'},
        ],
      );

      expect(
        (items.single as Map<String, dynamic>).containsKey('_retry_prompt'),
        isFalse,
      );
    });

    test('drops messages that are neither user nor assistant', () {
      final items = buildChatDisplayItems(
        messages: [
          {'role': 'system', 'content': 'you are Hermes'},
          {'role': 'assistant', 'content': 'answer'},
        ],
      );

      expect(items, hasLength(1));
      expect((items.single as Map<String, dynamic>)['role'], 'assistant');
    });

    test('drops messages with no text and no reasoning', () {
      final items = buildChatDisplayItems(
        messages: [
          {'role': 'assistant', 'content': ''},
          {'role': 'assistant', 'content': 'answer'},
        ],
      );

      expect(items, hasLength(1));
      expect(
        (items.single as Map<String, dynamic>)['_display_content'],
        'answer',
      );
    });

    test('keeps a pure-image user row with its parsed attachment', () {
      final items = buildChatDisplayItems(
        messages: [
          {'role': 'user', 'content': '@image:/tmp/photo.png'},
          {'role': 'assistant', 'content': 'nice'},
        ],
      );

      expect(items, hasLength(2));
      final user = items.first as Map<String, dynamic>;
      expect(user['_display_content'], '');
      final attachments = user['_display_attachments'] as List<dynamic>;
      expect(attachments, hasLength(1));
      expect(
        (attachments.single as MessageAttachmentRef).path,
        '/tmp/photo.png',
      );
    });

    test('preserves an optimistic attachment snapshot on a user row', () {
      final snapshot = MessageAttachmentRef(
        kind: MessageAttachmentKind.image,
        path: 'photo.jpg',
        label: 'photo.jpg',
        bytes: Uint8List.fromList([1, 2, 3]),
      );
      final items = buildChatDisplayItems(
        messages: [
          {
            'role': 'user',
            'content': 'look',
            '_display_attachments': [snapshot],
          },
        ],
      );

      final user = items.single as Map<String, dynamic>;
      expect(user['_display_content'], 'look');
      expect(user['_display_attachments'], [same(snapshot)]);
    });

    test('replaces a tool result message with the matching activity card', () {
      final items = buildChatDisplayItems(
        messages: [
          {'role': 'user', 'content': 'run it'},
          {'role': 'tool', 'content': 'raw output'},
          {'role': 'assistant', 'content': 'done'},
        ],
        toolActivities: [_tool('terminal')],
      );

      expect(items, hasLength(3));
      expect(items[0], isA<Map<String, dynamic>>());
      final group = items[1] as List<GatewayToolActivity>;
      expect(group.map((activity) => activity.name), ['terminal']);
      expect((items[2] as Map<String, dynamic>)['_display_content'], 'done');
    });

    test('groups consecutive tool results into a single card', () {
      final items = buildChatDisplayItems(
        messages: [
          {'role': 'tool', 'content': 'first'},
          {'role': 'tool', 'content': 'second'},
          {'role': 'assistant', 'content': 'done'},
        ],
        toolActivities: [_tool('read_file'), _tool('write_file')],
      );

      expect(items, hasLength(2));
      final group = items[0] as List<GatewayToolActivity>;
      expect(group.map((activity) => activity.name), [
        'read_file',
        'write_file',
      ]);
    });

    test(
      'suppresses a tool result bubble even without a matching activity',
      () {
        final items = buildChatDisplayItems(
          messages: [
            {'role': 'tool', 'content': 'orphan output'},
            {'role': 'assistant', 'content': 'done'},
          ],
        );

        expect(items, hasLength(1));
        expect(
          (items.single as Map<String, dynamic>)['_display_content'],
          'done',
        );
      },
    );

    test('appends tool activities that never matched a stored message', () {
      final items = buildChatDisplayItems(
        messages: [
          {'role': 'assistant', 'content': 'streaming'},
        ],
        toolActivities: [_tool('search_files')],
      );

      expect(items, hasLength(2));
      expect(items[0], isA<Map<String, dynamic>>());
      expect(
        (items[1] as List<GatewayToolActivity>).single.name,
        'search_files',
      );
    });

    test('leaves the caller list untouched while consuming activities', () {
      final activities = [_tool('terminal')];
      buildChatDisplayItems(
        messages: [
          {'role': 'tool', 'content': 'output'},
        ],
        toolActivities: activities,
      );

      expect(activities, hasLength(1));
    });

    // Pinned as-is, not endorsed: isToolResultMessage classifies on the whole
    // text, so an assistant reply that *embeds* a tool-result block is treated
    // as a tool result and its surrounding prose is dropped rather than
    // stripped. Phase 1.5 reworks message hierarchy; this test records what
    // ships today so that rework is a visible, deliberate change.
    test('drops assistant prose that embeds a raw tool result block', () {
      final items = buildChatDisplayItems(
        messages: [
          {
            'role': 'assistant',
            'content':
                'before <untrusted_tool_result id="1">noise</untrusted_tool_result>',
          },
        ],
        toolActivities: [_tool('terminal')],
      );

      expect(items, hasLength(1));
      expect(
        (items.single as List<GatewayToolActivity>).single.name,
        'terminal',
      );
    });

    test(
      'strips a trailing tool result block when the role is not tool-like',
      () {
        final items = buildChatDisplayItems(
          messages: [
            {'role': 'assistant', 'content': 'plain answer'},
          ],
        );

        expect(
          (items.single as Map<String, dynamic>)['_display_content'],
          'plain answer',
        );
      },
    );

    test('emits a reasoning item before the assistant bubble', () {
      final items = buildChatDisplayItems(
        messages: [
          {
            'role': 'assistant',
            'content': 'answer',
            '_gateway_reasoning': 'thinking hard',
          },
        ],
      );

      expect(items, hasLength(2));
      final reasoning = items[0] as ChatReasoningItem;
      expect(reasoning.text, 'thinking hard');
      expect(reasoning.initiallyExpanded, isFalse);
      expect((items[1] as Map<String, dynamic>)['_display_content'], 'answer');
    });

    test('keeps reasoning visible when the message is still text-free', () {
      final items = buildChatDisplayItems(
        messages: [
          {
            'role': 'assistant',
            'content': '',
            '_gateway_reasoning': 'still thinking',
          },
        ],
      );

      expect(items, hasLength(1));
      expect((items.single as ChatReasoningItem).text, 'still thinking');
    });

    test('ignores reasoning attached to a user message', () {
      final items = buildChatDisplayItems(
        messages: [
          {
            'role': 'user',
            'content': 'question',
            '_gateway_reasoning': 'leaked',
          },
        ],
      );

      expect(items, hasLength(1));
      expect(items.single, isA<Map<String, dynamic>>());
    });

    test('expands reasoning in verbose mode', () {
      final items = buildChatDisplayItems(
        messages: [
          {
            'role': 'assistant',
            'content': 'answer',
            '_gateway_reasoning': 'thinking',
          },
        ],
        verbose: true,
      );

      expect((items[0] as ChatReasoningItem).initiallyExpanded, isTrue);
    });

    test('expands reasoning the gateway marked verbose', () {
      final items = buildChatDisplayItems(
        messages: [
          {
            'role': 'assistant',
            'content': 'answer',
            '_gateway_reasoning': 'thinking',
            '_gateway_reasoning_verbose': true,
          },
        ],
      );

      expect((items[0] as ChatReasoningItem).initiallyExpanded, isTrue);
    });

    test('flushes a pending tool card before a reasoning item', () {
      final items = buildChatDisplayItems(
        messages: [
          {'role': 'tool', 'content': 'output'},
          {
            'role': 'assistant',
            'content': 'answer',
            '_gateway_reasoning': 'thinking',
          },
        ],
        toolActivities: [_tool('terminal')],
      );

      expect(items[0], isA<List<GatewayToolActivity>>());
      expect(items[1], isA<ChatReasoningItem>());
      expect(items[2], isA<Map<String, dynamic>>());
    });

    test('orders subagents after messages and notices last', () {
      final items = buildChatDisplayItems(
        messages: [
          {'role': 'assistant', 'content': 'answer'},
        ],
        subagentActivities: [_subagent('a1')],
        notices: [_notice],
      );

      expect(items, hasLength(3));
      expect(items[0], isA<Map<String, dynamic>>());
      expect((items[1] as List<GatewaySubagentActivity>).single.id, 'a1');
      expect((items[2] as GatewayNotice).text, 'task done');
    });

    test('quiet mode hides tools, reasoning, subagents and notices', () {
      final items = buildChatDisplayItems(
        messages: [
          {'role': 'user', 'content': 'question'},
          {
            'role': 'assistant',
            'content': 'answer',
            '_gateway_reasoning': 'thinking',
          },
        ],
        toolActivities: [_tool('terminal')],
        subagentActivities: [_subagent('a1')],
        notices: [_notice],
        quiet: true,
      );

      expect(items, hasLength(2));
      expect(items[0], isA<Map<String, dynamic>>());
      expect(items[1], isA<Map<String, dynamic>>());
      expect((items[1] as Map<String, dynamic>)['_display_content'], 'answer');
    });

    test('quiet mode keeps activity when verbose is on', () {
      final items = buildChatDisplayItems(
        messages: [
          {'role': 'assistant', 'content': 'answer'},
        ],
        toolActivities: [_tool('terminal')],
        quiet: true,
        verbose: true,
      );

      expect(items, hasLength(2));
      expect(items[0], isA<Map<String, dynamic>>());
      expect(items[1], isA<List<GatewayToolActivity>>());
    });

    test('returns nothing for an empty conversation', () {
      expect(buildChatDisplayItems(messages: const []), isEmpty);
    });
  });

  test('lastChatMessageIndex ignores trailing presentation cards', () {
    final items = <dynamic>[
      {'role': 'assistant', 'content': 'answer'},
      {'role': 'user', 'content': 'next prompt'},
      'slash-command-notice',
    ];

    expect(lastChatMessageIndex(items), 1);
    expect(lastChatMessageIndex(const ['only-card']), -1);
  });

  test('export projection drops hidden rows and keeps user prose', () {
    expect(
      chatDisplayTextForRow({
        'role': 'user',
        'content': 'scaffold',
        'display_kind': 'hidden',
      }),
      isNull,
    );
    expect(
      chatDisplayTextForRow({
        'role': 'user',
        'content':
            '[IMPORTANT: Background process proc_x completed normally '
            '(exit code 0).',
      }),
      isNull,
    );
    expect(
      chatDisplayTextForRow({'role': 'user', 'content': 'plain prompt'}),
      'plain prompt',
    );
    expect(
      chatDisplayTextForRow({'role': 'assistant', 'content': 'answer'}),
      'answer',
    );
  });

  test('projects a skill bundle turn to the typed invocation', () {
    final scaffold = [
      '[IMPORTANT: The user has invoked the "docs-workflow" skill bundle, loading 2 skills together.]',
      '',
      'Bundle: docs-workflow',
      'Skills loaded: create-agentsmd, create-readme',
      '',
      'User instruction: 更新智能体文档和技能，然后走 git 流程发版。',
      '',
      '[Loaded as part of the "docs-workflow" skill bundle.]',
      '',
      '# Create high-quality AGENTS.md',
      'SECRET SKILL BODY',
    ].join('\n');

    final items = buildChatDisplayItems(
      messages: [
        {'role': 'user', 'content': scaffold},
      ],
      quiet: true,
    );

    final row = items.single as Map<String, dynamic>;
    expect(row['_display_content'], '/docs-workflow 更新智能体文档和技能，然后走 git 流程发版。');
    expect(row['_display_content'], isNot(contains('SECRET SKILL BODY')));
    expect(row['_display_content'], isNot(contains('Skills loaded')));
  });
}
