/// A `/skill` invocation expands into a model-facing message that embeds the
/// whole skill body. That payload is for the agent — the UI shows the
/// invocation the user typed and nothing else.
///
/// This mirrors the gateway projection (`_skill_scaffold_projection`) and the
/// desktop client's `skillInvocationText` parser so stored history rows that
/// still carry the raw scaffold render as the invocation, not the body.
library;

const _invocationPrefix = '[IMPORTANT: The user has invoked the "';
const _singleMarker = 'The full skill content is loaded below.]';
const _singleInstruction =
    'The user has provided the following instruction alongside the skill invocation: ';
const _runtimeNote = '\n\n[Runtime note:';
const _bundleMarker = ' skill bundle,';
const _bundleInstruction = '\nUser instruction: ';
const _bundleSkillBlock = '\n\n[Loaded as part of the ';

final _namePattern = RegExp(r'^\[IMPORTANT: The user has invoked the "([^"]*)"');

String _between(String text, String marker, String end, {bool fromEnd = false}) {
  final index = fromEnd ? text.lastIndexOf(marker) : text.indexOf(marker);
  if (index < 0) return '';
  final tail = text.substring(index + marker.length);
  final stop = tail.indexOf(end);
  return (stop >= 0 ? tail.substring(0, stop) : tail).trim();
}

/// The invocation a scaffolded turn came from (`/work fix the leak`), or null
/// when [text] is ordinary user prose that should render as written.
String? skillInvocationText(String text) {
  if (!text.startsWith(_invocationPrefix)) return null;

  final name = (_namePattern.firstMatch(text)?.group(1) ?? '').trim();
  if (name.isEmpty) return null;

  // Bundle headers carry a bare bundle name (`docs-workflow`) or typed keys
  // (`/clean /work`); a single skill is a bare name.
  final label = name.startsWith('/') ? name : '/$name';

  final instruction = text.contains(_bundleMarker)
      ? _between(text, _bundleInstruction, _bundleSkillBlock)
      : text.contains(_singleMarker)
      ? _between(text, _singleInstruction, _runtimeNote, fromEnd: true)
      : '';

  if (instruction.isEmpty) return label;
  return '$label ${instruction.replaceAll(RegExp(r'\s+'), ' ')}';
}
