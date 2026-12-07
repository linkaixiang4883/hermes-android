/// Server-injected messages that are stored as ordinary `user` rows.
///
/// Hermes injects background-process completions and goal-loop notes into the
/// transcript as user messages so the model can see them. Rendering those rows
/// as the user's own bubbles makes a chat look like the user pasted a wall of
/// process output. This projection is deliberately allow-listed: anything that
/// is not one of the known scaffolding prefixes stays a normal message.
class SystemEvent {
  final SystemEventKind kind;
  final String identity;
  final String summary;
  final String details;
  final bool failed;

  const SystemEvent({
    required this.kind,
    required this.identity,
    required this.summary,
    required this.details,
    this.failed = false,
  });

  static SystemEvent? parse({
    required String content,
    required String identity,
  }) {
    final text = content.trim();
    if (text.isEmpty) return null;

    final background = RegExp(
      r'^\[IMPORTANT: Background process [^\s]+ ([^\n]+)',
    ).firstMatch(text);
    if (background != null) {
      final status = background.group(1)!.trim();
      final exit = RegExp(r'exit code\s+(-?\d+)').firstMatch(status);
      final exitCode = int.tryParse(exit?.group(1) ?? '');
      return SystemEvent(
        kind: SystemEventKind.background,
        identity: identity,
        summary: _withCommand(status, text),
        details: text,
        failed:
            status.toLowerCase().contains('failed') ||
            (exitCode != null && exitCode != 0),
      );
    }

    final heartbeat = RegExp(
      r'^\[Background process [^\s]+ heartbeat[^\n]*',
    ).firstMatch(text);
    if (heartbeat != null) {
      return SystemEvent(
        kind: SystemEventKind.background,
        identity: identity,
        summary: _withCommand(heartbeat.group(0)!, text),
        details: text,
      );
    }

    if (text.startsWith('[Goal set]')) {
      final summary = text.substring('[Goal set]'.length).trim();
      return SystemEvent(
        kind: SystemEventKind.goal,
        identity: identity,
        summary: summary.isEmpty ? text : summary,
        details: text,
      );
    }

    final async = RegExp(
      r'^\[ASYNC (?:DELEGATION )?(?:BATCH )?COMPLETE\b[^\n]*',
    ).firstMatch(text);
    if (async != null) {
      final status = RegExp(
        r'^Status:\s*(\S+)',
        multiLine: true,
        caseSensitive: false,
      ).firstMatch(text)?.group(1)?.toLowerCase();
      final failed = status != null &&
          !const {'completed', 'complete', 'done', 'success', 'succeeded'}
              .contains(status);
      return SystemEvent(
        kind: SystemEventKind.async,
        identity: identity,
        summary: async.group(0)!,
        details: text,
        failed: failed,
      );
    }

    return null;
  }

  static String _withCommand(String summary, String text) {
    final command = RegExp(
      r'^Command:\s*(.+)$',
      multiLine: true,
    ).firstMatch(text)?.group(1)?.trim();
    if (command == null || command.isEmpty) return summary;
    return '$summary · $command';
  }
}

enum SystemEventKind { background, async, goal }
