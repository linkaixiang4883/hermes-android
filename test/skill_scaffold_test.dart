import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/utils/skill_scaffold.dart';

const _body = 'SPIN UP A WORKTREE. Never edit the primary checkout.';

String _singleSkill({String? instruction}) => [
  '[IMPORTANT: The user has invoked the "work" skill, indicating they want you to follow its instructions.',
  'The full skill content is loaded below.]',
  '',
  _body,
  '',
  '[Skill directory: /Users/x/skills/work]',
  if (instruction != null) ...[
    '',
    'The user has provided the following instruction alongside the skill invocation: $instruction',
  ],
].join('\n');

String _bundle({String? instruction}) => [
  '[IMPORTANT: The user has invoked the "docs-workflow" skill bundle, loading 2 skills together.]',
  '',
  'Bundle: docs-workflow',
  'Skills loaded: create-agentsmd, create-readme',
  if (instruction != null) ...['', 'User instruction: $instruction'],
  '',
  '[Loaded as part of the "docs-workflow" skill bundle.]',
  '',
  _body,
].join('\n');

void main() {
  test('renders a single-skill turn as the invocation, never the body', () {
    final projected = skillInvocationText(_singleSkill(instruction: 'fix the leak'));
    expect(projected, '/work fix the leak');
    expect(projected, isNot(contains('WORKTREE')));
  });

  test('renders a bare invocation as just the command', () {
    expect(skillInvocationText(_singleSkill()), '/work');
  });

  test('renders a bundle turn as the label plus the instruction', () {
    final projected = skillInvocationText(
      _bundle(instruction: '更新智能体文档和技能，然后走 git 流程发版。'),
    );
    expect(projected, '/docs-workflow 更新智能体文档和技能，然后走 git 流程发版。');
    expect(projected, isNot(contains('Skills loaded')));
    expect(projected, isNot(contains('WORKTREE')));
  });

  test('collapses newlines in a multi-line instruction', () {
    expect(
      skillInvocationText(_singleSkill(instruction: 'fix the leak\n\nthen ship')),
      '/work fix the leak then ship',
    );
  });

  test('leaves ordinary user prose alone', () {
    expect(skillInvocationText('just a normal message'), isNull);
    expect(skillInvocationText('[IMPORTANT: read the docs]'), isNull);
  });
}
