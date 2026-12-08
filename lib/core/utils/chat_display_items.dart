import 'dart:convert';

import '../models/gateway_activity.dart';
import '../models/gateway_insight.dart';
import '../models/message_attachment.dart';
import 'message_content.dart';
import 'skill_scaffold.dart';
import 'system_event.dart';

/// Assistant reasoning rendered as its own collapsible item in the chat list.
class ChatReasoningItem {
  final String text;
  final bool initiallyExpanded;

  /// Stable identity of the reasoning BLOCK (the message it belongs to).
  ///
  /// The reasoning card's expansion belongs to the block, not to its current
  /// text: keying the tile by content rebuilt it on every streamed token and
  /// collapsed it under the finger (the "thinking card cannot be opened"
  /// report).
  final String identity;

  const ChatReasoningItem(
    this.text,
    this.initiallyExpanded, {
    this.identity = '',
  });
}

/// Project a raw Hermes message list into the heterogeneous list the chat
/// screen renders.
///
/// The result mixes five item kinds, in the order the conversation produced
/// them:
///
/// - `Map<String, dynamic>` — a user or assistant bubble, carrying
///   `_display_content` (tool-result blocks stripped) and, for assistant
///   replies, `_retry_prompt` with the user prompt that caused it;
/// - `List<GatewayToolActivity>` — consecutive tool results collapsed into one
///   activity card;
/// - [ChatReasoningItem] — assistant reasoning, emitted before its bubble;
/// - [SystemEvent] — server-injected background/goal/async scaffolding;
/// - `GatewaySubagentActivity` list and [GatewayNotice] — appended last.
///
/// Tool results are matched positionally against [toolActivities]: stored tool
/// messages consume activities in order, and any activity left over (streamed
/// but not yet persisted by the server) is appended as a trailing card. The
/// caller's [toolActivities] list is never mutated.
List<dynamic> buildChatDisplayItems({
  required List<Map<String, dynamic>> messages,
  List<GatewayToolActivity> toolActivities = const [],
  List<GatewaySubagentActivity> subagentActivities = const [],
  List<GatewayNotice> notices = const [],
  bool verbose = false,

  /// V3-style quiet mode: hide tool/reasoning/subagent/notice cards from the
  /// transcript while keeping human and assistant prose plus MEDIA cards.
  /// Defaults to false so existing pure-model tests keep their explicit
  /// activity fixtures.
  bool quiet = false,
}) {
  final showActivity = verbose || !quiet;
  final toolQueue = List<GatewayToolActivity>.from(toolActivities);
  final displayItems = <dynamic>[];
  final currentGroup = <GatewayToolActivity>[];
  String? lastUserPrompt;

  void flushToolGroup() {
    if (currentGroup.isEmpty) return;
    if (showActivity) displayItems.add(currentGroup.toList());
    currentGroup.clear();
  }

  for (var index = 0; index < messages.length; index++) {
    final msg = messages[index];
    if (msg['display_kind'] == 'hidden') continue;
    final rawRole = (msg['role'] as String?) ?? 'assistant';
    final role = rawRole == 'agent' ? 'assistant' : rawRole;
    if (isToolResultMessage(msg)) {
      if (toolQueue.isNotEmpty) currentGroup.add(toolQueue.removeAt(0));
      continue;
    }

    final content = stripToolResultText(messageContentToText(msg['content']));
    // A typed automation notice can arrive on a system row as well as a user
    // row; resolve it before the role gate so it never becomes a raw bubble.
    final systemEvent = SystemEvent.parse(
      content: content,
      identity: msg['id']?.toString() ?? 'message-${content.hashCode}',
      displayKind: msg['display_kind']?.toString(),
      displayMetadata: _displayMetadata(msg['display_metadata']),
      allowRawLegacy: role == 'user',
    );
    if (systemEvent != null) {
      flushToolGroup();
      displayItems.add(systemEvent);
      continue;
    }
    if (role != 'user' && role != 'assistant') continue;

    // A stored `/skill` or bundle turn carries the whole skill body. Project
    // it to the invocation the user typed before it reaches a bubble.
    final invocation = role == 'user' ? skillInvocationText(content) : null;
    final extracted = role == 'user' && invocation == null
        ? extractAttachmentContent(msg['content'])
        : null;
    final displayContent = invocation ?? extracted?.text ?? content;

    final attachments = <MessageAttachmentRef>[
      ..._metadataAttachments(msg),
      ...?extracted?.attachments,
    ];
    final uniqueAttachments = dedupeAttachments(attachments);
    final reasoning = msg['_gateway_reasoning']?.toString() ?? '';
    final hasReasoning = role == 'assistant' && reasoning.trim().isNotEmpty;
    if (displayContent.isEmpty && uniqueAttachments.isEmpty && !hasReasoning) {
      continue;
    }

    flushToolGroup();

    if (hasReasoning && showActivity) {
      displayItems.add(
        ChatReasoningItem(
          reasoning,
          verbose || msg['_gateway_reasoning_verbose'] == true,
          identity: msg['id']?.toString() ?? 'message-$index',
        ),
      );
    }
    if (displayContent.isNotEmpty || uniqueAttachments.isNotEmpty) {
      if (role == 'user' && displayContent.isNotEmpty) {
        lastUserPrompt = displayContent;
      }
      displayItems.add({
        ...msg,
        'role': role,
        '_display_content': displayContent,
        if (invocation != null) '_skill_invocation': true,
        if (role == 'user' && uniqueAttachments.isNotEmpty)
          '_display_attachments': uniqueAttachments,
        if (role == 'assistant' && lastUserPrompt != null)
          '_retry_prompt': lastUserPrompt,
      });
    }
  }
  flushToolGroup();

  // Tools from gateway events that arrived during streaming but were never
  // matched to a stored message — show them as a trailing card.
  if (showActivity && toolQueue.isNotEmpty) {
    displayItems.add(toolQueue.toList());
  }
  if (showActivity && subagentActivities.isNotEmpty) {
    displayItems.add(List<GatewaySubagentActivity>.from(subagentActivities));
  }
  if (showActivity) {
    displayItems.addAll(notices);
  }

  return displayItems;
}

/// Text a transcript row should contribute to a bubble or an export.
///
/// This is the single projection used outside the bubble list as well: hidden
/// dashboard scaffolding is omitted, and a stored `/skill` turn is reduced to
/// the command the user typed instead of exporting the full skill body.
String? chatDisplayTextForRow(Map<String, dynamic> row) {
  if (row['display_kind'] == 'hidden') return null;
  final rawRole = (row['role'] as String?) ?? 'assistant';
  final role = rawRole == 'agent' ? 'assistant' : rawRole;
  if (role != 'user' && role != 'assistant') return null;
  final content =
      (row['_display_content'] as String?) ??
      stripToolResultText(messageContentToText(row['content']));
  final systemEvent = SystemEvent.parse(
    content: content,
    identity: '',
    displayKind: row['display_kind']?.toString(),
    displayMetadata: _displayMetadata(row['display_metadata']),
    allowRawLegacy: role == 'user',
  );
  if (systemEvent != null) {
    // Injected scaffolding is not the user's prose; export it as a system
    // event card, not under the "You" heading.
    return null;
  }
  final invocation = role == 'user' ? skillInvocationText(content) : null;
  return invocation ?? content;
}

/// Index of the newest chat message row in [items].
///
/// Presentation cards (tool groups, reasoning, notices, slash-command
/// feedback) can trail the transcript; "newest reply" affordances must anchor
/// to the last message, not to the last list entry.
int lastChatMessageIndex(List<dynamic> items) =>
    items.lastIndexWhere((item) => item is Map<String, dynamic>);

List<MessageAttachmentRef> _metadataAttachments(Map<String, dynamic> msg) {
  final raw = msg['_display_attachments'];
  if (raw is! List) return const [];
  return raw.whereType<MessageAttachmentRef>().toList(growable: false);
}

Map<String, dynamic>? _displayMetadata(Object? raw) {
  if (raw is Map) return Map<String, dynamic>.from(raw);
  if (raw is String && raw.trim().isNotEmpty) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) return Map<String, dynamic>.from(decoded);
    } catch (_) {
      // An older gateway may ship non-JSON metadata; the raw prefix still
      // contains enough for the system-event fallback.
    }
  }
  return null;
}
