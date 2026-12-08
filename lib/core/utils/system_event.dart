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
    String? displayKind,
    Map<String, dynamic>? displayMetadata,
    bool allowRawLegacy = true,
  }) {
    final text = content.trim();
    if (text.isEmpty) return null;

    final typed = _fromDisplayKind(
      content: text,
      identity: identity,
      displayKind: displayKind,
      displayMetadata: displayMetadata,
    );
    if (typed != null) return typed;
    if (!allowRawLegacy) return null;

    // Legacy gateways store the model-facing `[IMPORTANT: …]` text without a
    // display_kind. Match only process-related forms; skill-bundle notices and
    // ordinary user prose must stay user messages.
    final important = RegExp(
      r'^\[IMPORTANT:\s*([^\n\]]*(?:background process(?:es)?|background subagent delegations)[^\n\]]*)(?:\]|\n|$)',
      caseSensitive: false,
    ).firstMatch(text);
    if (important != null) {
      final status = _firstLine(important.group(1)!);
      final exit = RegExp(r'exit code\s+(-?\d+)').firstMatch(text);
      final exitCode = int.tryParse(exit?.group(1) ?? '');
      return SystemEvent(
        kind: SystemEventKind.background,
        identity: identity,
        summary: status.isEmpty ? text : status,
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
      final failed =
          status != null &&
          !const {
            'completed',
            'complete',
            'done',
            'success',
            'succeeded',
          }.contains(status);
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

  /// New gateways type automation cards instead of relying on the raw prefix.
  /// `process_complete` / `async_delegation_complete` rows carry a compact
  /// `display_metadata.display_text`; reuse it as the card headline.
  static SystemEvent? _fromDisplayKind({
    required String content,
    required String identity,
    required String? displayKind,
    required Map<String, dynamic>? displayMetadata,
  }) {
    final kind = displayKind?.trim();
    final isProcess = kind == 'process_complete';
    final isAsync = kind == 'async_delegation_complete';
    if (!isProcess && !isAsync) return null;

    final metadataText = displayMetadata?['display_text'];
    final summary = (metadataText is String && metadataText.trim().isNotEmpty)
        ? metadataText.trim()
        : _firstLine(_stripImportant(content));
    final fallback = isProcess
        ? 'Background process finished'
        : 'Async task finished';
    return SystemEvent(
      kind: isProcess ? SystemEventKind.background : SystemEventKind.async,
      identity: identity,
      summary: summary.isEmpty ? fallback : summary,
      details: content,
      failed: _looksFailed(summary),
    );
  }

  static String _stripImportant(String content) {
    var body = content.trim();
    if (body.startsWith('[IMPORTANT:')) {
      body = body.substring('[IMPORTANT:'.length).trim();
      if (body.endsWith(']')) {
        body = body.substring(0, body.length - 1).trim();
      }
    }
    return body;
  }

  static String _firstLine(String text) {
    final newline = text.indexOf('\n');
    return (newline == -1 ? text : text.substring(0, newline)).trim();
  }

  static bool _looksFailed(String summary) {
    final lower = summary.toLowerCase();
    return lower.contains('failed') ||
        lower.contains('with issues') ||
        lower.contains('terminated') ||
        lower.contains(' lost');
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
