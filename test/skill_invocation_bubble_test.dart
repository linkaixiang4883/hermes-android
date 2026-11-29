import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/screens/chat_screen.dart';

import 'support/l10n_test_utils.dart';

void main() {
  testWidgets('a skill invocation renders as a compact chip plus instruction', (
    tester,
  ) async {
    await tester.pumpWidget(
      testAppWithL10n(
        Scaffold(
          body: MessageBubble(
            content: '/docs-workflow 更新智能体文档和技能，然后走 git 流程发版。',
            isUser: true,
            metadata: const {'_skill_invocation': true},
          ),
        ),
      ),
    );

    expect(find.byIcon(Icons.bolt_rounded), findsOneWidget);
    expect(find.text('docs-workflow'), findsOneWidget);
    expect(find.text('更新智能体文档和技能，然后走 git 流程发版。'), findsOneWidget);
    expect(find.textContaining('Skills loaded'), findsNothing);
  });

  testWidgets('an ordinary user message keeps the markdown body', (
    tester,
  ) async {
    await tester.pumpWidget(
      testAppWithL10n(
        Scaffold(
          body: MessageBubble(
            content: '**hello** world',
            isUser: true,
            metadata: const {},
          ),
        ),
      ),
    );

    expect(find.byIcon(Icons.bolt_rounded), findsNothing);
  });
}
