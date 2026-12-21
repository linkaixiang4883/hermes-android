// Chat screen with real-time streaming via REST API.
// Uses REST endpoints: POST /api/sessions/{id}/chat and
// GET /api/sessions/{id}/messages.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:file_picker/file_picker.dart';
import 'package:image_picker/image_picker.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:share_plus/share_plus.dart';

import '../controllers/slash_command_controller.dart';
import '../controllers/voice_composer_controller.dart';
import '../services/chat_visibility.dart';
import '../services/chat_density_preference.dart';
import '../services/connection_manager.dart';
import '../services/connection_rest_client.dart';
import '../services/attachment_draft_service.dart';
import '../services/composer_draft_store.dart';
import '../services/chat_model_override_store.dart';
import '../services/desktop_gateway_client.dart';
import '../services/gateway_client_registry.dart';
import '../services/gateway_live_turn.dart';
import '../services/gateway_turn_application_controller.dart';
import '../services/gateway_turn_coordinator.dart';
import '../services/gateway_turn_recovery.dart';
import '../services/gateway_turn_ui_projection.dart';
import '../services/live_work_store.dart';
import '../services/remote_files_client.dart';
import '../services/slash_command_policy.dart';
import '../services/tts_voice_config.dart';
import '../services/turn_notification_service.dart';
import '../services/notification_prefs.dart';
import '../services/voice_composer_adapter.dart';
import '../services/ws_client.dart';
import '../theme/hermes_theme.dart';
import '../utils/media_tags.dart';
import '../models/attachment_draft.dart';
import '../models/gateway_activity.dart';
import '../models/gateway_approval.dart';
import '../models/gateway_clarify.dart';
import '../models/gateway_insight.dart';
import '../models/gateway_sensitive_prompt.dart';
import '../models/gateway_turn_contract.dart';
import '../models/message_attachment.dart';
import '../models/projects_tree_overview.dart';
import '../models/session_context.dart';
import '../models/slash_command.dart';
import '../models/turn_usage.dart';
import '../utils/chat_display_items.dart';
import '../utils/chat_history_paging.dart';
import '../utils/chat_history_scroll.dart';
import '../utils/message_content.dart';
import '../utils/message_time.dart';
import '../utils/responsive.dart';
import '../utils/system_event.dart';
import '../utils/turn_recovery_fallback.dart';
import 'files_screen.dart';
import '../widgets/context_usage_bar.dart';
import '../widgets/gateway_activity_card.dart';
import '../widgets/chat_context_header.dart';
import '../widgets/markdown_code_block.dart';
import '../widgets/attachment_draft_tile.dart';
import '../widgets/asset_preview_sheet.dart';
import '../widgets/chat_end_affordance.dart';
import '../widgets/gateway_approval_dialog.dart';
import '../widgets/gateway_clarify_dialog.dart';
import '../widgets/gateway_insight_card.dart';
import '../widgets/gateway_sensitive_prompt_dialog.dart';
import '../widgets/live_work_status_stack.dart';
import '../widgets/media_artifact_card.dart';
import '../widgets/message_attachment_row.dart';
import '../widgets/slash_command_dropdown.dart';
import '../widgets/slash_command_notice_card.dart';
import '../widgets/system_event_card.dart';
import '../widgets/voice_composer_controls.dart';

import 'package:hermes_android/core/l10n/l10n.dart';

/// These colors remain identical in light and dark themes. Their 8.15:1
/// contrast ratio keeps normal user-message text above WCAG AA.
const hermesUserMessageBubbleBackground = Color(0xFFD4AF37);
const hermesUserMessageForeground = Color(0xFF1C1B1F);

/// Recovery v2 opens a new server session and cannot yet target an existing
/// Gateway session. Keep it confined to locally-created drafts; a session from
/// `GET /sessions` must submit through the legacy transport that accepts its
/// exact session id.
@visibleForTesting
bool shouldUseRecoveryV2ForSession(Session session) => session.isLocalDraft;

/// Avoid opening the same local draft once through the legacy client's
/// `session.create` path and again through recovery v2's `session.open` path.
/// If recovery v2 is explicitly unsupported, the local draft may safely fall
/// back to the legacy transport and establish its first server session there.
@visibleForTesting
bool shouldEstablishLegacyDesktopSession(
  Session session, {
  required bool legacyTransportFallback,
}) => !session.isLocalDraft || legacyTransportFallback;

/// Terminal frames: the turn they belong to has settled, one way or another.
///
/// Both the detached-turn recovery and a followed turn end on these; the
/// consumer differs, the classification does not.
const _gatewayTerminalEventTypes = {
  'message.complete',
  'turn.end',
  'turn.error',
  'error',
};

/// Frames of a turn that is still running: the ones a follow keeps rendering.
const _gatewayStreamEventTypes = {
  'message.delta',
  'message.interim',
  'reasoning.delta',
  'thinking.delta',
  'reasoning.available',
};

/// Whether [eventType] is a frame of a running turn.
///
/// The tool family is matched by prefix: `tool.start`/`tool.complete` and
/// their siblings are one activity card, so a name this build has not heard of
/// still belongs on screen.
bool _isStreamFrameType(String eventType) =>
    _gatewayStreamEventTypes.contains(eventType) ||
    eventType.startsWith('tool.');

/// Whether terminal [event] reports a FAILED turn rather than a settled one.
bool _terminalFrameReportsFailure(StreamEvent event) {
  if (event.type == 'error' || event.type == 'turn.error') return true;
  const failureStatuses = {
    'error',
    'failed',
    'interrupted',
    'cancelled',
    'canceled',
  };
  final status = event.data['status']?.toString().trim().toLowerCase();
  return failureStatuses.contains(status);
}

class _ModelChoice {
  final String provider;
  final String model;

  const _ModelChoice({required this.provider, required this.model});
}

/// Per-chat model picker with a live filter over model IDs and provider names.
///
/// Filtering only decides which rows are visible; it never changes the
/// selected choice or applies anything. A selected row hidden by the query
/// stays selected, and duplicate model IDs remain distinct by provider.
class _ChatModelPickerSheet extends StatefulWidget {
  const _ChatModelPickerSheet({
    required this.choices,
    required this.modelInfo,
    required this.initialChoice,
    required this.initialEffort,
    required this.providerChoiceRequired,
  });

  final List<_ModelChoice> choices;
  final Map<String, dynamic> modelInfo;
  final _ModelChoice? initialChoice;
  final String initialEffort;
  final bool providerChoiceRequired;

  @override
  State<_ChatModelPickerSheet> createState() => _ChatModelPickerSheetState();
}

class _ChatModelPickerSheetState extends State<_ChatModelPickerSheet> {
  final _searchController = TextEditingController();
  late _ModelChoice? _selectedChoice = widget.initialChoice;
  late String _selectedEffort = widget.initialEffort;

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final query = _searchController.text.trim().toLowerCase();
    final visibleChoices = widget.choices
        .where(
          (choice) =>
              choice.model.toLowerCase().contains(query) ||
              choice.provider.toLowerCase().contains(query),
        )
        .toList(growable: false);

    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SafeArea(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 640),
          child: Column(
            children: [
              // Let the header and search scroll too: on a compact phone or
              // at large text sizes the keyboard can leave very little room.
              Expanded(
                child: CustomScrollView(
                  keyboardDismissBehavior:
                      ScrollViewKeyboardDismissBehavior.onDrag,
                  slivers: [
                    SliverToBoxAdapter(
                      child: Column(
                        children: [
                          ListTile(
                            leading: const Icon(Icons.tune),
                            title: Text(
                              context.l10n.model_and_thinking_for_this_chat,
                            ),
                            subtitle: Text(
                              'Profile default: ${widget.modelInfo['model'] ?? 'unknown'}'
                              '${widget.modelInfo['provider'] == null ? '' : ' • ${widget.modelInfo['provider']}'}',
                            ),
                          ),
                          if (widget.providerChoiceRequired)
                            const Padding(
                              padding: EdgeInsets.fromLTRB(16, 0, 16, 12),
                              child: Text(
                                'This model is available from multiple providers. Choose a provider to continue.',
                              ),
                            ),
                          Padding(
                            padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
                            child: InputDecorator(
                              decoration: InputDecoration(
                                labelText: context.l10n.thinking_effort,
                                border: const OutlineInputBorder(),
                              ),
                              child: DropdownButtonHideUnderline(
                                child: DropdownButton<String>(
                                  isExpanded: true,
                                  value: _selectedEffort,
                                  items: _reasoningEffortOptions
                                      .map(
                                        (effort) => DropdownMenuItem(
                                          value: effort,
                                          child: Text(
                                            _reasoningEffortLabel(
                                              context,
                                              effort,
                                            ),
                                          ),
                                        ),
                                      )
                                      .toList(growable: false),
                                  onChanged: (value) {
                                    if (value == null) return;
                                    setState(() => _selectedEffort = value);
                                  },
                                ),
                              ),
                            ),
                          ),
                          Padding(
                            padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                            child: TextField(
                              key: const Key('chat-model-search'),
                              controller: _searchController,
                              decoration: InputDecoration(
                                labelText: context.l10n.search,
                                prefixIcon: const Icon(Icons.search),
                                border: const OutlineInputBorder(),
                                suffixIcon: _searchController.text.isEmpty
                                    ? null
                                    : IconButton(
                                        tooltip: context.l10n.clear_search,
                                        icon: const Icon(Icons.clear),
                                        onPressed: () =>
                                            setState(_searchController.clear),
                                      ),
                              ),
                              autocorrect: false,
                              enableSuggestions: false,
                              textInputAction: TextInputAction.search,
                              onChanged: (_) => setState(() {}),
                            ),
                          ),
                          const Divider(height: 1),
                        ],
                      ),
                    ),
                    if (visibleChoices.isEmpty)
                      SliverToBoxAdapter(
                        child: Padding(
                          padding: const EdgeInsets.all(24),
                          child: Text(
                            context.l10n.no_matches,
                            textAlign: TextAlign.center,
                          ),
                        ),
                      )
                    else
                      SliverList.builder(
                        itemCount: visibleChoices.length,
                        itemBuilder: (context, index) {
                          final choice = visibleChoices[index];
                          final selected =
                              choice.model == _selectedChoice?.model &&
                              choice.provider == _selectedChoice?.provider;
                          return ListTile(
                            leading: Icon(
                              selected
                                  ? Icons.check_circle
                                  : Icons.smart_toy_outlined,
                              color: selected
                                  ? Theme.of(context).colorScheme.primary
                                  : null,
                            ),
                            title: Text(choice.model),
                            subtitle: Text(choice.provider),
                            onTap: () =>
                                setState(() => _selectedChoice = choice),
                          );
                        },
                      ),
                  ],
                ),
              ),
              const Divider(height: 1),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
                child: OverflowBar(
                  alignment: MainAxisAlignment.end,
                  overflowAlignment: OverflowBarAlignment.end,
                  spacing: 8,
                  children: [
                    TextButton(
                      onPressed: () => Navigator.pop(context),
                      child: Text(context.l10n.cancel),
                    ),
                    FilledButton(
                      onPressed: _selectedChoice == null
                          ? null
                          : () => Navigator.pop(
                              context,
                              _ModelSelection(
                                choice: _selectedChoice!,
                                reasoningEffort: _selectedEffort,
                              ),
                            ),
                      child: Text(context.l10n.apply_to_this_chat),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ModelSelection {
  final _ModelChoice choice;
  final String reasoningEffort;

  const _ModelSelection({required this.choice, required this.reasoningEffort});
}

const _reasoningEffortOptions = <String>[
  'none',
  'minimal',
  'low',
  'medium',
  'high',
  'xhigh',
  'max',
  'ultra',
];

String _reasoningEffortLabel(BuildContext context, String effort) {
  return switch (effort) {
    'none' => context.l10n.off_no_thinking,
    'minimal' => context.l10n.reasoning_minimal,
    'low' => context.l10n.reasoning_low,
    'medium' => context.l10n.reasoning_medium,
    'high' => context.l10n.reasoning_high,
    'xhigh' => context.l10n.extra_high,
    'max' => context.l10n.reasoning_max,
    'ultra' => context.l10n.reasoning_ultra,
    _ => effort,
  };
}

enum _ResponseTransport { none, rest, desktop }

@visibleForTesting
typedef TestRemotePromptSubmit =
    Future<void> Function({
      required String sessionId,
      required String text,
      required StreamCallback onEvent,
      required void Function() onSent,
    });

@visibleForTesting
typedef TestRemoteAttachmentUpload =
    Future<AttachmentUploadReceipt> Function({
      required AttachmentDraft draft,
      required String dataUrl,
    });

/// Loads the gateway's authoritative chat-to-Project placement in tests.
@visibleForTesting
typedef TestProjectOverviewLoader = Future<ProjectsTreeOverview> Function();

/// The result of looking up a chat in an authoritative Projects tree.
///
/// [known] distinguishes a chat explicitly filed under Home (known, with no
/// Project name) from a chat absent from a response that may have raced its
/// first server-side persistence (unknown). The latter must not erase a valid
/// navigation-time Project label.
@visibleForTesting
class ChatProjectHeaderResolution {
  final bool known;
  final String? projectName;

  const ChatProjectHeaderResolution._({
    required this.known,
    required this.projectName,
  });

  static const unknown = ChatProjectHeaderResolution._(
    known: false,
    projectName: null,
  );

  const ChatProjectHeaderResolution.known(this.projectName) : known = true;
}

/// Resolves the first canonical session id present in [overview].
///
/// Callers pass the gateway's stored id before any draft/mobile id. This makes
/// the durable record authoritative after `session.open` reconciliation while
/// still supporting existing sessions whose app id is already the stored id.
@visibleForTesting
ChatProjectHeaderResolution resolveChatProjectHeader(
  ProjectsTreeOverview overview,
  Iterable<String> sessionIds,
) {
  for (final rawId in sessionIds) {
    final id = rawId.trim();
    if (id.isEmpty) continue;
    final ownerId = overview.sessionProjects[id];
    if (ownerId == null) continue;
    if (ownerId == ProjectsTreeOverview.noProjectId) {
      return const ChatProjectHeaderResolution.known(null);
    }
    return ChatProjectHeaderResolution.known(overview.ownerLabelOf(id));
  }
  return ChatProjectHeaderResolution.unknown;
}

@visibleForTesting
typedef TestComposerDraftReader =
    Future<String?> Function({
      required String connectionId,
      required String sessionId,
    });

/// Mutable holder that lets a test reach the ChatScreen's Desktop
/// connection-state handler when no real gateway is configured. The screen
/// fills [handler] in `initState`; the test then calls it with the state
/// transitions a reconnecting `DesktopGatewayClient` would emit.
@visibleForTesting
class TestDesktopConnectionHook {
  void Function(DesktopConnectionState state)? handler;
}

/// Test seam for session-scoped terminal events that arrive after the
/// prompt.submit listener was detached by a socket close.
@visibleForTesting
class TestDesktopAsyncEventHook {
  void Function(StreamEvent event)? handler;
}

/// Test seam for the live-turn projections the shared gateway client pushes to
/// a mounted chat screen.
///
/// The screen fills [handler] in `initState`, where it also registers its
/// listener on the client; a test then hands it the projection a
/// `session.resume` would have produced, without a socket — real local WS
/// traffic cannot share a suite with TestWidgetsFlutterBinding.
@visibleForTesting
class TestDesktopLiveTurnHook {
  void Function(String mobileSessionId, LiveTurnProjection? projection)?
  handler;
}

/// Test seam for the truncated-replay reports the shared gateway client
/// forwards from the transport (Phase 5).
///
/// The screen fills [handler] in `initState`, where it also registers its
/// listener on the client; a test then hands it the mobile session id a
/// truncated `session.events.since` would have reported, without a socket.
@visibleForTesting
class TestDesktopReplayTruncatedHook {
  void Function(String mobileSessionId)? handler;
}

/// Repeat usage frames share the incoming total; skipping them avoids a
/// redundant rebuild for the same turn snapshot.
@visibleForTesting
bool isRepeatTurnUsage(TurnUsage? current, TurnUsage next) =>
    current?.totalTokens == next.totalTokens;

/// Injectable breakdown fetcher so usage refresh runs under test doubles
/// without a live Desktop gateway socket.
@visibleForTesting
typedef TestContextUsageFetcher =
    Future<Map<String, dynamic>?> Function({required String sessionId});

/// Injectable slash transport so the compress button runs without a socket.
@visibleForTesting
typedef TestSlashExec = Future<String> Function(String command);

class _PendingSensitivePrompt {
  final GatewaySensitivePromptRequest request;
  final int responseGeneration;

  const _PendingSensitivePrompt(this.request, this.responseGeneration);
}

class _PendingClarifyPrompt {
  final GatewayClarifyRequest request;
  final int responseGeneration;

  const _PendingClarifyPrompt(this.request, this.responseGeneration);
}

class ChatScreen extends StatefulWidget {
  final SavedConnection connection;
  final Session session;

  /// The server-owned Project this chat was opened from, when known.
  /// `null` stays explicit as Unassigned in the sticky context header.
  final String? projectName;

  /// The owning Project's working directory on the gateway host. Forwarded as
  /// `cwd` when this chat's session is created, so a Project chat runs inside
  /// the project folder — stock Hermes derives project membership from the
  /// session cwd (`project_for_path`), so the cwd is the filing.
  final String? projectWorkingDirectory;

  /// Optional text supplied by Android's share sheet. It only prefills the
  /// composer; sending remains an explicit user action.
  final String? initialComposerText;

  /// Validated app-private files supplied by Android's share sheet.
  final List<AttachmentDraft> initialAttachmentDrafts;

  final GatewayTurnApplicationController? turnApplicationController;

  /// The application's shared gateway connections. When supplied, this screen
  /// borrows the connection's client (and must not close it); when null it
  /// keeps building its own, which it owns and closes.
  final GatewayClientRegistry? gatewayRegistry;

  @visibleForTesting
  final GatewayTurnApplicationSession? testTurnApplicationSession;

  @visibleForTesting
  final ApiClient? testApiClient;

  /// Test seam for the dashboard-backed REST client. Tests that keep a
  /// desktop-gateway fixture must inject this, or the history/model reads would
  /// try a real dashboard origin.
  @visibleForTesting
  final HermesRestClient? testRestClient;

  @visibleForTesting
  final AttachmentDraftService? testAttachmentDraftService;

  @visibleForTesting
  final TestRemotePromptSubmit? testRemotePromptSubmit;

  @visibleForTesting
  final Future<String?> Function()? testServerFilePicker;

  @visibleForTesting
  final TestRemoteAttachmentUpload? testRemoteAttachmentUpload;

  @visibleForTesting
  final List<AttachmentDraft> testInitialAttachmentDrafts;

  @visibleForTesting
  final TestComposerDraftReader? testComposerDraftReader;

  @visibleForTesting
  final VoiceComposerAdapter? testVoiceComposerAdapter;

  /// Lets a test observe what the chat posts to Android when a turn settles,
  /// without touching the notification platform channel.
  @visibleForTesting
  final TurnNotificationService? testTurnNotifications;

  /// Passed by tests when no real Desktop gateway is configured: the
  /// screen attaches its connection-state handler to this hook in
  /// `initState`, so a test can drive drop-during-turn → reconnect →
  /// resync transitions without a live socket.
  @visibleForTesting
  final TestDesktopConnectionHook? testDesktopConnectionHook;

  @visibleForTesting
  final TestDesktopAsyncEventHook? testDesktopAsyncEventHook;

  /// Passed by tests when no real Desktop gateway is configured: the screen
  /// attaches its live-turn handler to this hook in `initState`, so a test can
  /// deliver the projection a `session.resume` snapshot would have produced
  /// without a live socket.
  @visibleForTesting
  final TestDesktopLiveTurnHook? testDesktopLiveTurnHook;

  /// Passed by tests when no real Desktop gateway is configured: the screen
  /// attaches its truncated-replay handler to this hook in `initState`, so a
  /// test can deliver the report a `session.events.since` window that the
  /// gateway's ring evicted would have produced, without a live socket.
  @visibleForTesting
  final TestDesktopReplayTruncatedHook? testDesktopReplayTruncatedHook;

  /// Supplies an authoritative Projects tree without a real gateway.
  @visibleForTesting
  final TestProjectOverviewLoader? testProjectOverviewLoader;

  /// Invoked on every `_ensureDesktopSession()` call so a test can assert
  /// the reattach resync actually re-bound the session.
  @visibleForTesting
  final VoidCallback? testDesktopSessionEnsured;

  /// Receives the `refresh` flag of every `_ensureDesktopSession()` call, so a
  /// test can pin that a chat entry and an app resume ask the gateway for the
  /// CURRENT live-turn snapshot instead of reusing the stored one.
  @visibleForTesting
  final void Function(bool refresh)? testDesktopEnsureSessionHook;

  /// Receives the gateway client this screen bound to, so a test can assert
  /// ownership — borrowed from [gatewayRegistry] or built here — without a
  /// live gateway.
  @visibleForTesting
  final ValueChanged<DesktopGatewayClient>? testDesktopGatewayObserver;

  /// Test seam mirroring `DesktopGatewayClient.storedSessionKeyFor`: maps
  /// the mobile session id to the gateway's stored DB key so a test can
  /// assert the reattach history refetch targets the stored identity.
  @visibleForTesting
  final String? Function(String mobileSessionId)? testStoredSessionKey;

  /// Overrides the WS breakdown fetch in tests (see [_refreshContextUsage]).
  @visibleForTesting
  final TestContextUsageFetcher? testContextUsageFetcher;

  /// Overrides the slash transport in tests (see [_runCompress]).
  @visibleForTesting
  final TestSlashExec? testSlashExec;

  /// Lets widget tests observe the exact stored-session scope bound to an
  /// artifact tap without opening a real dashboard connection.
  @visibleForTesting
  final RemoteFilesDataSource Function(String storedSessionId)?
  testMediaFilesClient;

  /// Initial YOLO state for widget tests (no gateway round-trip needed).
  @visibleForTesting
  final bool? testYoloEnabled;

  /// Toggle hook for widget tests; receives the desired state and returns the
  /// gateway's effective answer (the server ORs the flag with global config).
  @visibleForTesting
  final Future<bool> Function(bool enabled)? testYoloToggle;

  const ChatScreen({
    required this.connection,
    required this.session,
    this.projectName,
    this.projectWorkingDirectory,
    this.initialComposerText,
    this.initialAttachmentDrafts = const [],
    this.turnApplicationController,
    this.gatewayRegistry,
    this.testTurnApplicationSession,
    this.testApiClient,
    this.testRestClient,
    this.testAttachmentDraftService,
    this.testRemotePromptSubmit,
    this.testServerFilePicker,
    this.testRemoteAttachmentUpload,
    this.testInitialAttachmentDrafts = const [],
    this.testComposerDraftReader,
    this.testVoiceComposerAdapter,
    this.testTurnNotifications,
    this.testDesktopConnectionHook,
    this.testDesktopAsyncEventHook,
    this.testDesktopLiveTurnHook,
    this.testDesktopReplayTruncatedHook,
    this.testProjectOverviewLoader,
    this.testDesktopSessionEnsured,
    this.testDesktopEnsureSessionHook,
    this.testDesktopGatewayObserver,
    this.testStoredSessionKey,
    this.testContextUsageFetcher,
    this.testSlashExec,
    this.testMediaFilesClient,
    this.testYoloEnabled,
    this.testYoloToggle,
    super.key,
  });

  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatScreen> with WidgetsBindingObserver {
  List<Map<String, dynamic>> _messages = [];

  /// Local epoch-seconds stamp for optimistic rows. History rows carry the
  /// server's per-message timestamp; locally inserted rows must not wait for a
  /// history refresh to show a clock.
  double _messageTimestampNow() =>
      DateTime.now().millisecondsSinceEpoch / 1000.0;

  /// Marks a locally pending assistant row complete and stamps the completion
  /// clock. Historical rows already carry the server timestamp; this only
  /// rewrites rows whose `_gateway_pending_response` was true.
  void _markAssistantComplete(Map<String, dynamic> message) {
    if (message['_gateway_pending_response'] == true) {
      message['timestamp'] = _messageTimestampNow();
    }
    message['_gateway_pending_response'] = false;
  }

  final List<GatewayToolActivity> _toolActivities = [];
  final List<GatewaySubagentActivity> _subagentActivities = [];
  final Map<String, GatewayNotification> _gatewayNotifications = {};
  final Map<String, Timer> _notificationTimers = {};

  /// Timetable of the session's gateway notices: one collapsed review card
  /// plus at most [_maxBackgroundNoticeCards] completions.
  ///
  /// Page-local on purpose. These cards used to live in a process-wide map
  /// keyed by session, so leaving and re-entering a chat brought back notices
  /// the user had already read (and had no way to close).
  final List<GatewayNotice> _gatewayNotices = [];

  /// Identities closed during this visit: a replayed frame or a rebuild must
  /// not resurrect a card the user swiped away.
  final Set<String> _dismissedGatewayNotices = {};

  static const _maxBackgroundNoticeCards = 2;

  bool _loading = true;
  String? _error;

  /// Current bubble density. The settings card broadcasts changes so a chat
  /// that is already mounted re-lays out immediately.
  ChatDensity _chatDensity = chatDensitySelection.value;

  /// Effective YOLO state of this chat (approvals skipped). Null until the
  /// gateway's attach payload reports it; the app-bar button stays hidden then.
  bool _yoloEnabled = false;
  bool _yoloKnown = false;
  bool _yoloBusy = false;
  late final ApiClient _client;
  late final HermesRestClient _restClient;
  late final GatewayChatClient _gateway;
  late final AttachmentDraftService _attachmentDraftService;
  late final AttachmentDraftSendCoordinator _attachmentSendCoordinator;
  late final Future<ChatModelOverrideStore> _chatModelStore;
  late final Future<void> _sessionModelRestore;
  DesktopGatewayClient? _desktopGateway;

  /// Session-level live work (subagents + background processes) shown above
  /// the composer. Null on legacy/REST-only connections.
  LiveWorkStore? _liveWorkStore;

  /// Tokens for the two listeners this route attached to [_desktopGateway].
  ///
  /// The Phase 2B connection is shared across the app, so this route must
  /// detach exactly its own registrations on dispose instead of clearing a
  /// connection-wide listener slot that now belongs to whoever else is
  /// attached (draft controller, notification/approval path).
  Object? _desktopAsyncEventToken;
  Object? _desktopSessionBoundToken;
  Object? _desktopConnectionListenerToken;
  Object? _desktopLiveTurnToken;
  Object? _desktopReplayTruncatedToken;

  /// The app-level prompt registry, watched so a prompt registered while this
  /// screen was unmounted (or dropped by a reconnect) still opens its dialog.
  Listenable? _pendingPromptsListenable;
  VoidCallback? _pendingPromptsListener;

  /// Whether this screen built the gateway client it bound to, and is
  /// therefore the one that closes it.
  ///
  /// False when the client came from [ChatScreen.gatewayRegistry]: that
  /// connection belongs to the application — a running turn keeps streaming on
  /// it while the user is elsewhere, and the next visit re-attaches to the same
  /// socket — so this route must only detach its listeners.
  bool _ownsClient = false;
  GatewayTurnApplicationSession? _turnApplicationSession;
  Object? _turnApplicationAsyncEventRegistration;
  Object? _turnApplicationSettledRegistration;
  Object? _turnApplicationBoundRegistration;
  DesktopConnectionState _desktopConnectionState =
      DesktopConnectionState.disconnected;
  bool _appInBackground = false;

  /// Whether the socket has already reached `connected` once for this screen.
  /// Only a transition back to connected (i.e. after a drop) re-binds the
  /// session; the first connect is covered by the init-time ensure.
  bool _desktopHasConnected = false;

  // Context usage display (Task 2): the WS breakdown snapshot and the
  // REST stream-tail fallback for the current turn. Never persisted;
  // [_usageSessionId] tracks which session they belong to.
  TurnUsage? _lastTurnUsage;
  SessionContext? _contextUsage;
  String? _usageSessionId;

  // Chat sending state
  final _textController = TextEditingController();
  late final SlashCommandController _slashController;
  final List<SlashCommandNotice> _slashNotices = [];
  bool _preparingSend = false;
  int _composerRevision = 0;
  final _imagePicker = ImagePicker();
  final List<AttachmentDraft> _attachmentDrafts = [];
  String? _sessionModel;
  String? _sessionProvider;
  String? _sessionReasoningEffort;
  String? _projectName;
  String? _storedSessionId;
  int _projectNameRefreshGeneration = 0;
  bool _sessionModelOverride = false;
  bool _loadingModelOptions = false;
  bool _changingModel = false;
  bool _sending = false;
  bool _streaming = false;
  GatewayTurnStatus? _gatewayTurnStatus;

  /// Whether this screen is showing a turn that is running somewhere else —
  /// the gateway resumed this chat with an `inflight` snapshot — rather than
  /// one it submitted itself.
  ///
  /// [LiveTurnProjection] rebuilds the bubbles, but the transcript still
  /// belongs to the stored rows: the flag is what tells the exit path that the
  /// projected rows in [_messages] are a reconstruction to drop and refetch.
  bool _followLiveTurn = false;

  /// The status this screen put up for follow mode, so leaving it clears only
  /// that one: the turn-recovery path publishes its own `recovery` status, and
  /// an exit must not wipe it.
  GatewayTurnStatus? _followLiveTurnStatus;

  /// The last projection [_enterFollowMode] rebuilt the turn from.
  ///
  /// Held because the transcript and the followed turn have different owners:
  /// every authoritative history response replaces [_messages] wholesale, and
  /// such a response knows nothing about the running turn. Replaying this
  /// snapshot on top of the fresh rows is what keeps the reply the user is
  /// watching on screen (see [_reapplyFollowedProjection]). Null while nothing
  /// is followed, and cleared on exit: the snapshot is stale the moment the
  /// gateway stops reporting the turn.
  LiveTurnProjection? _followProjectionSource;

  /// 本轮跟随已渲染的助手文本：历史整体替换后重放投影时用它兜底，
  /// 因为无 inflight 的 resume 快照 assistant 为空。
  String _followStreamedText = '';

  /// A followed turn's prompt could not be read back yet (a history read was
  /// in flight, or a reattach resync owns the fetch). Retried once it settles.
  bool _followPromptRefetchPending = false;

  /// Monotonic serial of [_fetchMessages] calls, and of the newest one whose
  /// response was applied: a response that lands after a later one replaced
  /// the transcript is stale and dropped.
  int _historyFetchSerial = 0;
  int _historyAppliedSerial = 0;

  /// Highest stream `seq` this screen has already applied while following,
  /// keyed by the frame's turn scope (`''` for the unscoped transport stream).
  ///
  /// The socket gates frames by exactly this watermark, but one frame can be
  /// handed to this screen more than once — the shared connection reaches it
  /// through its own registration and, for recovery sessions, through the
  /// controller's forwarder, and a replayed frame can overlap a live one — so
  /// the projection needs the same rule applied where it is rendered. A frame
  /// with no `seq` has no ordering contract to violate and always passes, and
  /// the map is cleared with the follow it describes.
  final Map<String, int> _followStreamSeq = {};

  /// Whether this screen's own prompt submission is still in flight.
  ///
  /// NOT [_streaming]/[_sending]: a followed remote turn sets those too, and
  /// the follow is precisely the case where the async bridge MUST deliver
  /// stream frames. Only the submit that owns the optimistic bubbles may
  /// render them while it runs; the bridge's copy of the same frame is its
  /// duplicate and is dropped here.
  bool _localSubmitActive = false;

  /// Whether the resume an unfollowed stream frame asked for is still in
  /// flight (see [_requestExternalTurnFollow]).
  bool _externalFollowAttachPending = false;

  _ResponseTransport _activeResponseTransport = _ResponseTransport.none;
  String? _activeClientTurnId;
  bool _recoveringTurn = false;
  bool _legacyTransportFallback = false;
  bool _stockGatewayFallback = false;
  bool _legacyHistoryResyncPending = false;
  bool _legacyHistoryResyncing = false;

  /// Set when a submitted legacy prompt loses its socket before completion.
  /// The server keeps the turn running detached, so authoritative history is
  /// polled until a terminal row beyond the pre-submit durable ID appears.
  bool _pendingReattachResync = false;
  bool _reattachResyncing = false;
  bool _reattachImmediateRetryRequested = false;
  bool _legacyDesktopPromptSubmitted = false;
  int _reattachGeneration = 0;
  int _reattachMessageIdWatermark = 0;
  int _reattachLegacyTerminalWatermark = 0;
  int _reattachRetryAttempt = 0;
  Timer? _reattachRetryTimer;
  static const _reattachRetryBaseDelay = Duration(milliseconds: 500);
  static const _reattachRetryMaxDelay = Duration(seconds: 30);
  static const _historyPageSize = chatHistoryPageSize;

  /// Backstop for [releaseClientAfterStreamSettles] on the dispose path: a
  /// stream that never settles must not hold this screen's HTTP client open
  /// for the life of the process.
  static const _detachedStreamCloseDeadline = Duration(minutes: 30);

  /// Bumped every time authoritative history replaces [_messages]. The submit
  /// catch path compares it against the value captured at send time to tell
  /// whether a reattach resync already made the server history
  /// authoritative before it restores the composer.
  int _historyGeneration = 0;
  int _responseGeneration = 0;
  bool _loadingOlderHistory = false;
  bool _noMoreHistory = false;
  bool _deferredHistoryRefreshPending = false;
  bool _deferredHistoryRefreshing = false;
  bool _stopResponseInFlight = false;
  bool _approvalDialogOpen = false;
  bool _approvalRouteOpen = false;

  /// Set when the turn-end clear closed (or pre-closed) the approval dialog:
  /// its close path reads this so the close is never mistaken for a denial —
  /// the legacy shape has no request id for the cancelled set to carry.
  bool _approvalTurnEndDismissed = false;
  String? _activeApprovalServerRequestId;
  final Set<String> _cancelledInteractiveRequestIds = {};
  final List<_PendingSensitivePrompt> _sensitivePromptQueue = [];
  final Set<String> _expiredSensitivePromptIds = {};
  _PendingSensitivePrompt? _activeSensitivePrompt;
  bool _sensitivePromptRouteOpen = false;
  final List<_PendingClarifyPrompt> _clarifyPromptQueue = [];
  _PendingClarifyPrompt? _activeClarifyPrompt;
  bool _clarifyPromptRouteOpen = false;

  // Voice input / spoken replies
  final FlutterTts _flutterTts = FlutterTts();
  late final VoiceComposerController _voiceComposer;
  bool _voiceReplyEnabled = true;
  bool _awaitingVoiceReply = false;
  String? _voiceStatus;
  String? _sttLocaleId;

  // Verbose mode
  bool _verboseMode = false;

  // Scroll management
  final _scrollController = ScrollController();
  final _scrollCoordinator = ChatScrollCoordinator();
  final _endAffordanceController = ChatEndAffordanceController();
  bool _streamFollowScheduled = false;

  /// True while a finger is down on the transcript. The streaming follow
  /// must not jump to the end under it: that is what made taps on the
  /// reasoning / tool cards land on whatever scrolled into their place.
  bool _transcriptPointerDown = false;
  bool _initialEndFrameScheduled = false;
  double? _initialEndLastExtent;
  int _initialEndStableFrames = 0;
  int _initialEndFramesRemaining = 0;
  static const _initialEndFrameBudget = 12;
  static const _requiredStableEndFrames = 2;
  static const _stableExtentTolerance = 0.5;

  late final TurnNotificationService _turnNotifications;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _projectName = _normalisedProjectName(widget.projectName);
    if (widget.testYoloEnabled case final yolo?) {
      _yoloEnabled = yolo;
      _yoloKnown = true;
    }
    _textController.addListener(_onComposerChanged);
    _slashController = SlashCommandController(
      cacheScope: _connectionIdentity,
      loadCatalog: () async {
        final gateway = _desktopGateway;
        if (gateway == null) {
          throw StateError('Slash commands need the Desktop gateway');
        }
        return gateway.fetchSlashCommands(sessionId: widget.session.id);
      },
    )..addListener(_onSlashCommandChanged);
    if (widget.initialComposerText case final shared?) {
      _textController.text = shared;
      _textController.selection = TextSelection.collapsed(
        offset: shared.length,
      );
    } else {
      // Restore this session's draft: leaving the chat must never lose it.
      final composerRevision = _composerRevision;
      final readDraft =
          widget.testComposerDraftReader ?? ComposerDraftStore.read;
      unawaited(
        readDraft(
          connectionId: widget.connection.id,
          sessionId: widget.session.id,
        ).then((draft) {
          if (!mounted || draft == null) return;
          // The user may have started typing while the read was in flight:
          // even if they cleared or sent that newer text, never resurrect the
          // older stored value just because the composer is empty again.
          if (_composerRevision != composerRevision ||
              _textController.text.isNotEmpty) {
            return;
          }
          _textController.text = draft;
          _textController.selection = TextSelection.collapsed(
            offset: draft.length,
          );
        }),
      );
    }
    _turnNotifications =
        widget.testTurnNotifications ?? TurnNotificationService.shared;
    unawaited(_turnNotifications.ensureInitialized());
    // A notification action that could not answer directly (the request is
    // owned by this screen's gateway, not the app-level controller) lands in
    // the shared store; consume it on mount and whenever it changes while
    // this chat is open — the already-mounted owner must observe it too.
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _consumePendingNotificationApproval(),
    );
    pendingNotificationApprovals.addListener(
      _consumePendingNotificationApproval,
    );
    ChatVisibility.visible.enter(widget.session.id);
    _client =
        widget.testApiClient ??
        ApiClient(
          baseUrl: widget.connection.baseUrl,
          apiKey: widget.connection.apiKey,
          pathPrefix: widget.connection.gatewayPrefix ?? '',
        );
    _restClient =
        widget.testRestClient ??
        widget.testApiClient ??
        buildConnectionRestClient(
          widget.connection,
          dashboard: usesDashboardRest(widget.connection)
              ? widget.gatewayRegistry?.clientFor(widget.connection).dashboard
              : null,
        );
    _gateway = GatewayChatClient(_client);
    _attachmentDraftService =
        widget.testAttachmentDraftService ?? AttachmentDraftService();
    _attachmentSendCoordinator = AttachmentDraftSendCoordinator(
      _attachmentDraftService,
    );
    _voiceComposer = VoiceComposerController(
      textController: _textController,
      adapter:
          widget.testVoiceComposerAdapter ?? SpeechToTextVoiceComposerAdapter(),
    )..addListener(_onVoiceComposerChanged);
    _attachmentDrafts
      ..addAll(widget.initialAttachmentDrafts)
      ..addAll(widget.testInitialAttachmentDrafts);
    _chatModelStore = ChatModelOverrideStore.open();
    _sessionModelRestore = _restoreSessionModelOverride();
    final hasDashboardAuth =
        widget.connection.dashboardProxied ||
        (widget.connection.dashboardUsername?.trim().isNotEmpty == true &&
            widget.connection.dashboardPassword?.trim().isNotEmpty == true);
    if (widget.connection.desktopGatewayUrl?.trim().isNotEmpty == true ||
        hasDashboardAuth) {
      try {
        // Borrow the application's client for this connection when one was
        // handed down; only a screen with no registry builds (and owns) its own.
        final shared = widget.gatewayRegistry?.clientFor(widget.connection);
        final gateway =
            shared ?? DesktopGatewayClient.fromConnection(widget.connection);
        _desktopGateway = gateway;
        _ownsClient = shared == null;
        _liveWorkStore =
            LiveWorkStore(
                loadSubagents: () => gateway.listLiveSubagents(
                  sessionId: widget.session.id,
                  profile: widget.session.profile,
                  workingDirectory: widget.projectWorkingDirectory,
                ),
                loadProcesses: () => gateway.listLiveProcesses(
                  sessionId: widget.session.id,
                  profile: widget.session.profile,
                  workingDirectory: widget.projectWorkingDirectory,
                ),
              )
              ..addListener(_onLiveWorkChanged);
        // Register the Project folder before ANY RPC can create the session:
        // a draft's first send may be the creation point, and a create without
        // the cwd files the chat outside its Project.
        final projectFolder = widget.projectWorkingDirectory?.trim();
        if (projectFolder != null && projectFolder.isNotEmpty) {
          gateway.rememberWorkingDirectory(widget.session.id, projectFolder);
        }
        _desktopAsyncEventToken = gateway.addAsyncEventListener(
          _handleDesktopAsyncEvent,
        );
        _pendingPromptsListenable = gateway.pendingPrompts;
        void onPendingPrompts() => _onPendingPromptsChanged();
        _pendingPromptsListener = onPendingPrompts;
        gateway.pendingPrompts.addListener(onPendingPrompts);
        _desktopConnectionListenerToken = gateway.addConnectionListener(
          _onDesktopConnectionChanged,
        );
        // The listener only hears transitions. A borrowed client may have
        // connected before this screen mounted (the registry hands out
        // long-lived instances — the session list or the draft owner opens
        // the connection first), so seed from what the client holds now;
        // without this the header claimed offline for the whole visit.
        _desktopConnectionState = gateway.connectionState;
        _desktopHasConnected =
            _desktopConnectionState == DesktopConnectionState.connected;
        _desktopSessionBoundToken = gateway.addSessionBoundListener(
          _onSessionBound,
        );
        // Follow the running turn, not just the socket. The shared connection
        // outlives this route, so the resume below is what refreshes the
        // snapshot this screen rebuilds its bubbles from.
        _desktopLiveTurnToken = gateway.addLiveTurnListener(_onDesktopLiveTurn);
        widget.testDesktopLiveTurnHook?.handler = _onDesktopLiveTurn;
        // A replay window the gateway's ring evicted leaves a hole in this
        // chat's stream that no frame will fill: the report is what makes this
        // screen re-read history (see [_onDesktopReplayTruncated]).
        _desktopReplayTruncatedToken = gateway.addReplayTruncatedListener(
          _onDesktopReplayTruncated,
        );
        widget.testDesktopReplayTruncatedHook?.handler =
            _onDesktopReplayTruncated;
        widget.testDesktopGatewayObserver?.call(gateway);
        // Entering the chat asks for the CURRENT snapshot: the binding this
        // client already holds may predate the turn the user came back for.
        unawaited(
          _ensureDesktopSession(refresh: true).then(
            (_) {
              if (mounted && !widget.session.isLocalDraft) {
                _liveWorkStore?.start();
              }
            },
            onError: (_) {},
          ),
        );
      } on ArgumentError {
        // The regular mobile chat remains usable; selection surfaces the
        // actionable configuration error when Desktop attachments are needed.
        _desktopGateway = null;
        _ownsClient = false;
      }
    }
    // Test seam: with no real gateway, hand the same handler to the test
    // hook so it can simulate reconnect transitions.
    widget.testDesktopConnectionHook?.handler = _onDesktopConnectionChanged;
    widget.testDesktopAsyncEventHook?.handler = (event) {
      _handleDesktopAsyncEvent(widget.session.id, event);
    };
    _turnApplicationSession =
        widget.testTurnApplicationSession ??
        (_desktopGateway != null &&
                shouldUseRecoveryV2ForSession(widget.session)
            ? widget.turnApplicationController?.sessionFor(widget.connection)
            : null);
    final turnApplicationSession = _turnApplicationSession;
    if (turnApplicationSession != null) {
      _turnApplicationAsyncEventRegistration = turnApplicationSession
          .setAsyncEventListener(widget.session.id, _handleDesktopAsyncEvent);
      _turnApplicationSettledRegistration = turnApplicationSession
          .setTurnSettledListener(widget.session.id, _onTurnSettled);
      _turnApplicationBoundRegistration = turnApplicationSession
          .setSessionBoundListener(widget.session.id, _onSessionBound);
    }
    unawaited(_refreshProjectName());
    unawaited(_initializeChat());
    _loadVerboseMode();
    _loadChatDensity();
    chatDensitySelection.addListener(_onChatDensityChanged);
    _initVoice();
    _recoverLostImage();
    _scrollController.addListener(_onScroll);
  }

  String get _connectionIdentity =>
      '${widget.connection.baseUrl}|'
      '${widget.connection.gatewayPrefix ?? ''}|'
      '${widget.connection.desktopGatewayUrl ?? ''}';

  SlashCommandGateway? get _slashGateway => _desktopGateway;

  bool get _slashCommandsAvailable =>
      _slashGateway?.slashCommandsSupported ?? false;

  bool get _slashDropdownVisible =>
      _slashController.isOpen && _slashCommandsAvailable;

  void _onComposerChanged() {
    _composerRevision += 1;
    _slashController.updateText(_textController.text);
  }

  void _onSlashCommandChanged() {
    if (mounted) setState(() {});
  }

  void _applySlashCommand(SlashCommand command) {
    _slashController.close();
    _editComposerAsUser('${command.invocation} ');
  }

  void _editComposerAsUser(String text) {
    _textController.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
  }

  String get _storedSessionKey =>
      _desktopGateway?.storedSessionKeyFor(widget.session.id) ??
      widget.testStoredSessionKey?.call(widget.session.id) ??
      widget.session.id;

  static String? _normalisedProjectName(String? value) {
    final trimmed = value?.trim() ?? '';
    return trimmed.isEmpty ? null : trimmed;
  }

  /// Refreshes the sticky header from the same server Projects tree used by
  /// the workspace. A response that does not yet contain a newly persisted
  /// chat is inconclusive and therefore keeps the navigation-time label.
  Future<void> _refreshProjectName() async {
    final loader = widget.testProjectOverviewLoader;
    final gateway = _desktopGateway;
    if (loader == null && gateway == null) return;

    final generation = ++_projectNameRefreshGeneration;
    try {
      final overview = await (loader?.call() ?? gateway!.projects.tree());
      if (!mounted || generation != _projectNameRefreshGeneration) return;
      final candidates = <String>[];
      void addCandidate(String? value) {
        final id = value?.trim() ?? '';
        if (id.isNotEmpty && !candidates.contains(id)) candidates.add(id);
      }

      // The stored id is the canonical identity once a draft has been bound.
      addCandidate(_storedSessionId);
      addCandidate(gateway?.storedSessionKeyFor(widget.session.id));
      addCandidate(widget.testStoredSessionKey?.call(widget.session.id));
      addCandidate(widget.session.id);

      final resolution = resolveChatProjectHeader(overview, candidates);
      if (!resolution.known || resolution.projectName == _projectName) return;
      setState(() => _projectName = resolution.projectName);
    } catch (_) {
      // Project metadata is additive. Chat and recovery remain usable when an
      // older gateway lacks projects.tree or the control socket is offline.
    }
  }

  void _onSessionBound(String localSessionId, String storedSessionId) {
    if (localSessionId != widget.session.id) return;
    _storedSessionId = storedSessionId;
    unawaited(_refreshProjectName());
  }

  Future<void> _restoreSessionModelOverride() async {
    final store = await _chatModelStore;
    final override = store.read(
      connectionIdentity: _connectionIdentity,
      sessionId: widget.session.id,
    );
    if (!mounted || override == null) return;
    setState(() {
      _sessionModel = override.model;
      _sessionProvider = override.provider;
      _sessionReasoningEffort = override.reasoningEffort;
      _sessionModelOverride = true;
    });
  }

  Future<void> _loadVerboseMode() async {
    final prefs = await SharedPreferences.getInstance();
    setState(() => _verboseMode = prefs.getBool('verbose_mode') ?? false);
  }

  Future<void> _loadChatDensity() async {
    final prefs = await SharedPreferences.getInstance();
    final density = ChatDensityStore(prefs).read();
    if (!mounted || density == _chatDensity) return;
    setState(() => _chatDensity = density);
  }

  void _onChatDensityChanged() {
    final density = chatDensitySelection.value;
    if (!mounted || density == _chatDensity) return;
    setState(() => _chatDensity = density);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    chatDensitySelection.removeListener(_onChatDensityChanged);
    _projectNameRefreshGeneration += 1;
    pendingNotificationApprovals.removeListener(
      _consumePendingNotificationApproval,
    );
    ChatVisibility.visible.leave(widget.session.id);
    _clearPendingReattachResync();
    widget.testDesktopConnectionHook?.handler = null;
    widget.testDesktopAsyncEventHook?.handler = null;
    widget.testDesktopReplayTruncatedHook?.handler = null;
    _voiceComposer
      ..removeListener(_onVoiceComposerChanged)
      ..dispose();
    if (widget.testVoiceComposerAdapter == null) {
      _flutterTts.stop();
    }
    for (final timer in _notificationTimers.values) {
      timer.cancel();
    }
    final liveWorkStore = _liveWorkStore;
    if (liveWorkStore != null) {
      liveWorkStore
        ..removeListener(_onLiveWorkChanged)
        ..dispose();
      _liveWorkStore = null;
    }
    _releaseClientAfterStreamSettles();
    if (!identical(_restClient, _client)) _restClient.close();
    unawaited(
      _attachmentDraftService.removeAll(
        List<AttachmentDraft>.from(_attachmentDrafts),
      ),
    );
    final pendingPromptsListenable = _pendingPromptsListenable;
    final pendingPromptsListener = _pendingPromptsListener;
    if (pendingPromptsListenable != null && pendingPromptsListener != null) {
      pendingPromptsListenable.removeListener(pendingPromptsListener);
    }
    final desktopAsyncEventToken = _desktopAsyncEventToken;
    if (desktopAsyncEventToken != null) {
      _desktopGateway?.removeAsyncEventListener(desktopAsyncEventToken);
    }
    final desktopSessionBoundToken = _desktopSessionBoundToken;
    if (desktopSessionBoundToken != null) {
      _desktopGateway?.removeSessionBoundListener(desktopSessionBoundToken);
    }
    final desktopConnectionListenerToken = _desktopConnectionListenerToken;
    if (desktopConnectionListenerToken != null) {
      _desktopGateway?.removeConnectionListener(desktopConnectionListenerToken);
    }
    final desktopLiveTurnToken = _desktopLiveTurnToken;
    if (desktopLiveTurnToken != null) {
      _desktopGateway?.removeLiveTurnListener(desktopLiveTurnToken);
    }
    final desktopReplayTruncatedToken = _desktopReplayTruncatedToken;
    if (desktopReplayTruncatedToken != null) {
      _desktopGateway?.removeReplayTruncatedListener(
        desktopReplayTruncatedToken,
      );
    }
    // Only a client this screen built is a client this screen closes. A client
    // borrowed from the application registry stays open — with its socket, its
    // session bindings and its replay watermarks — so the turn that is still
    // running here keeps streaming, and returning to this chat re-attaches to
    // the connection instead of rebuilding it.
    if (_ownsClient) _desktopGateway?.close();
    final registration = _turnApplicationAsyncEventRegistration;
    if (registration != null) {
      _turnApplicationSession?.removeAsyncEventListener(
        widget.session.id,
        registration,
      );
    }
    final settledRegistration = _turnApplicationSettledRegistration;
    if (settledRegistration != null) {
      _turnApplicationSession?.removeTurnSettledListener(
        widget.session.id,
        settledRegistration,
      );
    }
    final boundRegistration = _turnApplicationBoundRegistration;
    if (boundRegistration != null) {
      _turnApplicationSession?.removeSessionBoundListener(
        widget.session.id,
        boundRegistration,
      );
    }
    unawaited(
      ComposerDraftStore.save(
        connectionId: widget.connection.id,
        sessionId: widget.session.id,
        text: _textController.text,
      ),
    );
    _slashController
      ..removeListener(_onSlashCommandChanged)
      ..dispose();
    _textController.dispose();
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    super.dispose();
  }

  /// Closes this screen's HTTP client — but not while a turn is streaming.
  ///
  /// Closing the client aborts the in-flight SSE request, and the API server
  /// treats a client disconnect as an agent interrupt ("SSE client
  /// disconnected" → hard interrupt): the turn and every tool call it had made
  /// were destroyed server-side, so leaving the chat mid-turn came back as a
  /// bare `Operation interrupted.` with the work gone. Detach instead — the turn
  /// finishes on the server, where the transcript is persisted anyway, and the
  /// client closes as soon as the stream settles.
  void _releaseClientAfterStreamSettles() {
    final client = _client;
    final gateway = _gateway;
    if (!gateway.isStreaming) {
      client.close();
      return;
    }
    unawaited(
      gateway
          .whenStreamSettles()
          // Backstop: a stream that never settles must not hold the client
          // open for the life of the process.
          .timeout(_detachedStreamCloseDeadline, onTimeout: () {})
          .whenComplete(client.close),
    );
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      _appInBackground = true;
      _liveWorkStore?.setForeground(false);
      // Persist the draft on the way out: a process kill must not lose it.
      unawaited(
        ComposerDraftStore.save(
          connectionId: widget.connection.id,
          sessionId: widget.session.id,
          text: _textController.text,
        ),
      );
      _pauseReattachRetry();
      if (_legacyTransportFallback && (_sending || _streaming)) {
        _legacyHistoryResyncPending = true;
      }
    } else if (state == AppLifecycleState.resumed) {
      _appInBackground = false;
      _liveWorkStore?.setForeground(true);
      // Do NOT cancel every notification here: this used to wipe pending
      // approval/input notifications that belong to another session (the
      // PromptNotifier de-duplicates by id and never reposts them). Completed
      // turn notifications may linger; a blocking prompt may not disappear.
      if (_pendingReattachResync) {
        // The transport's autonomous loop is normally enough, but an app
        // resume is also an explicit recovery signal. Force the session path
        // to restart a socket immediately after any prolonged offline period;
        // the history retry itself remains gated on the connected callback.
        // The refresh also re-reads the live-turn snapshot: a turn that
        // started (or finished) while the app was away must be picked up here.
        unawaited(_ensureDesktopSession(refresh: true));
        _requestImmediateReattachResync();
      } else if (_desktopGateway != null) {
        unawaited(_ensureDesktopSession(refresh: true));
      }
      if (_legacyTransportFallback) {
        unawaited(_resyncLegacyHistoryAfterResume());
      } else if (_turnApplicationSession != null) {
        unawaited(_recoverPendingTurn());
      }
    }
  }

  Future<void> _initializeChat() async {
    await _fetchMessages();
    if (!mounted) return;
    unawaited(_refreshContextUsage());
    // The fallback here is the desktop gateway's own legacy `prompt.submit`
    // route, not 8642: a stock gateway without durable-turn capability must
    // still be able to send. `_sendMessage` keeps the dashboard connection
    // off the 8642 REST path when no desktop client exists.
    await _recoverPendingTurn(allowLegacyFallback: true);
  }

  /// Pulls the WS breakdown snapshot into [_contextUsage].
  ///
  /// A session switch clears both usage fields first. A failed or empty
  /// fetch keeps the previous breakdown (stale beats blank mid-stream);
  /// only a parsed all-zero breakdown hides it.
  Future<void> _refreshContextUsage() async {
    if (!mounted) return;
    final sessionId = widget.session.id;
    if (_usageSessionId != sessionId) {
      setState(() {
        _usageSessionId = sessionId;
        _contextUsage = null;
        _lastTurnUsage = null;
      });
    }
    final fetcher = widget.testContextUsageFetcher;
    final Map<String, dynamic>? raw;
    try {
      raw = fetcher != null
          ? await fetcher(sessionId: sessionId)
          : await _desktopGateway?.getContextUsage(sessionId: sessionId);
    } catch (_) {
      return;
    }
    if (!mounted || widget.session.id != sessionId) return;
    if (raw == null) return;
    final SessionContext? parsed;
    try {
      parsed = SessionContext.fromBreakdown(raw);
    } catch (_) {
      return;
    }
    if (!mounted || widget.session.id != sessionId) return;
    setState(() => _contextUsage = parsed);
  }

  bool _compressing = false;

  /// A `status.update` compression edge from the gateway. Manual compression
  /// from this screen uses [_compressing]; this flag lets a compression
  /// started by another client (or an automatic one) drive the same bar.
  bool _remoteCompressing = false;

  bool get _compressionActive => _compressing || _remoteCompressing;

  bool get _canCompress =>
      !_compressionActive &&
      !_sending &&
      !_streaming &&
      !_localSubmitActive &&
      !_followLiveTurn &&
      (_desktopGateway != null || widget.testSlashExec != null);

  /// One-tap context compaction — the app's first slash command.
  ///
  /// The gateway routes `/compress` to `command.dispatch`, which compacts the
  /// live session synchronously: the reply lands once the stored transcript
  /// has been rewritten. A rotation may move the session id, so the screen
  /// re-binds and re-reads history before reporting success; the confirm
  /// dialog is the guard because the rewrite cannot be undone.
  Future<void> _confirmCompress() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        final l10n = dialogContext.l10n;
        return AlertDialog(
          title: Text(l10n.compress_context),
          content: Text(l10n.compress_confirm_message),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: Text(l10n.dismiss),
            ),
            FilledButton(
              key: const Key('compress-confirm'),
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: Text(l10n.compress_context),
            ),
          ],
        );
      },
    );
    if (confirmed != true || !mounted) return;
    await _runCompress();
  }

  Future<void> _runCompress() async {
    if (_compressing) return;
    setState(() => _compressing = true);
    try {
      final test = widget.testSlashExec;
      final String output;
      if (test != null) {
        output = await test('/compress');
      } else {
        final gateway = _desktopGateway;
        if (gateway == null) {
          throw const SlashExecFailure('Not connected');
        }
        output = await gateway.slashExec(
          sessionId: widget.session.id,
          command: '/compress',
        );
      }
      if (!mounted) return;
      // The compaction rewrites the stored transcript (and may rotate the
      // session id): re-bind, re-read, then trust the new usage numbers.
      await _ensureDesktopSession(refresh: true);
      await _fetchMessages();
      await _refreshContextUsage();
      if (!mounted) return;
      final detail = output.replaceAll(RegExp(r'\s+'), ' ').trim();
      final suffix = detail.isEmpty
          ? ''
          : ' ${detail.length <= 120 ? detail : '${detail.substring(0, 119)}…'}';
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(content: Text('${context.l10n.compress_done}$suffix')),
        );
    } catch (error) {
      if (!mounted) return;
      final message = error is SlashExecFailure
          ? error.message
          : error.toString();
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(context.l10n.compress_failed(message)),
            backgroundColor: Colors.orange,
          ),
        );
    } finally {
      if (mounted) setState(() => _compressing = false);
    }
  }

  void _onLiveWorkChanged() {
    if (mounted) setState(() {});
  }

  /// Desktop gateway connection-state transitions.
  ///
  /// A deliberate connection switch or a dropped socket detaches the WS
  /// mid-turn. The gateway no longer cancels the running turn at the
  /// orphan-reap grace (activity-staleness gate); it completes detached
  /// and the client re-resumes the stored session on the fresh socket.
  /// Say so — the bare silence read as "your reply was lost" (issue
  /// #94196's `Operation interrupted.` UX) — and remember the drop so the
  /// eventual `connected` transition actually re-binds and refetches.
  void _onDesktopConnectionChanged(DesktopConnectionState state) {
    if (!mounted) return;
    final previousState = _desktopConnectionState;
    final connectionChanged = previousState != state;
    if (connectionChanged) _slashController.invalidate();
    final lostSubmittedLegacyPrompt =
        previousState == DesktopConnectionState.connected &&
        _legacyDesktopPromptSubmitted &&
        (state == DesktopConnectionState.reconnecting ||
            state == DesktopConnectionState.disconnected);
    if (lostSubmittedLegacyPrompt) {
      final newlyPending = !_pendingReattachResync;
      _markPendingReattachResync();
      if (newlyPending) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              context
                  .l10n
                  .connection_switched_the_running_reply_continues_on_the_server_and,
            ),
            persist: false,
          ),
        );
      }
    }
    if (state != DesktopConnectionState.connected) {
      _liveWorkStore?.clear();
    }
    if (state != DesktopConnectionState.connected) _pauseReattachRetry();
    setState(() {
      _desktopConnectionState = state;
      // A compression started on the old socket cannot deliver its clear
      // edge after the transport drops; unlock the composer instead of
      // leaving it disabled forever.
      if (state != DesktopConnectionState.connected) {
        _remoteCompressing = false;
      }
    });
    if (connectionChanged && state == DesktopConnectionState.connected) {
      final reconnected = _desktopHasConnected;
      _desktopHasConnected = true;
      unawaited(_refreshProjectName());
      // Re-bind on a NEW socket only: the resume is what replays
      // `open_requests` (prompts raised while the phone was detached) and
      // refreshes the live turn snapshot. The first connect is already covered
      // by the init-time ensure, and issuing a second one there doubled every
      // resume in the reconnect tests.
      if (reconnected && _desktopGateway != null) {
        unawaited(_ensureDesktopSession(refresh: true));
      }
      _requestImmediateReattachResync();
      // A notification tap that landed before this route-local gateway was
      // ready stays pending; retry it now that the connection is back.
      _consumePendingNotificationApproval();
    }
  }

  Future<void> _ensureDesktopSession({bool refresh = false}) async {
    if (!shouldEstablishLegacyDesktopSession(
      widget.session,
      legacyTransportFallback: _legacyTransportFallback,
    )) {
      return;
    }
    final gateway = _desktopGateway;
    widget.testDesktopSessionEnsured?.call();
    widget.testDesktopEnsureSessionHook?.call(refresh);
    if (gateway == null) {
      unawaited(_refreshProjectName());
      return;
    }
    if (widget.projectWorkingDirectory?.trim().isNotEmpty == true) {
      gateway.rememberWorkingDirectory(
        widget.session.id,
        widget.projectWorkingDirectory!.trim(),
      );
    }
    var sessionEnsured = false;
    try {
      await gateway.ensureSession(
        widget.session.id,
        profile: widget.session.profile,
        workingDirectory: widget.projectWorkingDirectory,
        // A refresh re-attaches even when the session is already mapped, which
        // is what a chat entry and an app resume need: the snapshot must be the
        // current one, not the one taken when the socket came up.
        refresh: refresh,
      );
      sessionEnsured = true;
    } catch (_) {
      // The composer remains available. The next send retries with a fresh
      // single-use ticket and surfaces an actionable error if it still fails.
    }
    if (!sessionEnsured) {
      // The refresh FAILED, so the client's stored live-turn snapshot is
      // whatever the last successful resume published — possibly a turn that
      // has settled since. Entering (or refreshing) a follow from it would pin
      // this screen to a ghost turn, so the failure path stays inert and waits
      // for the next listener-published projection: a successful resume, or
      // the gateway reporting the turn's end.
      //
      // Prompts do NOT depend on that resume: replay the registry before this
      // early return, or an approval raised while the chat was closed would be
      // visible only as a notification until it timed out.
      gateway.replayServerRequestsForSession(widget.session.id);
      _onPendingPromptsChanged();
      return;
    }
    unawaited(_refreshProjectName());
    // The init-time usage read can race the session binding (it returns null
    // while `_gatewaySessionIds` is still empty). A successful resume is the
    // first moment the breakdown RPC is guaranteed addressable, so re-read it.
    unawaited(_refreshContextUsage());
    final yolo = gateway.sessionYoloFor(widget.session.id);
    if (yolo != null && mounted) {
      setState(() {
        _yoloEnabled = yolo;
        _yoloKnown = true;
      });
    }
    // The resume above may well have reported a running turn.
    // usually delivered it already; reading the stored projection here is
    // idempotent and covers the case where the snapshot predates this screen.
    final projection = gateway.liveTurnProjectionFor(widget.session.id);
    if (projection != null) _enterFollowMode(projection);
  }

  /// Opens a blocking prompt the registry still holds for this chat.
  ///
  /// This is the safety net for every path that does not deliver an event to a
  /// mounted screen: an approval raised before the chat was opened, a prompt
  /// replayed by the session watcher, or one whose dispatch lost the race with
  /// a reconnect. Without it the prompt existed only as a notification while
  /// the gateway waited for its timeout.
  void _onPendingPromptsChanged() {
    final gateway = _desktopGateway;
    if (gateway == null || !mounted) return;
    const interactive = {
      'approval.request',
      'clarify.request',
      'sudo.request',
      'secret.request',
    };
    // Read the session's events, not the routing map: identity is resolved in
    // the client (local id, runtime id, stored key), so a prompt that was
    // registered before this chat bound — or after a reconnect — still shows.
    for (final pending in gateway.pendingPromptEventsForSession(
      widget.session.id,
    )) {
      final prompt = pending.prompt;
      final event = pending.event;
      if (!interactive.contains(event.type)) continue;
      if (!_isMySession(prompt.mobileSessionId)) {
        gateway.adoptServerRequest(prompt.id, widget.session.id);
      }
      if (event.type == 'approval.request') {
        _showGatewayApproval(
          event.data,
          _responseGeneration,
          fromRegistry: true,
        );
      } else {
        _handleDesktopGatewayEvent(event, _responseGeneration);
      }
      return;
    }
  }

  Future<void> _toggleYolo() async {
    if (_yoloBusy) return;
    final next = !_yoloEnabled;
    if (next) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          key: const ValueKey('yolo-confirm'),
          title: Text(context.l10n.yolo_confirm_title),
          content: Text(context.l10n.yolo_confirm_message),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: Text(context.l10n.cancel),
            ),
            FilledButton(
              key: const ValueKey('yolo-confirm-enable'),
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: Text(context.l10n.yolo_mode),
            ),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;
    }
    final gateway = _desktopGateway;
    final testToggle = widget.testYoloToggle;
    if (gateway == null && testToggle == null) return;
    setState(() => _yoloBusy = true);
    try {
      final effective = testToggle != null
          ? await testToggle(next)
          : await gateway!.setSessionYolo(
              sessionId: widget.session.id,
              enabled: next,
            );
      if (!mounted) return;
      setState(() {
        _yoloEnabled = effective;
        _yoloKnown = true;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            effective ? context.l10n.yolo_enabled : context.l10n.yolo_disabled,
          ),
        ),
      );
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(context.l10n.failed(error.toString()))),
      );
    } finally {
      if (mounted) setState(() => _yoloBusy = false);
    }
  }

  /// A live-turn update from the shared connection: the projection of this
  /// chat's running turn, or null when the gateway reports none.
  void _onDesktopLiveTurn(
    String mobileSessionId,
    LiveTurnProjection? projection,
  ) {
    if (!mounted || !_isMySession(mobileSessionId)) return;
    if (projection == null || !projection.isLive) {
      // The turn settled (or vanished) while this client was only observing:
      // hand the transcript back to the stored rows.
      _exitFollowMode();
      return;
    }
    _enterFollowMode(projection);
  }

  /// A stream frame arrived for a turn this screen neither submitted nor
  /// follows: someone else started (or resumed) a turn under this chat.
  ///
  /// The frame itself is not rendered — only a resume answer may rebuild a
  /// turn (see [_enterFollowMode]) — but it is the signal that a fresh resume
  /// is one request away, and that answer walks the normal follow entry. The
  /// gateway fans a session's frames out to every attached client, so what an
  /// idle screen is missing is not transport but the snapshot that says which
  /// turn these frames belong to.
  ///
  /// One request is in flight at a time: a running turn's frames arrive in a
  /// burst, and every frame after the first would ask the same question.
  void _requestExternalTurnFollow() {
    if (_externalFollowAttachPending) return;
    _externalFollowAttachPending = true;
    unawaited(
      _ensureDesktopSession(refresh: true).whenComplete(() {
        _externalFollowAttachPending = false;
      }),
    );
  }

  /// A replay window this chat was catching up on was truncated by the
  /// gateway's ring.
  ///
  /// The frames the window would have delivered are gone — the retained tail
  /// has a hole — and nothing else will ever repair it, so the only backfill is
  /// a history re-read. [_fetchMessages] is that read, and its reconcile keeps a
  /// followed turn on top of the rows that land (see
  /// [_reconcileFollowAfterTranscriptReplace]), so a hole that opens while this
  /// screen is following a running turn does not cost it the bubble it shows.
  ///
  /// Only this chat's own report is acted on: the shared connection carries
  /// every session, and another chat's hole is another chat's refetch.
  void _onDesktopReplayTruncated(String mobileSessionId) {
    if (!mounted || !_isMySession(mobileSessionId)) return;
    unawaited(_fetchMessages());
  }

  /// Rebuilds the running turn from a resume snapshot and follows it.
  ///
  /// Follow mode is a RECONSTRUCTION of a turn this screen did not submit: a
  /// partial reply, its prompt and a state that says the gateway is still
  /// working. It is deliberately idempotent — the same snapshot must not paint
  /// the turn twice — and it never touches a locally pending reply, whose
  /// bubbles belong to the submit that started it.
  ///
  /// Phase 4 streams the deltas into the row projected here; this phase
  /// rebuilds it once and leaves the follow/watch/exit state machine behind.
  void _enterFollowMode(LiveTurnProjection projection) {
    if (!mounted) return;
    if (!projection.isLive) {
      _exitFollowMode();
      return;
    }
    // Re-entry must not re-arm the sticky end-follow: the choice the user
    // has made in this follow outlives a snapshot refresh.
    final wasFollowing = _followLiveTurn;
    final assistant = _lastAssistantMessage();
    final localPending =
        assistant != null &&
        assistant['_gateway_pending_response'] == true &&
        assistant['_follow_projection'] != true;
    final userText = projection.user.trim();
    // A re-projection of the SAME snapshot (the history-replace path) must
    // keep what has already streamed — the authority's snapshot carries no
    // assistant text, and a stale one is shorter than the deltas. A NEW
    // snapshot (a later resume, or a new turn after a missed terminal frame)
    // brings its own text and replaces the buffer.
    final replaying = identical(projection, _followProjectionSource);
    final assistantText = replaying && _followStreamedText.isNotEmpty
        ? _followStreamedText
        : projection.assistant;
    setState(() {
      _followLiveTurn = true;
      _streaming = true;
      _sending = true;
      final followStatus = GatewayTurnStatus(
        kind: 'recovery',
        text: context.l10n.live_turn_following,
      );
      _followLiveTurnStatus = followStatus;
      _gatewayTurnStatus = followStatus;
      if (localPending) return;
      // Recorded so a later history response can put this reconstruction back
      // (see [_reapplyFollowedProjection]). A locally pending reply is never
      // recorded: it owns its bubbles, and it is not a followed turn.
      _followProjectionSource = projection;
      _followStreamedText = assistantText;
      final lastUser = _messages.lastWhere(
        (message) => message['role'] == 'user',
        orElse: () => const <String, dynamic>{},
      );
      if (userText.isNotEmpty &&
          (lastUser['content']?.toString() ?? '').trim() != userText) {
        _messages.add({
          'role': 'user',
          'content': userText,
          'timestamp': _messageTimestampNow(),
        });
      }
      _messages.removeWhere((message) => message['_follow_projection'] == true);
      _messages.add({
        'role': 'assistant',
        'content': assistantText,
        'timestamp': _messageTimestampNow(),
        '_gateway_pending_response': true,
        '_follow_projection': true,
      });
    });
    if (!wasFollowing) {
      // A follow is a streaming period like a local submit's: arm the sticky
      // end-follow so the streamed growth keeps the newest row in view, and
      // so a manual scroll away (and back) can re-arm it.
      _scrollCoordinator.beginStreaming(isNearEnd: _isNearEnd());
    }
    // A resume snapshot without an inflight prompt (the authority's shape)
    // gives the follow no user row; the prompt is already committed, so one
    // history read puts it on screen. Skip it on a re-projection of the same
    // snapshot (that path already is a history replace), while the initial
    // hydration is still in flight, and for a local submit.
    if (!replaying && userText.isEmpty && !localPending) {
      _scheduleFollowPromptRefetch();
    }
    _scheduleStreamingFollow();
  }

  /// Reads the transcript once so a followed turn's prompt reaches the screen
  /// (the authority's resume snapshot carries no `inflight` prompt). Skipped
  /// while another history read is in flight or a reattach resync owns the
  /// fetch; those paths retry through [_retryFollowPromptRefetch].
  void _scheduleFollowPromptRefetch() {
    if (!_followLiveTurn || _localSubmitActive) return;
    if (_loading || _pendingReattachResync) {
      _followPromptRefetchPending = true;
      return;
    }
    _followPromptRefetchPending = false;
    unawaited(_fetchMessages());
  }

  /// Runs the deferred follow prompt read once its blocker cleared.
  void _retryFollowPromptRefetch() {
    if (!_followPromptRefetchPending) return;
    if (!_followLiveTurn) {
      _followPromptRefetchPending = false;
      return;
    }
    if (_loading || _pendingReattachResync) return;
    _followPromptRefetchPending = false;
    unawaited(_fetchMessages());
  }

  /// Leaves follow mode: there is no running turn to follow any more.
  ///
  /// The projected rows go with it — they were a reconstruction, and the
  /// committed transcript now owns that reply — so the history is refetched and
  /// the real rows take their place.
  void _exitFollowMode() {
    if (!_followLiveTurn) return;
    setState(() {
      _followLiveTurn = false;
      // The snapshot goes with the follow: it describes a turn the gateway has
      // stopped reporting.
      _followProjectionSource = null;
      _followStreamedText = '';
      _streaming = false;
      _sending = false;
      if (identical(_gatewayTurnStatus, _followLiveTurnStatus)) {
        _gatewayTurnStatus = null;
      }
      _followLiveTurnStatus = null;
      // The watermark describes the turn being left; the next follow starts
      // from a clean slate.
      _followStreamSeq.clear();
      _messages.removeWhere((message) => message['_follow_projection'] == true);
    });
    // The streaming period is over: hand the sticky end-follow the same
    // completion a local submit's gets — jump to the end when the user was
    // following it, leave the position alone when they were reading.
    _scheduleScrollTarget(_scrollCoordinator.endStreaming());
    unawaited(_fetchMessages());
  }

  /// A reclaimed session has no further terminal frame. Clear the composer's
  /// local submit state, then resume-only rebind: `_ensureDesktopSession`
  /// passes `refresh: true`, which never creates a session.
  void _handleGatewaySessionReclaimed(StreamEvent event) {
    if (!mounted) return;
    final wasFollowing = _followLiveTurn;
    if (wasFollowing) {
      // `_exitFollowMode` already refetches the transcript.
      _exitFollowMode();
    } else {
      setState(() {
        _sending = false;
        _streaming = false;
        _localSubmitActive = false;
        _gatewayTurnStatus = null;
      });
      unawaited(_fetchMessages());
    }
    unawaited(_ensureDesktopSession(refresh: true));
    final messenger = ScaffoldMessenger.of(context);
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(
      SnackBar(content: Text(context.l10n.session_reclaimed_notice)),
    );
  }

  /// Re-applies the followed turn on top of a transcript that just arrived.
  ///
  /// A history response is authoritative for the COMMITTED rows only: it knows
  /// nothing about the turn this screen is following, so assigning it to
  /// [_messages] drops the reconstructed bubbles and leaves the follow state —
  /// status bar and all — pointing at nothing. Replaying the snapshot rebuilds
  /// them against the rows that just landed, idempotently: [_enterFollowMode]
  /// replaces the projection row and dedupes the prompt instead of appending.
  ///
  /// Called OUTSIDE a `setState` callback on purpose: [_enterFollowMode] has
  /// its own.
  void _reapplyFollowedProjection() {
    if (!_followLiveTurn) return;
    final projection = _followProjectionSource;
    if (projection == null) return;
    _enterFollowMode(projection);
  }

  /// Keeps the follow state and the transcript consistent when a response
  /// replaced [_messages] wholesale.
  ///
  /// The rule for every such replacement — the history page, the deferred
  /// hydration, the reattach resync — is the one the follow was entered with:
  /// a history response is authoritative for the COMMITTED rows only, so it
  /// knows nothing about the turn on screen, and assigning it drops the
  /// projection row while leaving the follow state (status bar, stop button)
  /// pointing at nothing.
  ///
  /// - the snapshot is still known: replay it on top of the fresh rows,
  ///   idempotently (see [_reapplyFollowedProjection]);
  /// - a locally pending reply owns its bubbles: leave them to their submit;
  /// - neither: the replacement is all there is, and the follow goes with it —
  ///   never a status bar over a row that no longer exists.
  ///
  /// Called OUTSIDE a `setState` callback on purpose: both branches have their
  /// own.
  void _reconcileFollowAfterTranscriptReplace() {
    if (!_followLiveTurn) return;
    if (_followProjectionSource != null) {
      _reapplyFollowedProjection();
      return;
    }
    final assistant = _lastAssistantMessage();
    final localPending =
        assistant != null &&
        assistant['_gateway_pending_response'] == true &&
        assistant['_follow_projection'] != true;
    if (localPending) return;
    _exitFollowMode();
  }

  void _editAndResend(String text) {
    _textController
      ..text = text
      ..selection = TextSelection.collapsed(offset: text.length);
    FocusScope.of(context).nextFocus();
  }

  Future<void> _retryPrompt(String text) async {
    if (_sending ||
        _streaming ||
        _pendingReattachResync ||
        text.trim().isEmpty) {
      return;
    }
    _editAndResend(text);
    await _sendMessage();
  }

  Future<void> _exportConversation() async {
    final buffer = StringBuffer('# ${widget.session.title}\n\n');
    for (final message in _messages) {
      final content = chatDisplayTextForRow(message)?.trim() ?? '';
      if (content.isEmpty) continue;
      final role = message['role']?.toString();
      buffer
        ..writeln(
          role == 'user'
              ? context.l10n.you_heading
              : context.l10n.hermes_heading,
        )
        ..writeln()
        ..writeln(content)
        ..writeln();
    }
    await SharePlus.instance.share(
      ShareParams(
        subject: widget.session.title,
        text: buffer.toString().trim(),
      ),
    );
  }

  Future<void> _initVoice({bool requestSpeechPermission = false}) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final voiceName = prefs.getString('voice_name');
      final voiceLocale = prefs.getString('voice_locale');

      if (widget.testVoiceComposerAdapter == null) {
        if (voiceName != null && voiceName.isNotEmpty) {
          if (voiceName == voiceLocale) {
            await _flutterTts.setLanguage(voiceName);
          } else {
            await _flutterTts.setVoice({
              'name': voiceName,
              'locale': voiceLocale ?? '',
            });
          }
          _sttLocaleId = voiceLocale?.replaceAll('-', '_');
        } else {
          _sttLocaleId = null;
        }
        await _flutterTts.setSpeechRate(0.48);
        await _flutterTts.setVolume(1.0);
        await _flutterTts.setPitch(1.0);
      } else {
        _sttLocaleId = voiceLocale?.replaceAll('-', '_');
      }

      await _voiceComposer.initialize(
        requestPermission: requestSpeechPermission,
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _voiceStatus = context.l10n.voice_setup_failed(e));
    }
  }

  Future<void> _startVoiceInput() async {
    if (_streaming ||
        _sending ||
        _transcriptLoadBlocksComposer ||
        _pendingReattachResync) {
      return;
    }
    if (widget.testVoiceComposerAdapter == null) {
      await _flutterTts.stop();
    }
    if (!mounted) return;
    final started = await _voiceComposer.start(localeId: _sttLocaleId);
    if (!started && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            _voiceComposer.status ??
                _voiceStatus ??
                context.l10n.speech_recognition_is_unavailable,
          ),
        ),
      );
    }
  }

  void _onVoiceComposerChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _speakAssistantText(String text) async {
    if (!_voiceReplyEnabled) return;
    await _readAssistantText(text);
  }

  Future<void> _readAssistantText(String text, {bool announce = false}) async {
    final spokenText = text.trim();
    if (spokenText.isEmpty) return;
    final languageCode = Localizations.localeOf(context).languageCode;
    if (announce && mounted) {
      final messenger = ScaffoldMessenger.of(context);
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(context.l10n.reading_response_aloud),
            duration: Duration(seconds: 2),
          ),
        );
    }
    try {
      await _flutterTts.stop();
      final prefs = await SharedPreferences.getInstance();
      await TtsVoiceConfig.apply(
        _flutterTts,
        prefs,
        appLanguageCode: languageCode,
      );
      await _flutterTts.speak(spokenText);
    } catch (_) {
      if (!announce || !mounted) return;
      final messenger = ScaffoldMessenger.of(context);
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(
              context.l10n.read_aloud_is_unavailable_on_this_device,
            ),
            duration: Duration(seconds: 3),
          ),
        );
    }
  }

  void _onTurnSettled(GatewayTurnRecoveryState state) {
    // Completion notifications are app-wide now (TurnCompletionNotifier
    // consumes terminal fan-out frames). This listener stays only because the
    // turn-recovery registry expects one; it must not post a second card.
  }

  /// Gateway notices mirror the desktop split: credit state changes are the
  /// only native notice class (credits.depleted / credits.restored); every
  /// other notice posts as a plugin notice while the app is away.
  void _notifyGatewayNotice(GatewayNotification notification) {
    if (!_appInBackground) return;
    final isCredits =
        notification.key == 'credits.depleted' ||
        notification.key == 'credits.restored';
    unawaited(
      _turnNotifications.showKind(
        kind: isCredits
            ? HermesNotificationKind.credits
            : HermesNotificationKind.plugin,
        title: isCredits
            ? context.l10n.credit_notifications
            : context.l10n.plugin_notifications,
        body: notification.text,
        eventId: notification.key,
        sessionId: widget.session.id,
        connectionId: widget.connection.id,
        payload: jsonEncode({
          'sessionId': widget.session.id,
          'connectionId': widget.connection.id,
        }),
      ),
    );
  }

  /// Background task completions arrive as GatewayNotice insights; mirror them
  /// to a native notification while the app is away.
  ///
  /// Review summaries keep their card in the transcript and do NOT post: the
  /// background review runs on its own cadence, so mirroring it turned a
  /// laptop-side review into a stream of phone notifications.
  void _notifyBackgroundNotice(GatewayNotice notice) {
    if (!_appInBackground) return;
    if (notice.kind != GatewayNoticeKind.background) return;
    unawaited(
      _turnNotifications.showKind(
        kind: HermesNotificationKind.backgroundDone,
        title: context.l10n.background_task_completed,
        body: notice.text,
        eventId: notice.identity,
        sessionId: widget.session.id,
        connectionId: widget.connection.id,
        payload: jsonEncode({
          'sessionId': widget.session.id,
          'connectionId': widget.connection.id,
        }),
      ),
    );
  }

  void _onScroll() {
    if (!_scrollController.hasClients) return;
    _syncEndAffordance(_scrollController.position);
  }

  int get _durableMessageCount =>
      _messages.where((message) => message['id'] is int).length;

  bool get _canLoadOlder =>
      !_loadingOlderHistory &&
      !_noMoreHistory &&
      !_loading &&
      _durableMessageCount >= _historyPageSize;

  /// Prepends one older REST page. The transcript is bounded, so a user who
  /// scrolls to the first loaded row gets an explicit Load more control instead
  /// of silently assuming the session started there.
  Future<void> _loadOlderHistory() async {
    if (!_canLoadOlder) return;
    final offset = _durableMessageCount;
    final oldPixels = _scrollController.hasClients
        ? _scrollController.position.pixels
        : null;
    final oldMaxExtent = _scrollController.hasClients
        ? _scrollController.position.maxScrollExtent
        : null;
    setState(() => _loadingOlderHistory = true);
    try {
      final page = await _restClient.getMessages(
        widget.session.id,
        limit: _historyPageSize,
        offset: offset,
        latest: true,
        includeCompacted: true,
        profile: widget.session.profile,
      );
      if (!mounted) return;
      if (page.isEmpty) {
        setState(() {
          _loadingOlderHistory = false;
          _noMoreHistory = true;
        });
        return;
      }
      final merged = mergeChatHistoryRows(page, _messages);
      setState(() {
        _messages = merged;
        _loadingOlderHistory = false;
        _noMoreHistory = page.length < _historyPageSize;
      });
      if (oldPixels != null && oldMaxExtent != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || !_scrollController.hasClients) return;
          final delta =
              _scrollController.position.maxScrollExtent - oldMaxExtent;
          if (delta > 0) {
            _scrollController.jumpTo(oldPixels + delta);
          }
          _syncEndAffordance(_scrollController.position);
        });
      }
    } catch (error) {
      if (!mounted) return;
      setState(() => _loadingOlderHistory = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('$error')),
      );
    }
  }

  bool _isNearEnd([ScrollMetrics? metrics]) {
    if (metrics == null && !_scrollController.hasClients) return true;
    final current = metrics ?? _scrollController.position;
    return _scrollCoordinator.isNearEnd(
      pixels: current.pixels,
      maxScrollExtent: current.maxScrollExtent,
    );
  }

  void _syncEndAffordance(
    ScrollMetrics metrics, {
    bool clearUnreadAtEnd = true,
  }) {
    final changed = _endAffordanceController.updatePosition(
      pixels: metrics.pixels,
      maxScrollExtent: metrics.maxScrollExtent,
      clearUnreadAtEnd: clearUnreadAtEnd,
    );
    if (changed && mounted) setState(() {});
  }

  void _registerMaterializedAssistantMessage() {
    _endAffordanceController.registerMaterializedMessage(
      willFollow: _scrollCoordinator.shouldFollowStreaming,
    );
  }

  bool _handleScrollNotification(ScrollNotification notification) {
    final isDirectUserScroll =
        (notification is ScrollUpdateNotification &&
            notification.dragDetails != null) ||
        (notification is OverscrollNotification &&
            notification.dragDetails != null);
    if (isDirectUserScroll) {
      _scrollCoordinator.updateFromUserScroll(
        isNearEnd: _isNearEnd(notification.metrics),
      );
    }
    return false;
  }

  void _applyScrollTarget(ChatScrollTarget target) {
    if (!_scrollController.hasClients) return;
    final maxExtent = _scrollController.position.maxScrollExtent;
    _scrollController.jumpTo(maxExtent);
    _syncEndAffordance(_scrollController.position);
  }

  void _goToEnd() {
    _applyScrollTarget(const ChatScrollTarget.end());
    // A lazy list estimates its extent from the rows it has built. Jumping to
    // that estimate builds the last row, whose real height (quick actions and
    // bubbles) can exceed it — leaving the button a few pixels short. Settle
    // on the new extent once the frame has laid out.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollController.hasClients) return;
      final extent = _scrollController.position.maxScrollExtent;
      if (_scrollController.position.pixels < extent) {
        _scrollController.jumpTo(extent);
        _syncEndAffordance(_scrollController.position);
      }
    });
  }

  void _scheduleScrollTarget(ChatScrollTarget? target) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (target != null) {
        _applyScrollTarget(target);
      } else if (_scrollController.hasClients) {
        _syncEndAffordance(_scrollController.position, clearUnreadAtEnd: false);
      }
    });
  }

  void _releaseTranscriptPointer() {
    if (!_transcriptPointerDown) return;
    _transcriptPointerDown = false;
    // Catch up with everything that streamed while the finger was down.
    _scheduleStreamingFollow();
  }

  void _scheduleStreamingFollow() {
    if (_streamFollowScheduled) return;
    _streamFollowScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _streamFollowScheduled = false;
      if (!mounted) return;
      if (_transcriptPointerDown) {
        if (_scrollController.hasClients) {
          _syncEndAffordance(
            _scrollController.position,
            clearUnreadAtEnd: false,
          );
        }
        return;
      }
      final target = _scrollCoordinator.streamingContentChanged();
      if (target != null) {
        _applyScrollTarget(target);
      } else if (_scrollController.hasClients) {
        _syncEndAffordance(_scrollController.position, clearUnreadAtEnd: false);
      }
    });
  }

  void _scheduleHistoryPositionRestore({
    required double? offset,
    required bool wasNearEnd,
  }) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollController.hasClients) return;
      final maxExtent = _scrollController.position.maxScrollExtent;
      final target = wasNearEnd
          ? maxExtent
          : (offset ?? 0).clamp(0.0, maxExtent).toDouble();
      _scrollController.jumpTo(target);
      _syncEndAffordance(_scrollController.position);
    });
  }

  void _scheduleInitialEndAlignment() {
    if (_scrollCoordinator.consumeInitialEndAlignment() == null) {
      _scheduleScrollTarget(null);
      return;
    }
    _initialEndFramesRemaining = _initialEndFrameBudget;
    _initialEndStableFrames = 0;
    _initialEndLastExtent = null;
    _scheduleNextInitialEndFrame();
  }

  void _scheduleNextInitialEndFrame() {
    if (_initialEndFrameScheduled || _initialEndFramesRemaining <= 0) return;
    _initialEndFrameScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _initialEndFrameScheduled = false;
      if (!mounted || _initialEndFramesRemaining <= 0) return;
      _initialEndFramesRemaining -= 1;

      if (!_scrollController.hasClients) {
        _scheduleNextInitialEndFrame();
        return;
      }

      final extent = _scrollController.position.maxScrollExtent;
      final previousExtent = _initialEndLastExtent;
      final extentIsStable =
          previousExtent != null &&
          (extent - previousExtent).abs() <= _stableExtentTolerance;
      _applyScrollTarget(const ChatScrollTarget.end());
      _initialEndStableFrames = extentIsStable
          ? _initialEndStableFrames + 1
          : 0;
      _initialEndLastExtent = extent;

      if (_initialEndStableFrames >= _requiredStableEndFrames ||
          _initialEndFramesRemaining <= 0) {
        return;
      }
      _scheduleNextInitialEndFrame();
    });
  }

  Future<void> _fetchMessages({String? sessionId}) async {
    if (_pendingReattachResync && sessionId == null) return;
    final fetchSerial = ++_historyFetchSerial;
    final responseGeneration = _responseGeneration;
    final hadTranscript = _messages.isNotEmpty;
    final oldOffset = _scrollController.hasClients
        ? _scrollController.position.pixels
        : null;
    final wasNearEnd = oldOffset == null || _isNearEnd();
    setState(() {
      // Keep an existing transcript mounted while refreshing. Replacing it with
      // a spinner detaches the ScrollController and drops the reader back to
      // offset 0 when the list comes back.
      if (!hadTranscript) _loading = true;
      _error = null;
    });

    try {
      final messages = await _getRecentMessages(sessionId ?? widget.session.id);
      if (!mounted) return;
      // A later read already replaced the transcript: this response is stale.
      if (fetchSerial < _historyAppliedSerial) return;
      _historyAppliedSerial = fetchSerial;
      // A remote turn can start while history is still hydrating. Its local
      // optimistic messages and stream are newer than this response, so never
      // replace them with a stale transcript page.
      if (responseGeneration != _responseGeneration) {
        setState(() => _loading = false);
        _deferHistoryRefresh();
        return;
      }
      _extractToolMessages(messages);
      final completedPendingReattach =
          _pendingReattachResync &&
          _hasTerminalAssistantAfterWatermark(messages);
      setState(() {
        _messages = messages;
        _noMoreHistory =
            messages.where((message) => message['id'] is int).length <
            _historyPageSize;
        _loadingOlderHistory = false;
        // Server history is now authoritative; a submit catch that starts
        // after this point must not clobber it with composer-restore.
        _historyGeneration++;
        _loading = false;
      });
      // The response replaced the transcript; the turn being followed is not
      // part of it and goes back on top of the fresh rows.
      _reconcileFollowAfterTranscriptReplace();
      if (hadTranscript) {
        _scheduleHistoryPositionRestore(
          offset: oldOffset,
          wasNearEnd: wasNearEnd,
        );
      } else {
        _scheduleInitialEndAlignment();
      }
      if (completedPendingReattach) _clearPendingReattachResync();
    } catch (e) {
      if (!mounted) return;
      if (responseGeneration != _responseGeneration) {
        setState(() => _loading = false);
        _deferHistoryRefresh();
        return;
      }
      final errStr = e.toString();
      if (errStr.contains('404') || errStr.contains('not found')) {
        if (_pendingReattachResync) {
          setState(() => _loading = false);
          return;
        }
        setState(() {
          _messages = [];
          _historyGeneration++;
          _loading = false;
        });
        // An emptied transcript is still not the followed turn's owner.
        _reconcileFollowAfterTranscriptReplace();
        _scheduleInitialEndAlignment();
        return;
      }
      setState(() {
        _error = errStr;
        _loading = false;
      });
    }
    // A read that blocked the follow's prompt fetch has settled: try it now.
    _retryFollowPromptRefetch();
  }

  Future<List<Map<String, dynamic>>> _getRecentMessages(String sessionId) {
    final profile = widget.session.profile;
    return loadRecentChatHistory(
      loadPage: (offset) => _restClient.getMessages(
        sessionId,
        limit: _historyPageSize,
        offset: offset,
        latest: true,
        includeCompacted: true,
        profile: profile,
      ),
    );
  }

  /// A remote turn may start while the initial bounded transcript request is
  /// still in flight. Its stale response must not overwrite optimistic or
  /// streamed messages, but dropping it permanently would leave the existing
  /// transcript blank. Refresh once the turn is idle, using the authoritative
  /// post-turn page instead.
  void _deferHistoryRefresh() {
    _deferredHistoryRefreshPending = true;
    unawaited(_refreshDeferredHistoryIfIdle());
  }

  Future<void> _refreshDeferredHistoryIfIdle() async {
    if (!mounted ||
        !_deferredHistoryRefreshPending ||
        _deferredHistoryRefreshing ||
        _sending ||
        _streaming ||
        _stopResponseInFlight ||
        _pendingReattachResync) {
      return;
    }
    _deferredHistoryRefreshPending = false;
    _deferredHistoryRefreshing = true;
    final responseGeneration = _responseGeneration;
    var retryAfterSettlement = false;
    try {
      final messages = await _getRecentMessages(_storedSessionKey);
      if (!mounted) return;
      if (responseGeneration != _responseGeneration ||
          _sending ||
          _streaming ||
          _stopResponseInFlight ||
          _pendingReattachResync) {
        _deferredHistoryRefreshPending = true;
        retryAfterSettlement = true;
        return;
      }
      _extractToolMessages(messages);
      final hadTranscript = _messages.isNotEmpty;
      final oldOffset = _scrollController.hasClients
          ? _scrollController.position.pixels
          : null;
      final wasNearEnd = oldOffset == null || _isNearEnd();
      setState(() {
        _messages = messages;
        _historyGeneration += 1;
        _error = null;
      });
      _reconcileFollowAfterTranscriptReplace();
      if (hadTranscript) {
        _scheduleHistoryPositionRestore(
          offset: oldOffset,
          wasNearEnd: wasNearEnd,
        );
      } else {
        _scheduleInitialEndAlignment();
      }
    } catch (_) {
      // Keep the refresh pending. A later terminal/rollback transition can
      // retry without turning background hydration into a composer blocker.
      _deferredHistoryRefreshPending = true;
    } finally {
      _deferredHistoryRefreshing = false;
      if (retryAfterSettlement &&
          mounted &&
          !_sending &&
          !_streaming &&
          !_stopResponseInFlight &&
          !_pendingReattachResync) {
        unawaited(_refreshDeferredHistoryIfIdle());
      }
    }
  }

  /// Reattach resync: the socket came back after a mid-turn drop. Re-bind
  /// the session on the fresh socket (single-flights with the client's own
  /// reconnect rebind) and refetch history so a reply that completed
  /// server-side while the socket was down lands in the transcript.
  ///
  /// Two production-ordering facts shape this:
  /// - WsClient rejects every pending RPC the instant the socket closes,
  ///   so the submit catch fires BEFORE the reconnect — the composer may
  ///   already be restored and the optimistic turn stripped by the time
  ///   this runs. The detached server turn may also still be settling, so
  ///   a single immediate fetch can read history that lacks the reply.
  ///   Retry with capped exponential backoff until authoritative terminal
  ///   evidence lands; there is no attempt-count deadline.
  /// - The watermark is NOT a list index, length, or assistant count: stock
  ///   `prompt.submit` persists the user row SYNCHRONOUSLY before the
  ///   model worker starts, so the first refetch after the optimistic turn
  ///   was stripped can grow by exactly one — the user row alone. Waiting
  ///   on length would then end the resync while the assistant reply is
  ///   still detached and in flight, with no listener or retry left to
  ///   ever surface it. The endpoint also returns a capped latest-history
  ///   window, whose length and role counts can remain constant as old rows
  ///   roll off. The authoritative signal is therefore a terminal assistant
  ///   row (role assistant/agent, no tool_calls) with a durable numeric row
  ///   ID beyond the highest ID present before the drop.
  /// - Retry timers pause while disconnected or backgrounded and resume
  ///   immediately on reconnect/resume. Delay is capped at 30 seconds, but
  ///   the recovery itself remains pending until terminal evidence arrives.
  /// - A newly created stock session lives in the DB under the gateway-
  ///   minted STORED key, not the mobile session id (the mobile id never
  ///   survives into gateway-side lookups). Fetching by `widget.session.id`
  ///   404s and would wipe the transcript, so the refetch targets
  ///   `storedSessionKeyFor()` after the rebind, falling back to the
  ///   mobile id only when no stored binding exists.
  /// - A 404 here NEVER clears the transcript: it means the stored row
  ///   isn't readable yet (turn still settling), not that the chat is
  ///   empty. Only a successful fetch replaces `_messages`.
  static int? _messageRowId(Map<String, dynamic> message) {
    final raw = message['id'];
    if (raw is int) return raw;
    if (raw is num && raw.isFinite && raw == raw.truncate()) {
      return raw.toInt();
    }
    return int.tryParse(raw?.toString() ?? '');
  }

  static int _highestMessageRowId(Iterable<Map<String, dynamic>> messages) {
    var highest = 0;
    for (final message in messages) {
      final id = _messageRowId(message);
      if (id != null && id > highest) highest = id;
    }
    return highest;
  }

  static bool _isTerminalAssistant(Map<String, dynamic> message) {
    final role = message['role'];
    if (role != 'assistant' && role != 'agent') return false;
    final toolCalls = message['tool_calls'];
    return toolCalls is! List || toolCalls.isEmpty;
  }

  static int _legacyTerminalCount(
    Iterable<Map<String, dynamic>> messages,
  ) => messages.where((message) {
    if (_messageRowId(message) != null || !_isTerminalAssistant(message)) {
      return false;
    }
    // Exclude the local optimistic assistant placeholder captured at detach.
    return message['content']?.toString().isNotEmpty ?? false;
  }).length;

  bool _hasTerminalAssistantAfterWatermark(
    Iterable<Map<String, dynamic>> messages,
  ) {
    var legacyTerminalCount = 0;
    for (final message in messages) {
      if (!_isTerminalAssistant(message)) continue;
      final id = _messageRowId(message);
      if (id != null) {
        if (id > _reattachMessageIdWatermark) return true;
      } else if (message['content']?.toString().isNotEmpty ?? false) {
        legacyTerminalCount += 1;
      }
    }
    // Conservative fallback for legacy gateways that omit durable row IDs.
    // It may retry longer under capped-window rollover, but never accepts an
    // old terminal row or a tool-call intermediate as fresh completion.
    return legacyTerminalCount > _reattachLegacyTerminalWatermark;
  }

  void _markPendingReattachResync() {
    if (_pendingReattachResync) return;
    _reattachRetryTimer?.cancel();
    _reattachRetryTimer = null;
    _pendingReattachResync = true;
    _reattachGeneration += 1;
    _reattachMessageIdWatermark = _highestMessageRowId(_messages);
    _reattachLegacyTerminalWatermark = _legacyTerminalCount(_messages);
    _reattachRetryAttempt = 0;
    _reattachImmediateRetryRequested = false;
  }

  void _pauseReattachRetry() {
    _reattachRetryTimer?.cancel();
    _reattachRetryTimer = null;
    _reattachImmediateRetryRequested = false;
  }

  void _clearPendingReattachResync() {
    _pauseReattachRetry();
    _pendingReattachResync = false;
    _legacyDesktopPromptSubmitted = false;
    _reattachMessageIdWatermark = 0;
    _reattachLegacyTerminalWatermark = 0;
    _reattachRetryAttempt = 0;
    _reattachGeneration += 1;
    _retryFollowPromptRefetch();
  }

  bool get _canRunReattachResync =>
      mounted &&
      _pendingReattachResync &&
      !_appInBackground &&
      _desktopConnectionState == DesktopConnectionState.connected;

  Duration _nextReattachRetryDelay() {
    var milliseconds = _reattachRetryBaseDelay.inMilliseconds;
    for (var i = 0; i < _reattachRetryAttempt; i += 1) {
      milliseconds *= 2;
      if (milliseconds >= _reattachRetryMaxDelay.inMilliseconds) {
        milliseconds = _reattachRetryMaxDelay.inMilliseconds;
        break;
      }
    }
    _reattachRetryAttempt += 1;
    return Duration(milliseconds: milliseconds);
  }

  void _scheduleReattachRetry(int generation) {
    if (!_canRunReattachResync || generation != _reattachGeneration) return;
    _reattachRetryTimer?.cancel();
    _reattachRetryTimer = Timer(_nextReattachRetryDelay(), () {
      _reattachRetryTimer = null;
      if (generation != _reattachGeneration) return;
      _requestImmediateReattachResync();
    });
  }

  void _requestImmediateReattachResync() {
    if (!_canRunReattachResync) return;
    _reattachRetryTimer?.cancel();
    _reattachRetryTimer = null;
    if (_reattachResyncing) {
      _reattachImmediateRetryRequested = true;
      return;
    }
    unawaited(_resyncAfterReattach(_reattachGeneration));
  }

  Future<void> _resyncAfterReattach(int generation) async {
    if (_reattachResyncing ||
        !_canRunReattachResync ||
        generation != _reattachGeneration) {
      return;
    }
    _reattachResyncing = true;
    _reattachImmediateRetryRequested = false;
    try {
      await _ensureDesktopSession();
      if (!_canRunReattachResync || generation != _reattachGeneration) return;
      final messages = await _getRecentMessages(_storedSessionKey);
      if (!_canRunReattachResync || generation != _reattachGeneration) return;
      _extractToolMessages(messages);
      final completed = _hasTerminalAssistantAfterWatermark(messages);
      setState(() {
        _messages = messages;
        _historyGeneration += 1;
        _loading = false;
        _error = null;
      });
      _reconcileFollowAfterTranscriptReplace();
      _scheduleInitialEndAlignment();
      if (completed) _clearPendingReattachResync();
    } catch (_) {
      // A temporary 404 or transport failure is not an empty transcript and
      // not terminal turn evidence. Keep the current UI and retry later.
      if (mounted && generation == _reattachGeneration) {
        setState(() => _loading = false);
      }
    } finally {
      _reattachResyncing = false;
      if (_canRunReattachResync) {
        // A terminal event can clear generation A while its history request is
        // still in flight, then a later turn can create generation B. Hand the
        // single-flight slot directly to B instead of discarding its queued
        // reconnect request when A finally unwinds.
        if (generation != _reattachGeneration ||
            _reattachImmediateRetryRequested) {
          _reattachImmediateRetryRequested = false;
          _requestImmediateReattachResync();
        } else {
          _scheduleReattachRetry(generation);
        }
      }
    }
  }

  Future<void> _resyncLegacyHistoryAfterResume() async {
    if (!mounted ||
        !_legacyTransportFallback ||
        !_legacyHistoryResyncPending ||
        _appInBackground ||
        _legacyHistoryResyncing ||
        _loading ||
        _sending ||
        _streaming) {
      return;
    }

    _legacyHistoryResyncing = true;
    try {
      final messages = await _getRecentMessages(widget.session.id);
      if (!mounted || _appInBackground) return;
      _extractToolMessages(messages);
      setState(() {
        _messages = messages;
        _legacyHistoryResyncPending = false;
      });
      _reconcileFollowAfterTranscriptReplace();
      _scheduleInitialEndAlignment();
    } catch (_) {
      // Keep the pending watermark so the next resume can retry. The composer
      // remains usable and the normal screen reload path still fetches history.
    } finally {
      _legacyHistoryResyncing = false;
    }
  }

  Future<void> _recoverPendingTurn({bool allowLegacyFallback = false}) async {
    final turnSession = _turnApplicationSession;
    if (turnSession == null || _recoveringTurn || _legacyTransportFallback) {
      return;
    }
    _recoveringTurn = true;
    if (mounted && !_streaming) {
      setState(() {
        _sending = true;
        _gatewayTurnStatus = GatewayTurnStatus(
          kind: 'recovery',
          text: context.l10n.recovering_hermes,
        );
      });
    }
    try {
      final states = await turnSession.recoverPending(
        widget.session.id,
        onState: _applyGatewayTurnState,
      );
      if (!mounted) return;
      for (final state in states) {
        _applyGatewayTurnState(state);
      }
      if (states.isEmpty && _activeClientTurnId == null) {
        setState(() {
          _sending = false;
          _gatewayTurnStatus = null;
        });
      }
    } catch (error) {
      if (!mounted) return;
      final fallback = classifyTurnRecoveryFailure(
        error,
        allowLegacyFallback: allowLegacyFallback,
      );
      if (fallback == TurnRecoveryFallback.legacyTransport) {
        setState(() {
          _legacyTransportFallback = true;
          _stockGatewayFallback = turnRecoveryFailureIsStockGateway(error);
          _sending = false;
          _streaming = false;
          _gatewayTurnStatus = null;
          _activeResponseTransport = _ResponseTransport.none;
        });
        return;
      }
      setState(() {
        _gatewayTurnStatus = GatewayTurnStatus(
          kind: 'recovery',
          text: context.l10n.hermes_recovery_is_unavailable(error),
        );
      });
    } finally {
      _recoveringTurn = false;
    }
  }

  void _applyGatewayTurnState(GatewayTurnRecoveryState state) {
    if (!mounted) return;
    final projection = GatewayTurnUiProjection.fromState(state);
    final messageIndex = _gatewayAssistantMessageIndex(projection);
    final shouldCreateMessage =
        messageIndex == null &&
        (projection.hasAssistantMaterial || projection.isActive);
    final previousText = messageIndex == null
        ? ''
        : _messages[messageIndex]['content']?.toString() ?? '';
    final nextText = projection.assistantText;
    final materialized = previousText.isEmpty && nextText.isNotEmpty;
    final speakTerminalResponse =
        projection.isTerminal &&
        !projection.isFailClosed &&
        _awaitingVoiceReply &&
        nextText.isNotEmpty;

    setState(() {
      final message = messageIndex == null
          ? <String, dynamic>{
              'role': 'assistant',
              'content': nextText,
              '_gateway_pending_response': projection.isActive,
            }
          : _messages[messageIndex];
      message
        ..['content'] = nextText
        ..['_gateway_client_turn_id'] = projection.clientTurnId
        ..['_gateway_message_id'] = projection.messageId
        ..['_gateway_last_seq'] = projection.lastSeq
        ..['_gateway_pending_response'] = projection.isActive;
      if (projection.finalMessageRef != null) {
        message['_gateway_final_message_ref'] = projection.finalMessageRef;
      }
      if (shouldCreateMessage) _messages.add(message);

      if (projection.isActive) {
        _activeClientTurnId = projection.clientTurnId;
        _activeResponseTransport = _ResponseTransport.desktop;
        _sending = true;
        _streaming = true;
        _gatewayTurnStatus = GatewayTurnStatus(
          kind: 'recovery',
          text: _gatewayRecoveryStatusText(projection.status),
        );
      } else if (_activeClientTurnId == null ||
          _activeClientTurnId == projection.clientTurnId) {
        _activeClientTurnId = null;
        _activeResponseTransport = _ResponseTransport.none;
        _sending = false;
        _streaming = false;
        _awaitingVoiceReply = false;
        _gatewayTurnStatus = projection.isFailClosed
            ? GatewayTurnStatus(
                kind: 'recovery_failed',
                text: context
                    .l10n
                    .hermes_stopped_recovery_safely_no_prompt_was_resent,
              )
            : null;
      }
    });
    if (materialized) _registerMaterializedAssistantMessage();
    if (speakTerminalResponse) unawaited(_speakAssistantText(nextText));
    if (projection.isActive) {
      _scrollCoordinator.beginStreaming(isNearEnd: _isNearEnd());
      _scheduleStreamingFollow();
    } else {
      _scheduleScrollTarget(_scrollCoordinator.endStreaming());
      unawaited(_refreshDeferredHistoryIfIdle());
    }
  }

  int? _gatewayAssistantMessageIndex(GatewayTurnUiProjection projection) {
    for (var index = _messages.length - 1; index >= 0; index--) {
      final message = _messages[index];
      if (message['role'] != 'assistant') continue;
      if (message['_gateway_client_turn_id'] == projection.clientTurnId) {
        return index;
      }
      if (projection.messageId != null &&
          (message['_gateway_message_id'] == projection.messageId ||
              message['message_id'] == projection.messageId ||
              message['id'] == projection.messageId)) {
        return index;
      }
    }
    for (var index = _messages.length - 1; index >= 0; index--) {
      final message = _messages[index];
      if (message['role'] == 'assistant' &&
          message['_gateway_pending_response'] == true) {
        return index;
      }
    }
    if (projection.assistantText.isNotEmpty) {
      for (var index = _messages.length - 1; index >= 0; index--) {
        final message = _messages[index];
        if (message['role'] == 'assistant' &&
            message['content']?.toString() == projection.assistantText) {
          return index;
        }
      }
    }
    return null;
  }

  String _gatewayRecoveryStatusText(GatewayRecoveryTurnStatus? status) {
    return switch (status) {
      GatewayRecoveryTurnStatus.waitingInput =>
        context.l10n.hermes_is_waiting_for_input,
      GatewayRecoveryTurnStatus.running => context.l10n.hermes_is_responding,
      _ => context.l10n.recovering_hermes,
    };
  }

  void _extractToolMessages(List<Map<String, dynamic>> messages) {
    _toolActivities.clear();
    for (final msg in messages) {
      if (!isToolResultMessage(msg)) continue;

      final name =
          (msg['name'] as String?) ??
          (msg['tool_name'] as String?) ??
          (msg['toolCallName'] as String?) ??
          '';
      final toolCallId = (msg['tool_call_id'] as String?) ?? '';
      final content = messageContentToText(msg['content']);

      String toolName = name.isNotEmpty ? name : '';
      if (toolName.isEmpty && content.isNotEmpty) {
        final match = RegExp(r'source="([^"]+)"').firstMatch(content);
        if (match != null) toolName = match.group(1)!;
      }
      if (toolName.isEmpty) toolName = 'tool';

      _toolActivities.add(
        GatewayToolActivity(
          toolId: toolCallId.isEmpty ? null : toolCallId,
          name: toolName,
          phase: GatewayToolActivityPhase.completed,
        ),
      );
    }
  }

  Future<void> _showAttachmentPicker() async {
    if (_transcriptLoadBlocksComposer ||
        _streaming ||
        _sending ||
        _pendingReattachResync) {
      return;
    }

    await showModalBottomSheet<void>(
      context: context,
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.photo_library_outlined),
              title: Text(
                _desktopGateway == null
                    ? context.l10n.choose_image
                    : context.l10n.choose_images,
              ),
              onTap: () {
                Navigator.pop(sheetContext);
                _pickGalleryImages();
              },
            ),
            ListTile(
              leading: const Icon(Icons.photo_camera_outlined),
              title: Text(context.l10n.take_photo),
              onTap: () {
                Navigator.pop(sheetContext);
                _pickCameraImage();
              },
            ),
            ListTile(
              leading: const Icon(Icons.cloud_outlined),
              title: Text(context.l10n.browse_server_files),
              subtitle: Text(context.l10n.insert_a_remote_file_reference),
              onTap: () {
                Navigator.pop(sheetContext);
                unawaited(_pickServerFile());
              },
            ),
            if (_desktopGateway != null)
              ListTile(
                leading: const Icon(Icons.description_outlined),
                title: Text(context.l10n.choose_files),
                subtitle: Text(
                  context.l10n.documents_archives_audio_video_or_data,
                ),
                onTap: () {
                  Navigator.pop(sheetContext);
                  _pickFiles();
                },
              ),
          ],
        ),
      ),
    );
  }

  Future<void> _pickServerFile() async {
    String? path;
    final testPicker = widget.testServerFilePicker;
    if (testPicker != null) {
      path = await testPicker();
    } else {
      final files = RemoteFilesClient.fromConnection(widget.connection);
      try {
        if (!mounted) return;
        path = await Navigator.of(context).push<String>(
          MaterialPageRoute<String>(
            builder: (_) => FilesScreen(
              files: files,
              onAddToChat: (selectedPath) =>
                  Navigator.of(context).pop(selectedPath),
            ),
          ),
        );
      } finally {
        files.close();
      }
    }
    if (!mounted || path == null || path.trim().isEmpty) return;
    final current = _textController.text.trimRight();
    final reference = '@file ${path.trim()} ';
    final next = current.isEmpty ? reference : '$current\n$reference';
    _textController.value = TextEditingValue(
      text: next,
      selection: TextSelection.collapsed(offset: next.length),
    );
  }

  Future<void> _pickGalleryImages() async {
    try {
      final mode = _desktopGateway == null
          ? AttachmentDraftMode.rest
          : AttachmentDraftMode.remoteGateway;
      if (!allowsMultipleImageSelection(mode)) {
        final image = await _imagePicker.pickImage(
          source: ImageSource.gallery,
          imageQuality: 75,
          maxWidth: 1600,
          maxHeight: 1600,
        );
        if (image != null) await _preparePickedImages([image]);
        return;
      }
      final images = await _imagePicker.pickMultiImage(
        imageQuality: 75,
        maxWidth: 1600,
        maxHeight: 1600,
      );
      if (images.isNotEmpty) await _preparePickedImages(images);
    } catch (_) {
      if (!mounted) return;
      _showAttachmentError(
        context.l10n.unable_to_prepare_this_image_try_another_one,
      );
    }
  }

  Future<void> _pickCameraImage() async {
    try {
      final image = await _imagePicker.pickImage(
        source: ImageSource.camera,
        imageQuality: 75,
        maxWidth: 1600,
        maxHeight: 1600,
      );
      if (image != null) await _preparePickedImages([image]);
    } catch (_) {
      if (!mounted) return;
      _showAttachmentError(
        context.l10n.unable_to_prepare_this_image_try_another_one,
      );
    }
  }

  Future<void> _recoverLostImage() async {
    final response = await _imagePicker.retrieveLostData();
    if (response.isEmpty) return;

    final files = response.files;
    if (files == null || files.isEmpty) {
      if (!mounted) return;
      _showAttachmentError(
        context.l10n.image_selection_was_interrupted_try_again,
      );
      return;
    }

    await _preparePickedImages(_desktopGateway == null ? [files.first] : files);
  }

  Future<void> _preparePickedImages(List<XFile> images) async {
    final l10n = context.l10n;
    final isRemote = _desktopGateway != null;
    final prepared = <AttachmentDraft>[];
    final errors = <String>[];
    for (final image in images) {
      try {
        final draft = await _attachmentDraftService.prepareImage(
          sourcePath: image.path,
          displayName: image.name,
          existingDrafts: isRemote
              ? [..._attachmentDrafts, ...prepared]
              : const <AttachmentDraft>[],
          mode: isRemote
              ? AttachmentDraftMode.remoteGateway
              : AttachmentDraftMode.rest,
        );
        prepared.add(draft);
        if (!isRemote) break;
      } on AttachmentDraftException catch (error) {
        errors.add(error.message);
      } catch (_) {
        errors.add(l10n.unable_to_prepare(image.name));
      }
    }
    if (!mounted) {
      await _attachmentDraftService.removeAll(prepared);
      return;
    }
    if (prepared.isNotEmpty) {
      if (isRemote) {
        setState(() => _attachmentDrafts.addAll(prepared));
      } else {
        final replaced = List<AttachmentDraft>.from(_attachmentDrafts);
        setState(() {
          _attachmentDrafts
            ..clear()
            ..add(prepared.single);
        });
        unawaited(_attachmentDraftService.removeAll(replaced));
      }
    }
    if (errors.isNotEmpty) {
      _showAttachmentError(errors.first);
    }
  }

  Future<void> _pickFiles() async {
    if (_desktopGateway == null) {
      _showAttachmentError(
        context
            .l10n
            .configure_a_valid_desktop_gateway_url_before_attaching_files,
      );
      return;
    }
    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.any,
        allowMultiple: true,
        withData: false,
      );
      final files = result?.files ?? const [];
      if (files.isEmpty) return;
      final available = maxRemoteAttachmentDrafts - _attachmentDrafts.length;
      if (available <= 0) {
        if (!mounted) return;
        _showAttachmentError(
          context.l10n.you_can_attach_up_to_items(maxRemoteAttachmentDrafts),
        );
        return;
      }
      final prepared = <AttachmentDraft>[];
      var rejected = 0;
      for (final file in files.take(available)) {
        final path = file.path;
        if (path == null) {
          rejected++;
          continue;
        }
        try {
          prepared.add(
            await _attachmentDraftService.prepareGenericFile(
              sourcePath: path,
              displayName: file.name,
              existingDrafts: [..._attachmentDrafts, ...prepared],
            ),
          );
        } catch (_) {
          rejected++;
        }
      }
      if (!mounted) {
        await _attachmentDraftService.removeAll(prepared);
        return;
      }
      setState(() => _attachmentDrafts.addAll(prepared));
      if (files.length > available || rejected > 0) {
        _showAttachmentError(
          context.l10n.files_skipped(files.length - prepared.length),
        );
      }
    } catch (_) {
      _showAttachmentError(
        context.l10n.unable_to_prepare_this_file_try_another_one,
      );
    }
  }

  void _showAttachmentError(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), backgroundColor: Colors.orange),
    );
  }

  Future<void> _removeAttachment(AttachmentDraft draft) async {
    await _attachmentDraftService.removeCachedFile(draft);
    if (!mounted) return;
    setState(
      () => _attachmentDrafts.removeWhere((item) => item.id == draft.id),
    );
  }

  void _moveAttachment(AttachmentDraft draft, int offset) {
    final index = _attachmentDrafts.indexOf(draft);
    setState(() {
      _attachmentDraftService.moveDraft(
        _attachmentDrafts,
        fromIndex: index,
        offset: offset,
      );
    });
  }

  Future<AttachmentUploadReceipt> _uploadAttachmentDraft(
    DesktopGatewayClient desktopGateway,
    AttachmentDraft draft,
    String dataUrl,
  ) async {
    if (draft.isImage) {
      try {
        final image = await desktopGateway.attachImage(
          sessionId: widget.session.id,
          name: draft.name,
          dataUrl: dataUrl,
          workingDirectory: widget.projectWorkingDirectory,
        );
        return AttachmentUploadReceipt(
          refText: '',
          remotePath: image.path,
        );
      } on JsonRpcError catch (error) {
        // An older gateway may not implement image.attach_bytes. Keep the
        // legacy file reference as the honest fallback; authority errors
        // (invalid params, storage failures) must surface instead.
        if (error.code != -32601) rethrow;
      }
    }
    final attachment = await desktopGateway.attachFile(
      sessionId: widget.session.id,
      name: draft.name,
      dataUrl: dataUrl,
      workingDirectory: widget.projectWorkingDirectory,
    );
    return AttachmentUploadReceipt(
      refText: attachment.refText,
      atlasIntakeAccepted: attachment.atlasIntakeAccepted,
    );
  }

  /// Captures display refs before the upload service deletes its cache files.
  Future<List<MessageAttachmentRef>> _snapshotDisplayAttachments(
    List<AttachmentDraft> drafts,
  ) async {
    final refs = <MessageAttachmentRef>[];
    for (final draft in drafts) {
      if (draft.isImage) {
        Uint8List? bytes;
        try {
          if (File(draft.cachedPath).existsSync()) {
            bytes = await _attachmentDraftService.readBytes(draft);
          }
        } catch (_) {
          // The display snapshot is cosmetic: a failed read must not reject
          // the prompt before the upload path gets its chance.
        }
        refs.add(
          MessageAttachmentRef(
            kind: MessageAttachmentKind.image,
            path: draft.name,
            label: draft.name,
            bytes: bytes,
            isLocal: true,
          ),
        );
      } else {
        refs.add(
          MessageAttachmentRef(
            kind: MessageAttachmentKind.file,
            path: draft.name,
            label: draft.name,
            isLocal: true,
          ),
        );
      }
    }
    return refs;
  }

  Future<void> _retryAttachment(AttachmentDraft draft) async {
    final desktopGateway = _desktopGateway;
    if (desktopGateway == null ||
        _sending ||
        _streaming ||
        _pendingReattachResync) {
      return;
    }
    setState(() {
      _sending = true;
      _gatewayTurnStatus = GatewayTurnStatus(
        kind: 'upload',
        text: context.l10n.retrying(draft.name),
      );
    });
    try {
      final receipt = await _attachmentSendCoordinator.retryFailed(
        draft: draft,
        upload: ({required draft, required dataUrl}) =>
            _uploadAttachmentDraft(desktopGateway, draft, dataUrl),
        onChanged: (_) {
          if (mounted) setState(() {});
        },
      );
      if (!mounted) return;
      if (receipt.atlasIntakeAccepted == false) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              context
                  .l10n
                  .file_attached_document_catalog_registration_is_pending,
            ),
          ),
        );
      }
    } catch (error) {
      _showAttachmentError(
        context.l10n.retry_failed_for_the_draft_and_prompt_were_kept(
          draft.name,
        ),
      );
    } finally {
      if (mounted) {
        setState(() {
          _sending = false;
          _gatewayTurnStatus = null;
        });
      }
    }
  }

  Future<void> _showModelSelector() async {
    if (_pendingReattachResync || _loadingModelOptions) return;
    setState(() => _loadingModelOptions = true);
    try {
      await _sessionModelRestore;
      if (!mounted || _pendingReattachResync) return;
      final desktopGateway = _desktopGateway;

      // API-server-only connections deliberately stay on port 8642. The API
      // server exposes both the model inventory and the current session model;
      // no Dashboard client or :9119 transport is needed for the picker.
      late final Map<String, dynamic> sessionOrModelInfo;
      late final Map<String, dynamic> modelOptions;
      if (desktopGateway != null) {
        final results = await Future.wait([
          desktopGateway.getModelInfo(),
          desktopGateway.getModelOptions(),
        ]);
        sessionOrModelInfo = results[0];
        modelOptions = results[1];
      } else if (widget.session.isLocalDraft) {
        // A new chat deliberately has no server row until its first turn (or
        // until a selected model is persisted below), so an exact-session GET
        // would be a guaranteed 404. The API model inventory contains the
        // profile default needed to initialise the picker.
        sessionOrModelInfo = const {};
        modelOptions = await _restClient.getModelOptions();
      } else {
        final results = await Future.wait([
          _restClient.getSession(widget.session.id),
          _restClient.getModelOptions(),
        ]);
        sessionOrModelInfo = results[0];
        modelOptions = results[1];
      }
      if (!mounted || _pendingReattachResync) return;
      final modelInfo = desktopGateway != null
          ? sessionOrModelInfo
          : modelOptions;
      final choices = _parseModelChoices(modelOptions);
      if (choices.isEmpty) {
        throw StateError(
          'The active profile did not return any selectable models.',
        );
      }

      var currentEffort =
          _sessionReasoningEffort ??
          WsClient.normalizeReasoningEffort(modelInfo['reasoning_effort']);
      try {
        if (desktopGateway != null) {
          currentEffort = await desktopGateway.getSessionReasoning(
            widget.session.id,
          );
        }
      } catch (_) {
        // Older gateways may not expose session-scoped config.get. The model
        // selector remains usable with the profile/default effort.
      }
      if (!mounted || _pendingReattachResync) return;

      final apiSessionModel =
          desktopGateway == null && !widget.session.isLocalDraft
          ? sessionOrModelInfo['model']?.toString().trim()
          : null;
      final selectedModel = apiSessionModel?.isNotEmpty == true
          ? apiSessionModel!
          : (_sessionModel ??
                (widget.session.isLocalDraft
                    ? modelOptions['model']?.toString().trim()
                    : null) ??
                widget.session.model);
      final providerHint =
          _sessionProvider ??
          (widget.session.isLocalDraft
              ? modelOptions['provider']?.toString().trim()
              : desktopGateway != null
              ? modelInfo['provider']?.toString().trim()
              : null);
      final selectedChoice = _initialModelChoice(
        choices,
        selectedModel: selectedModel,
        provider: providerHint,
      );
      final providerChoiceRequired = selectedChoice == null;
      final selection = await showModalBottomSheet<_ModelSelection>(
        context: context,
        showDragHandle: true,
        isScrollControlled: true,
        builder: (sheetContext) => _ChatModelPickerSheet(
          choices: choices,
          modelInfo: modelInfo,
          initialChoice: selectedChoice,
          initialEffort: currentEffort,
          providerChoiceRequired: providerChoiceRequired,
        ),
      );
      if (selection != null && mounted && !_pendingReattachResync) {
        await _setSessionModel(selection);
      }
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            context.l10n.could_not_load_models_for_this_profile(error),
          ),
        ),
      );
    } finally {
      if (mounted) setState(() => _loadingModelOptions = false);
    }
  }

  List<_ModelChoice> _parseModelChoices(Map<String, dynamic> options) {
    final providers = options['providers'];
    if (providers is! List) return const [];
    final choices = <_ModelChoice>[];
    for (final rawProvider in providers) {
      if (rawProvider is! Map) continue;
      final provider =
          (rawProvider['slug'] ?? rawProvider['id'])?.toString().trim() ?? '';
      final models = rawProvider['models'];
      if (provider.isEmpty || models is! List) continue;
      for (final rawModel in models) {
        final model = rawModel is String
            ? rawModel.trim()
            : rawModel is Map
            ? (rawModel['id'] ?? rawModel['model'] ?? rawModel['name'])
                      ?.toString()
                      .trim() ??
                  ''
            : '';
        if (model.isNotEmpty) {
          choices.add(_ModelChoice(provider: provider, model: model));
        }
      }
    }
    return choices;
  }

  _ModelChoice? _initialModelChoice(
    List<_ModelChoice> choices, {
    required String selectedModel,
    String? provider,
  }) {
    final candidates = choices
        .where((choice) => choice.model == selectedModel)
        .toList(growable: false);
    final cleanProvider = provider?.trim() ?? '';
    if (cleanProvider.isNotEmpty) {
      for (final choice in candidates) {
        if (choice.provider == cleanProvider) return choice;
      }
    }
    if (candidates.length == 1) return candidates.single;
    if (candidates.length > 1) {
      // GET /api/sessions/{id} intentionally omits model_config, so an API
      // session whose model id exists under multiple providers has no
      // authoritative provider unless this client saved one. Never guess the
      // first provider: require an explicit tap before Apply is enabled.
      return null;
    }
    return choices.isEmpty ? null : choices.first;
  }

  Future<void> _setSessionModel(_ModelSelection selection) async {
    final desktopGateway = _desktopGateway;
    if (_changingModel || _pendingReattachResync) return;
    final choice = selection.choice;
    setState(() => _changingModel = true);
    try {
      if (desktopGateway != null) {
        await desktopGateway.setSessionModel(
          sessionId: widget.session.id,
          provider: choice.provider,
          model: choice.model,
        );
        if (!mounted || _pendingReattachResync) return;
        await desktopGateway.setSessionReasoning(
          sessionId: widget.session.id,
          effort: selection.reasoningEffort,
        );
      } else if (usesDashboardRest(widget.connection)) {
        _showAttachmentError(
          context.l10n.desktop_gateway_is_not_configured_for_this_connection,
        );
        return;
      } else {
        // The API Server owns this session, so persist the same per-session
        // lock over :8642 instead of activating the Dashboard transport.
        // Reasoning effort remains a Desktop Gateway-only control.
        await _client.setSessionModel(
          sessionId: widget.session.id,
          provider: choice.provider,
          model: choice.model,
          createSessionIfMissing: widget.session.isLocalDraft,
        );
      }
      final store = await _chatModelStore;
      await store.save(
        connectionIdentity: _connectionIdentity,
        sessionId: widget.session.id,
        provider: choice.provider,
        model: choice.model,
        reasoningEffort: selection.reasoningEffort,
      );
      if (!mounted) return;
      setState(() {
        _sessionModel = choice.model;
        _sessionProvider = choice.provider;
        _sessionReasoningEffort = selection.reasoningEffort;
        _sessionModelOverride = true;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            context.l10n.model_scope_applied(
              _reasoningEffortLabel(context, selection.reasoningEffort),
              choice.model,
            ),
          ),
        ),
      );
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(context.l10n.model_was_not_changed(error))),
      );
    } finally {
      if (mounted) setState(() => _changingModel = false);
    }
  }

  /// Send message via SSE streaming (Gateway API Server).
  Future<void> _sendMessage({bool speakResponse = false}) async {
    if (_voiceComposer.listening) return;
    if (_compressionActive) return;
    var text = _textController.text.trim();
    final attachments = List<AttachmentDraft>.from(_attachmentDrafts);
    if (text.isEmpty && attachments.isEmpty) return;
    if (_sending || _streaming || _pendingReattachResync || _preparingSend) {
      return;
    }
    if (_transcriptLoadBlocksComposer) return;
    if (attachments.isEmpty) {
      final slashPrompt = await _dispatchSlashCommand(text);
      if (slashPrompt != null) {
        if (slashPrompt.isEmpty) return;
        text = slashPrompt;
      }
    }
    if (_loading || _error != null) {
      // Remote transports own their session history server-side. Let a prompt
      // proceed independently of a slow or failed visible transcript request.
      setState(() {
        _loading = false;
        _error = null;
      });
    }
    await _sessionModelRestore;
    if (!mounted) return;

    // A remote-gateway profile uses one transport for every prompt. Images and
    // arbitrary files are both attached with the official `file.attach` RPC.
    if (_turnApplicationSession != null && !_legacyTransportFallback) {
      await _sendRecoverableGatewayMessage(
        text: text,
        attachments: attachments,
        speakResponse: speakResponse,
      );
      return;
    }
    if (_desktopGateway != null || widget.testRemotePromptSubmit != null) {
      await _sendDesktopGatewayMessage(
        text: text,
        attachments: attachments,
        speakResponse: speakResponse,
      );
      return;
    }
    if (usesDashboardRest(widget.connection)) {
      // A desktop connection has no legacy REST chat transport. Never fall
      // through to 8642 just because the gateway client failed to initialise.
      _showAttachmentError(
        context.l10n.desktop_gateway_is_not_configured_for_this_connection,
      );
      return;
    }

    try {
      _attachmentDraftService.validateRestDrafts(attachments);
    } on AttachmentDraftException catch (error) {
      _showAttachmentError(error.message);
      return;
    }
    final pendingImage = attachments.firstOrNull;
    String? imageDataUrl;
    if (pendingImage != null) {
      setState(() => _sending = true);
      try {
        imageDataUrl = await _attachmentDraftService.readDataUrl(pendingImage);
      } catch (_) {
        if (mounted) setState(() => _sending = false);
        if (!mounted) return;
        _showAttachmentError(
          context.l10n.unable_to_read_the_selected_image_the_selection_was_kept,
        );
        return;
      }
      if (!mounted) return;
    }

    final localContent = pendingImage == null
        ? text
        : <Map<String, dynamic>>[
            if (text.isNotEmpty) {'type': 'text', 'text': text},
            {
              'type': 'image_url',
              'image_url': {'url': imageDataUrl},
            },
          ];

    _clearComposerForSend();
    _awaitingVoiceReply = speakResponse && _voiceReplyEnabled;
    final responseGeneration = ++_responseGeneration;
    _activeResponseTransport = _ResponseTransport.rest;

    // The server returns oldest-to-newest history. Preserve that order; the
    // gateway client appends the current prompt exactly once.
    final history = buildRestChatHistory(_messages);
    _scrollCoordinator.beginStreaming(isNearEnd: _isNearEnd());

    setState(() {
      _sending = true;
      _streaming = true;
      _gatewayTurnStatus = GatewayTurnStatus(
        kind: 'starting',
        text: context.l10n.starting_hermes,
      );
      _messages.add({
        'role': 'user',
        'content': localContent,
        'timestamp': _messageTimestampNow(),
      });
      // Insert a placeholder streaming message
      _messages.add({
        'role': 'assistant',
        'content': '',
        'timestamp': _messageTimestampNow(),
        '_gateway_pending_response': true,
      });
    });

    _scheduleStreamingFollow();

    // Accumulate tokens into the streaming placeholder
    await _gateway.sendMessageStreaming(
      message: text,
      sessionId: widget.session.id,
      // The OpenAI-compatible endpoint does not consume the API session's
      // persisted Browser lock. Carry both ids on API-only turns so duplicate
      // model names cannot silently fall back to another provider. Desktop
      // Gateway keeps its existing model-only request behaviour.
      model: _sessionModelOverride ? _sessionModel : null,
      provider: _desktopGateway == null && _sessionModelOverride
          ? _sessionProvider
          : null,
      history: history,
      imageDataUrl: imageDataUrl,
      onToken: (token) {
        if (!mounted || responseGeneration != _responseGeneration) return;
        setState(() {
          if (_messages.isNotEmpty && _messages.last['role'] == 'assistant') {
            final assistant = _messages.last;
            final current = assistant['content'] as String;
            if (current.isEmpty && token.isNotEmpty) {
              _registerMaterializedAssistantMessage();
            }
            assistant['content'] = current + token;
          }
        });
        _scheduleStreamingFollow();
      },
      onToolProgress: (progress) {
        if (!mounted || responseGeneration != _responseGeneration) return;
        _upsertToolProgress(progress);
      },
      onUsage: (usage) {
        if (!mounted || responseGeneration != _responseGeneration) return;
        final turnUsage = TurnUsage.fromJson(usage);
        if (turnUsage == null) return;
        if (isRepeatTurnUsage(_lastTurnUsage, turnUsage)) return;
        setState(() => _lastTurnUsage = turnUsage);
      },
      onDone: () async {
        if (!mounted || responseGeneration != _responseGeneration) return;
        unawaited(_refreshContextUsage());
        // Refresh messages to get the final server-side state
        try {
          final messages = await _getRecentMessages(widget.session.id);
          if (!mounted || responseGeneration != _responseGeneration) return;
          _extractToolMessages(messages);
          if (pendingImage != null) {
            await _attachmentDraftService.removeCachedFile(pendingImage);
          }
          if (!mounted || responseGeneration != _responseGeneration) return;
          setState(() {
            _messages = messages;
            if (pendingImage != null) {
              _attachmentDrafts.removeWhere(
                (draft) => draft.id == pendingImage.id,
              );
            }
            _streaming = false;
            _sending = false;
            _gatewayTurnStatus = null;
            _activeResponseTransport = _ResponseTransport.none;
          });
          _scheduleScrollTarget(_scrollCoordinator.endStreaming());
          if (_awaitingVoiceReply) {
            _awaitingVoiceReply = false;
            final assistant = messages.reversed.firstWhere(
              (message) => message['role'] == 'assistant',
              orElse: () => const <String, dynamic>{},
            );
            final assistantText = assistant['content']?.toString();
            if (assistantText != null) {
              await _speakAssistantText(assistantText);
            }
          }
        } catch (_) {
          if (!mounted || responseGeneration != _responseGeneration) return;
          _scrollCoordinator.cancelStreaming();
          setState(() {
            if (_messages.isNotEmpty && _messages.last['role'] == 'assistant') {
              _markAssistantComplete(_messages.last);
            }
            _streaming = false;
            _sending = false;
            _gatewayTurnStatus = null;
            _activeResponseTransport = _ResponseTransport.none;
          });
          // The SSE response completed, so the server accepted the prompt.
          // A follow-up history read failing must not resurrect it as a draft.
          _deferHistoryRefresh();
        }
      },
      onError: (error) {
        if (!mounted || responseGeneration != _responseGeneration) return;
        // No streamed content means the request never reached the server
        // (connection failure, non-200): restore the draft so nothing typed
        // is lost. Content already flowing means the prompt was accepted.
        final hadContent =
            _messages.isNotEmpty &&
            _messages.last['role'] == 'assistant' &&
            (_messages.last['content']?.toString().isNotEmpty ?? false);
        // Remove the placeholder assistant message
        setState(() {
          if (_messages.isNotEmpty && _messages.last['role'] == 'assistant') {
            _messages.removeLast();
          }
        });
        if (!hadContent) _restoreComposerAfterRejectedSend(text);
        _handleSendError(error, removePendingUserMessage: true);
      },
    );
  }

  static const Set<int> _slashUnsupportedCodes = {-32601, 4001, 4018};

  Future<String?> _dispatchSlashCommand(String text) async {
    final name = slashCommandName(text);
    if (name == null) return null;
    final gateway = _slashGateway;
    if (gateway == null || !gateway.slashCommandsSupported) return null;
    if (_sending || _streaming || _preparingSend) return null;
    if (isMobileSlashCommandBlocked(name)) {
      _showSlashCommandFailure(context.l10n.slash_command_failed);
      return '';
    }
    final bareName = name.toLowerCase();
    if (bareName == 'compress' || bareName == 'compact') {
      // Reuse the established compaction lifecycle: re-bind, re-read the
      // transcript and refresh the usage bar after the server rewrites it.
      await _runCompress();
      return '';
    }
    _preparingSend = true;
    final revision = _composerRevision;
    try {
      final catalogReady = await _slashController
          .ensureCatalog()
          .timeout(const Duration(seconds: 3), onTimeout: () => false);
      if (!mounted || _sending || _streaming) return null;
      if (catalogReady && !_slashController.isExecutable(name)) return null;

      var sent = false;
      final SlashCommandResult result;
      try {
        result = await gateway.runSlashCommand(
          sessionId: widget.session.id,
          command: text,
          onSent: () => sent = true,
        );
      } on JsonRpcError catch (error) {
        if (_isSlashUnsupported(error)) return null;
        if (!sent) return null;
        if (_isSlashDeliveryUnknown(error)) {
          _showSlashDeliveryUnknown();
        } else {
          _showSlashCommandFailure(error.message);
        }
        return '';
      } on TimeoutException {
        if (!sent) return null;
        _showSlashDeliveryUnknown();
        return '';
      } catch (_) {
        if (!sent) return null;
        _showSlashDeliveryUnknown();
        return '';
      }
      if (!mounted) return '';
      if (result.isPrefill) {
        _editComposerAsUser(result.text);
        return '';
      }
      if (result.isPrompt) return result.text;
      if (_composerRevision == revision && _textController.text.trim() == text) {
        _clearComposerForSend();
      }
      _appendSlashCommandNotice(text, result.text);
      return '';
    } catch (_) {
      return null;
    } finally {
      _preparingSend = false;
    }
  }

  static bool _isSlashUnsupported(JsonRpcError error) {
    final reason = error.reason?.toLowerCase() ?? '';
    return _slashUnsupportedCodes.contains(error.code) ||
        reason.contains('unsupported');
  }

  static bool _isSlashDeliveryUnknown(JsonRpcError error) =>
      error.message == 'Timeout' || error.reason == 'connection_closed';

  void _showSlashDeliveryUnknown() {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(context.l10n.slash_command_delivery_unknown)),
    );
  }

  void _showSlashCommandFailure(String message) {
    if (!mounted) return;
    final text = message.trim();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(text.isEmpty ? context.l10n.slash_command_failed : text),
      ),
    );
  }

  void _appendSlashCommandNotice(String command, String output) {
    final notice = SlashCommandNotice(
      command: command,
      output: output,
      observedAt: DateTime.now().millisecondsSinceEpoch,
    );
    setState(() {
      _slashNotices.add(notice);
      if (_slashNotices.length > 20) _slashNotices.removeAt(0);
    });
    _scheduleStreamingFollow();
  }

  Future<void> _sendDesktopGatewayMessage({
    required String text,
    required List<AttachmentDraft> attachments,
    required bool speakResponse,
  }) async {
    final desktopGateway = _desktopGateway;
    final testRemotePromptSubmit = widget.testRemotePromptSubmit;
    if (desktopGateway == null && testRemotePromptSubmit == null) {
      _showAttachmentError(
        context.l10n.desktop_gateway_is_not_configured_for_this_connection,
      );
      return;
    }
    try {
      _attachmentDraftService.validateRemoteDrafts(attachments);
    } on AttachmentDraftException catch (error) {
      _showAttachmentError(error.message);
      return;
    }

    _awaitingVoiceReply = speakResponse && _voiceReplyEnabled;
    final responseGeneration = ++_responseGeneration;
    // History generation at send time: if a reattach resync replaces
    // _messages while this submit is in flight, the catch path below must
    // not clobber the fresh server history with composer-restore.
    final historyAtSend = _historyGeneration;
    _activeResponseTransport = _ResponseTransport.desktop;
    var turnAdded = false;
    var promptSubmitted = false;
    var displayAttachments = const <MessageAttachmentRef>[];

    setState(() {
      _sending = true;
      _gatewayTurnStatus = GatewayTurnStatus(
        kind: 'upload',
        text: context.l10n.preparing_attachments,
      );
    });

    try {
      displayAttachments = await _snapshotDisplayAttachments(attachments);
      if (desktopGateway != null) {
        await _applySessionModelOverride(desktopGateway);
      }
      if (!mounted || responseGeneration != _responseGeneration) return;
      await _attachmentSendCoordinator.uploadThenSubmit(
        drafts: attachments,
        upload: ({required draft, required dataUrl}) async {
          if (desktopGateway == null) {
            final testUpload = widget.testRemoteAttachmentUpload;
            if (testUpload == null) {
              throw StateError('Test remote transport does not upload files');
            }
            return testUpload(draft: draft, dataUrl: dataUrl);
          }
          return _uploadAttachmentDraft(desktopGateway, draft, dataUrl);
        },
        onChanged: (draft) {
          if (!mounted || responseGeneration != _responseGeneration) return;
          setState(() {
            if (draft.status == AttachmentDraftStatus.uploading) {
              final index = attachments.indexOf(draft);
              _gatewayTurnStatus = GatewayTurnStatus(
                kind: 'upload',
                text: context.l10n.uploading(
                  index + 1,
                  draft.name,
                  attachments.length,
                ),
              );
            }
          });
        },
        submitPrompt: (refTexts) async {
          if (!mounted || responseGeneration != _responseGeneration) return;
          if (attachments.any((draft) => draft.atlasIntakeAccepted == false)) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(
                  context
                      .l10n
                      .file_attached_document_catalog_registration_is_pending,
                ),
              ),
            );
          }
          final prompt = [
            text,
            refTexts.join('\n'),
          ].where((part) => part.trim().isNotEmpty).join('\n\n');
          // Authority can deliver images through an explicit attachment
          // manifest instead of the legacy staged queue. `runtime.describe`
          // negotiates that path before upload; legacy keeps the text-only
          // contract.
          final explicitImages = attachments
              .where(
                (draft) =>
                    draft.isImage && (draft.remotePath?.isNotEmpty == true),
              )
              .map(
                (draft) => RemoteImageAttachment(
                  name: draft.name,
                  path: draft.remotePath!,
                  mime: draft.mediaType,
                ),
              )
              .toList(growable: false);
          // Legacy dashboard `prompt.submit` has no `attachments` field. Images
          // are already staged into the session by `image.attach_bytes` (or
          // `file.attach` for the fallback), so the authority manifest is
          // added only by `submitPrompt` on the authority wire profile.
          _clearComposerForSend();
          _scrollCoordinator.beginStreaming(isNearEnd: _isNearEnd());
          setState(() {
            _streaming = true;
            _gatewayTurnStatus = GatewayTurnStatus(
              kind: 'starting',
              text: context.l10n.starting_hermes,
            );
            _attachmentDrafts.clear();
            _messages.add({
              'role': 'user',
              'content': text,
              if (displayAttachments.isNotEmpty)
                '_display_attachments': displayAttachments,
              'timestamp': _messageTimestampNow(),
            });
            _messages.add({
              'role': 'assistant',
              'content': '',
              'timestamp': _messageTimestampNow(),
              '_gateway_pending_response': true,
            });
            turnAdded = true;
            // The bubbles here belong to this submit: while it runs, the async
            // bridge's copy of a frame it already rendered is a duplicate, not
            // a second delivery to paint.
            _localSubmitActive = true;
          });
          _scheduleStreamingFollow();
          void onEvent(StreamEvent event) {
            _handleDesktopGatewayEvent(event, responseGeneration);
          }

          void markPromptSent() {
            promptSubmitted = true;
            if (mounted && responseGeneration == _responseGeneration) {
              _legacyDesktopPromptSubmitted = true;
              _liveWorkStore?.start();
            }
          }

          try {
            if (testRemotePromptSubmit != null) {
              await testRemotePromptSubmit(
                sessionId: widget.session.id,
                text: prompt,
                onEvent: onEvent,
                onSent: markPromptSent,
              );
            } else {
              await desktopGateway!.submitPrompt(
                sessionId: widget.session.id,
                text: prompt,
                attachments: explicitImages,
                onEvent: onEvent,
                onSent: markPromptSent,
                workingDirectory: widget.projectWorkingDirectory,
              );
            }
          } finally {
            _legacyDesktopPromptSubmitted = false;
            // The submit has settled (or been rejected): the session's stream
            // frames are the bridge's again.
            _localSubmitActive = false;
          }
        },
      );
      if (!mounted || responseGeneration != _responseGeneration) return;
      setState(() {
        final assistant = _lastAssistantMessage();
        if (assistant != null) {
          _markAssistantComplete(assistant);
        }
        _streaming = false;
        _sending = false;
        _gatewayTurnStatus = null;
        _activeResponseTransport = _ResponseTransport.none;
      });
      unawaited(_refreshDeferredHistoryIfIdle());
      unawaited(_resyncLegacyHistoryAfterResume());
      _scheduleScrollTarget(_scrollCoordinator.endStreaming());
      if (_awaitingVoiceReply) {
        _awaitingVoiceReply = false;
        final assistantText = _messages.isNotEmpty
            ? _messages.last['content']?.toString()
            : null;
        if (assistantText != null && assistantText.isNotEmpty) {
          await _speakAssistantText(assistantText);
        }
      }
    } catch (error) {
      if (!mounted || responseGeneration != _responseGeneration) return;
      _scrollCoordinator.cancelStreaming();
      // A reattach resync replaced _messages while this submit was in
      // flight: the server history is now authoritative (it already
      // carries the user prompt and, if the detached turn finished, the
      // reply). Restoring the composer and stripping the local turn would
      // clobber it, so skip the restore and just surface the error state.
      final resyncLanded = _historyGeneration != historyAtSend;
      if (turnAdded && !resyncLanded && !promptSubmitted) {
        if (desktopGateway != null) {
          for (final draft in attachments) {
            final path = draft.remotePath;
            if (path == null || path.isEmpty) continue;
            try {
              await desktopGateway.detachImage(
                sessionId: widget.session.id,
                path: path,
              );
            } catch (_) {
              // The draft is restored below; a failed detach must not mask
              // the original submit error.
            }
          }
        }
        setState(() {
          if (_messages.isNotEmpty &&
              _messages.last['role'] == 'assistant' &&
              (_messages.last['content']?.toString().isEmpty ?? true)) {
            _messages.removeLast();
          }
          if (_messages.isNotEmpty && _messages.last['role'] == 'user') {
            _messages.removeLast();
          }
          _restoreComposerAfterRejectedSend(text);
          _attachmentDrafts
            ..clear()
            ..addAll(attachments);
        });
      }
      _handleSendError(error);
      unawaited(_refreshDeferredHistoryIfIdle());
      unawaited(_resyncLegacyHistoryAfterResume());
    }
  }

  Future<void> _sendRecoverableGatewayMessage({
    required String text,
    required List<AttachmentDraft> attachments,
    required bool speakResponse,
  }) async {
    final turnSession = _turnApplicationSession;
    if (turnSession == null) return;
    try {
      _attachmentDraftService.validateRemoteDrafts(attachments);
    } on AttachmentDraftException catch (error) {
      _showAttachmentError(error.message);
      return;
    }

    _awaitingVoiceReply = speakResponse && _voiceReplyEnabled;
    final responseGeneration = ++_responseGeneration;
    _activeResponseTransport = _ResponseTransport.desktop;
    final staged = <GatewayTurnAttachmentReceipt>[];
    var attachmentCacheReleased = false;
    var displayAttachments = const <MessageAttachmentRef>[];

    void releaseAcceptedAttachmentCache(GatewayTurnRecoveryState state) {
      if (attachmentCacheReleased ||
          state.turnId == null ||
          state.ackUncertain) {
        return;
      }
      attachmentCacheReleased = true;
      unawaited(_attachmentDraftService.removeAll(attachments));
    }

    void onState(GatewayTurnRecoveryState state) {
      releaseAcceptedAttachmentCache(state);
      if (!mounted || responseGeneration != _responseGeneration) return;
      _applyGatewayTurnState(state);
    }

    setState(() {
      _sending = true;
      _gatewayTurnStatus = GatewayTurnStatus(
        kind: 'upload',
        text: context.l10n.preparing_attachments,
      );
    });

    try {
      displayAttachments = await _snapshotDisplayAttachments(attachments);
      for (var index = 0; index < attachments.length; index++) {
        final draft = attachments[index];
        setState(() {
          draft
            ..status = AttachmentDraftStatus.uploading
            ..error = null;
          _gatewayTurnStatus = GatewayTurnStatus(
            kind: 'upload',
            text: context.l10n.uploading(
              index + 1,
              draft.name,
              attachments.length,
            ),
          );
        });
        final dataUrl = await _attachmentDraftService.readDataUrl(draft);
        final receipt = await turnSession.stageAttachment(
          localSessionId: widget.session.id,
          clientAttachmentId: draft.id,
          name: draft.name,
          dataUrl: dataUrl,
          byteLength: draft.byteLength,
          mediaType: draft.mediaType,
          kind: draft.isImage
              ? GatewayTurnAttachmentKind.image
              : GatewayTurnAttachmentKind.file,
        );
        staged.add(receipt);
        if (!mounted || responseGeneration != _responseGeneration) return;
        setState(() => draft.status = AttachmentDraftStatus.attached);
      }
    } catch (error) {
      if (staged.isNotEmpty) {
        try {
          await turnSession.detachAttachments(
            localSessionId: widget.session.id,
            attachments: staged,
          );
        } catch (_) {
          // Closing or quarantining the coordinator also invalidates receipts.
        }
      }
      if (!mounted || responseGeneration != _responseGeneration) return;
      for (final draft in attachments) {
        draft
          ..status = AttachmentDraftStatus.ready
          ..error = null;
      }
      _handleSendError(error);
      unawaited(_refreshDeferredHistoryIfIdle());
      return;
    }

    _clearComposerForSend();
    _scrollCoordinator.beginStreaming(isNearEnd: _isNearEnd());
    setState(() {
      _streaming = true;
      // The optimistic bubbles below belong to this submit until it settles;
      // its frames arrive through the recovery session, not the async bridge.
      _localSubmitActive = true;
      _gatewayTurnStatus = GatewayTurnStatus(
        kind: 'starting',
        text: context.l10n.starting_hermes,
      );
      _attachmentDrafts.clear();
      _messages.add({
        'role': 'user',
        'content': text,
        if (displayAttachments.isNotEmpty)
          '_display_attachments': displayAttachments,
        'timestamp': _messageTimestampNow(),
      });
      _messages.add({
        'role': 'assistant',
        'content': '',
        'timestamp': _messageTimestampNow(),
        '_gateway_pending_response': true,
      });
    });
    _scheduleStreamingFollow();

    try {
      final state = await turnSession.submit(
        localSessionId: widget.session.id,
        text: text,
        attachments: staged,
        onState: onState,
      );
      releaseAcceptedAttachmentCache(state);
      if (!mounted || responseGeneration != _responseGeneration) return;
      _liveWorkStore?.start();
      _applyGatewayTurnState(state);
      unawaited(_refreshContextUsage());
    } catch (error) {
      if (!mounted || responseGeneration != _responseGeneration) return;
      if (gatewayTurnSubmissionWasDefinitelyRejected(error)) {
        setState(() {
          if (_messages.isNotEmpty &&
              _messages.last['role'] == 'assistant' &&
              _messages.last['_gateway_pending_response'] == true) {
            _messages.removeLast();
          }
          if (_messages.isNotEmpty && _messages.last['role'] == 'user') {
            _messages.removeLast();
          }
          _restoreComposerAfterRejectedSend(text);
          for (final draft in attachments) {
            draft
              ..status = AttachmentDraftStatus.ready
              ..error = null;
          }
          _attachmentDrafts
            ..clear()
            ..addAll(attachments);
        });
        _handleSendError(error);
        unawaited(_refreshDeferredHistoryIfIdle());
        return;
      }
      setState(() {
        _gatewayTurnStatus = GatewayTurnStatus(
          kind: 'recovery',
          text: context.l10n.delivery_is_uncertain_recovering_without_resending,
        );
      });
      await _recoverPendingTurn();
    } finally {
      _localSubmitActive = false;
    }
  }

  void _handleDesktopGatewayEvent(StreamEvent event, int responseGeneration) {
    if (!mounted || responseGeneration != _responseGeneration) return;
    _liveWorkStore?.noteGatewayEvent(event.type, event.data);
    if (_gatewayTerminalEventTypes.contains(event.type)) {
      // The turn is over whichever lane carried the frame: a blocking card
      // parked for it can never be answered again, so clear it the way a
      // cancel would — never as a fabricated denial (see
      // [_clearTurnEndBlockingPrompts]). The async bridge carries the same
      // terminal frame; the clear is idempotent.
      _clearTurnEndBlockingPrompts();
    }
    final reasoning = GatewayReasoningUpdate.fromGatewayEvent(
      event.type,
      event.data,
    );
    if (reasoning != null) {
      setState(() {
        _gatewayTurnStatus = const GatewayTurnStatus(
          kind: 'reasoning',
          text: '',
        );
        final assistant = _lastAssistantMessage();
        if (assistant == null) return;
        // `reasoning.available` carries the reply's own opening, not thinking
        // (see GatewayReasoningUpdate.isAnswerPreview); replacing the streamed
        // reasoning with it is the reported "thinking turns into the answer"
        // bug, so that one payload is dropped.
        if (reasoning.mode == GatewayReasoningEventMode.replace &&
            GatewayReasoningUpdate.isAnswerPreview(
              reasoning.text,
              assistant['content']?.toString() ?? '',
            )) {
          return;
        }
        final current = assistant['_gateway_reasoning']?.toString() ?? '';
        assistant['_gateway_reasoning'] = reasoning.applyTo(current);
        assistant['_gateway_reasoning_verbose'] = reasoning.verbose;
      });
      _scheduleStreamingFollow();
      return;
    }
    final turnStatus = GatewayTurnStatus.fromGatewayEvent(
      event.type,
      event.data,
    );
    if (turnStatus != null) {
      setState(() => _gatewayTurnStatus = turnStatus);
      _scheduleStreamingFollow();
      return;
    }
    if (event.type == 'approval.request') {
      _showGatewayApproval(event.data, responseGeneration);
      return;
    }
    if (event.type == 'clarify.request') {
      _queueClarifyPrompt(event.data, responseGeneration);
      return;
    }
    if (event.type == 'clarify.remaining') {
      _reconcileClarifyPrompts(event);
      return;
    }
    if (event.type == 'sudo.request' || event.type == 'secret.request') {
      _queueSensitivePrompt(event, responseGeneration);
      return;
    }
    if (event.type == 'sudo.expire' || event.type == 'secret.expire') {
      _expireSensitivePrompt(event);
      return;
    }
    if (event.type == 'session.reclaimed') {
      _handleGatewaySessionReclaimed(event);
      return;
    }
    if (event.type == 'request.cancel') {
      _cancelGatewayServerRequest(event);
      return;
    }
    if (event.type == 'message.delta') {
      final token = event.data['text']?.toString() ?? '';
      if (token.isEmpty) return;
      setState(() {
        _gatewayTurnStatus = null;
        final assistant = _lastAssistantMessage();
        if (assistant == null) return;
        final current = assistant['content']?.toString() ?? '';
        if (current.isEmpty) _registerMaterializedAssistantMessage();
        final next = '$current$token';
        assistant['content'] = next;
        if (_followLiveTurn &&
            assistant['_gateway_pending_response'] == true) {
          _followStreamedText = next;
        }
      });
      _scheduleStreamingFollow();
      return;
    }
    if (event.type == 'message.interim') {
      final interim = event.data['text']?.toString() ?? '';
      setState(() {
        _gatewayTurnStatus = null;
        final assistant = _lastAssistantMessage();
        if (assistant == null) return;
        final current = assistant['content']?.toString() ?? '';
        final transition = GatewayInterimTransition.resolve(
          currentText: current,
          interimText: interim,
          alreadyStreamed: event.data['already_streamed'] == true,
        );
        if (current.isEmpty && transition.sealedText.isNotEmpty) {
          _registerMaterializedAssistantMessage();
        }
        assistant['content'] = transition.sealedText;
        if (_followLiveTurn &&
            assistant['_gateway_pending_response'] == true) {
          _followStreamedText = transition.sealedText;
        }
        if (transition.startsNewMessage) {
          assistant['_gateway_interim'] = true;
          _markAssistantComplete(assistant);
          _messages.add({
            'role': 'assistant',
            'content': '',
            'timestamp': _messageTimestampNow(),
            '_gateway_pending_response': true,
          });
        }
      });
      _scheduleStreamingFollow();
      return;
    }
    if (event.type == 'message.complete') {
      final completeText =
          event.data['rendered']?.toString() ??
          event.data['text']?.toString() ??
          '';
      setState(() {
        final assistant = _lastAssistantMessage();
        if (assistant != null) {
          _markAssistantComplete(assistant);
          if (completeText.isNotEmpty) {
            final current = assistant['content']?.toString() ?? '';
            if (current.isEmpty) _registerMaterializedAssistantMessage();
            assistant['content'] = completeText;
          }
        }
      });
      if (completeText.isNotEmpty) {
        _scheduleStreamingFollow();
        unawaited(_refreshContextUsage());
      }
      return;
    }
    if (event.type.startsWith('tool.')) {
      _upsertToolProgress(event.data, eventType: event.type);
      return;
    }
    if (event.type.startsWith('subagent.')) {
      _upsertSubagent(event.type, event.data);
    }
  }

  Map<String, dynamic>? _lastAssistantMessage() {
    for (var index = _messages.length - 1; index >= 0; index--) {
      if (_messages[index]['role'] == 'assistant') return _messages[index];
    }
    return null;
  }

  /// Drives the compression bar from `status.update` edges emitted by the
  /// gateway. Manual compression from this screen uses [_compressing]; this
  /// covers a compression started elsewhere (another client or automatic).
  bool _handleCompressionStatusEvent(StreamEvent event) {
    final kind = event.data['kind']?.toString().trim();
    final text = event.data['text']?.toString().trim().toLowerCase();
    if (kind == 'compressing' || kind == 'compacting') {
      if (!_remoteCompressing) {
        setState(() => _remoteCompressing = true);
      }
      return true;
    }
    // `_status_update(sid, 'ready')` sends the bare kind as text, so the
    // clear edge arrives as status/ready rather than kind=ready.
    if (kind == 'compacted' ||
        kind == 'ready' ||
        (kind == 'status' && text == 'ready')) {
      if (_remoteCompressing) {
        setState(() => _remoteCompressing = false);
      }
      return true;
    }
    return false;
  }

  /// The shared client may route this chat by its draft id or its stored
  /// key (a running session attached by the watcher is bound under the stored
  /// key). Both identify this screen; accept either.
  bool _isMySession(String? mobileSessionId) =>
      mobileSessionId == widget.session.id ||
      (_storedSessionId != null && mobileSessionId == _storedSessionId) ||
      mobileSessionId == _storedSessionKey;

  void _handleDesktopAsyncEvent(String mobileSessionId, StreamEvent event) {
    if (!mounted || !_isMySession(mobileSessionId)) return;
    _liveWorkStore?.noteGatewayEvent(event.type, event.data);
    if (event.type == 'status.update' && _handleCompressionStatusEvent(event)) {
      return;
    }
    // A followed turn renders HERE, and its frames arrive on the shared
    // connection rather than on a submit listener this screen owns. The frame
    // a running local submit already rendered is dropped here as its
    // duplicate; a stream frame of a turn this screen neither submitted nor
    // follows is the one signal that a turn is running under an idle screen —
    // it asks for the snapshot that enters the follow (see
    // [_requestExternalTurnFollow]) instead of rendering, because only a
    // resume answer may rebuild a turn.
    if (_isStreamFrameType(event.type)) {
      if (_localSubmitActive) return;
      if (_followLiveTurn) {
        if (_acceptFollowStreamFrame(event)) {
          _handleDesktopGatewayEvent(event, _responseGeneration);
        }
        return;
      }
      _requestExternalTurnFollow();
      return;
    }
    // The same terminal frame arrives twice (prompt.submit's listener and this
    // bridge); a followed turn has no listener of its own, so this is where it
    // learns the turn it was watching is over. Either way the turn is over:
    // blocking cards parked for it are cleared first (see
    // [_clearTurnEndBlockingPrompts]).
    if (_gatewayTerminalEventTypes.contains(event.type)) {
      if (_remoteCompressing) {
        setState(() => _remoteCompressing = false);
      }
      _clearTurnEndBlockingPrompts();
      if (_followLiveTurn) {
        _handleFollowTerminalFrame(event);
        return;
      }
    }
    const interactiveTypes = {
      'approval.request',
      'clarify.request',
      'clarify.remaining',
      'sudo.request',
      'secret.request',
      'request.cancel',
      // Lifecycle teardown is not a "notice": if it falls through to
      // GatewayNotice it is dropped before the reclaimed branch in
      // [_handleDesktopGatewayEvent] can run.
      'session.reclaimed',
    };
    if (interactiveTypes.contains(event.type)) {
      _handleDesktopGatewayEvent(event, _responseGeneration);
      return;
    }
    if (_handlePendingReattachTerminalEvent(event)) return;
    if (event.type == 'notification.show') {
      final notification = GatewayNotification.fromEventData(event.data);
      if (notification == null) return;
      _notifyGatewayNotice(notification);
      _notificationTimers.remove(notification.key)?.cancel();
      setState(() => _gatewayNotifications[notification.key] = notification);
      _scheduleStreamingFollow();
      if (notification.ttl case final ttl?) {
        _notificationTimers[notification.key] = Timer(ttl, () {
          if (!mounted) return;
          setState(() => _gatewayNotifications.remove(notification.key));
          _notificationTimers.remove(notification.key);
        });
      }
      return;
    }
    if (event.type == 'notification.clear') {
      final key = event.data['key']?.toString().trim();
      setState(() {
        if (key == null || key.isEmpty) {
          _gatewayNotifications.clear();
          for (final timer in _notificationTimers.values) {
            timer.cancel();
          }
          _notificationTimers.clear();
        } else {
          _gatewayNotifications.remove(key);
          _notificationTimers.remove(key)?.cancel();
        }
      });
      _scheduleStreamingFollow();
      return;
    }
    if (event.type.startsWith('subagent.')) {
      _upsertSubagent(event.type, event.data);
      return;
    }
    final notice = GatewayNotice.fromGatewayEvent(event.type, event.data);
    if (notice == null) return;
    if (notice.isReview) {
      _upsertReviewNotice(notice);
      return;
    }
    if (_dismissedGatewayNotices.contains(notice.identity)) return;
    if (_gatewayNotices.any((item) => item.identity == notice.identity)) return;
    _notifyBackgroundNotice(notice);
    setState(() {
      _gatewayNotices.add(notice);
      _trimBackgroundNotices();
    });
    _scheduleStreamingFollow();
  }

  /// Fold a `review.summary` frame into the session's single review card.
  ///
  /// The background memory/skill agent reports every pass, and each report
  /// used to add a card of its own — a chat left open long enough ended with a
  /// tail of "Hermes review" cards and no way to clear them. One card now
  /// counts the passes and keeps them as expandable detail. The card sits at
  /// the end of the timeline so it stays the newest thing in the transcript,
  /// and a dismissed one only returns when another pass brings news (the
  /// identity moves with the count, see [GatewayNotice.identity]).
  void _upsertReviewNotice(GatewayNotice incoming) {
    final existing = _gatewayNotices.where((item) => item.isReview).toList();
    final merged = existing.isEmpty
        ? incoming
        : existing.first.withReviewUpdate(incoming);
    final dismissed = _dismissedGatewayNotices.contains(merged.identity);
    if (dismissed && existing.isEmpty) return;
    final unchanged =
        existing.length == 1 &&
        existing.first.identity == merged.identity &&
        identical(_gatewayNotices.last, existing.first);
    if (unchanged) return;
    setState(() {
      _gatewayNotices.removeWhere((item) => item.isReview);
      if (!dismissed) _gatewayNotices.add(merged);
    });
    _scheduleStreamingFollow();
  }

  /// Two completion cards are enough to notice the work; the oldest one is the
  /// least interesting, so it is the one dropped.
  void _trimBackgroundNotices() {
    var excess =
        _gatewayNotices
            .where((item) => item.kind == GatewayNoticeKind.background)
            .length -
        _maxBackgroundNoticeCards;
    if (excess <= 0) return;
    for (final notice in List<GatewayNotice>.from(_gatewayNotices)) {
      if (excess <= 0) break;
      if (notice.kind != GatewayNoticeKind.background) continue;
      _gatewayNotices.remove(notice);
      excess -= 1;
    }
  }

  /// Swipe a notice away. The identity joins the session's dismissed set first,
  /// so the frame that produced it (or a rebuild from the same state) cannot
  /// bring it back.
  void _dismissGatewayNotice(GatewayNotice notice) {
    _dismissedGatewayNotices.add(notice.identity);
    setState(() {
      _gatewayNotices.removeWhere((item) => item.identity == notice.identity);
    });
    _scheduleStreamingFollow();
  }

  bool _handlePendingReattachTerminalEvent(StreamEvent event) {
    if (!_gatewayTerminalEventTypes.contains(event.type)) return false;
    // Active turns receive terminal events through prompt.submit. The async
    // bridge intentionally duplicates only these frames so detached legacy
    // recovery can still observe them after reconnect.
    if (!_pendingReattachResync) return true;

    final rawError = event.data['error'] ?? event.data['message'];
    final error = rawError?.toString().trim() ?? '';
    final failed = _terminalFrameReportsFailure(event);
    if (failed) {
      _clearPendingReattachResync();
      setState(() {
        _sending = false;
        _streaming = false;
        _gatewayTurnStatus = null;
      });
      final messenger = ScaffoldMessenger.of(context);
      messenger
        ..removeCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(
              error.isEmpty
                  ? context.l10n.the_detached_reply_failed
                  : context.l10n.the_detached_reply_failed_2(error),
            ),
            persist: false,
          ),
        );
      return true;
    }

    // A success event says history should now contain the durable terminal
    // row. Fetch immediately, but let the row-ID watermark remain the sole
    // completion authority in case persistence trails the event slightly.
    _requestImmediateReattachResync();
    return true;
  }

  /// Whether a stream frame may be applied to the projected row.
  ///
  /// The socket already gates frames by this watermark, but one frame can pass
  /// it and still reach this screen twice (a second registration, or a replayed
  /// frame overlapping a live one), so the same rule is applied where the text
  /// is written. Frames scoped to a turn are gated inside that turn's own
  /// numbering, matching the transport; a frame with no `seq` has no ordering
  /// contract to violate and always passes.
  bool _acceptFollowStreamFrame(StreamEvent event) {
    final seq = event.seq;
    if (seq == null) return true;
    // This screen only ever renders its own chat's frames, so the turn is all
    // that separates two numbering domains.
    final scope = event.turnId ?? '';
    if (seq <= (_followStreamSeq[scope] ?? 0)) return false;
    _followStreamSeq[scope] = seq;
    return true;
  }

  /// Settles a followed turn on its terminal frame.
  ///
  /// A followed turn has no submit listener of this screen's own, so this frame
  /// is the only end-of-turn signal it gets: the status bar, the projected row
  /// and the replayable snapshot all go with it, and the committed rows take
  /// the transcript back (see [_exitFollowMode]). A turn that FAILED says so
  /// first, with the same notice the detached-turn recovery shows.
  ///
  /// A pending legacy reattach watches the SAME terminal frame, and this branch
  /// is the one that consumes it ([_handleDesktopAsyncEvent] returns here before
  /// the resync ever sees it). The two cannot both run their own history fetch:
  /// the reconcile that follows a replacement is written for the turn on screen,
  /// and the resync's retry tick would keep pulling a transcript this follow
  /// already re-read. So the follow's exit is the capture — it is cleared FIRST,
  /// because [_fetchMessages] refuses to run while a resync is pending, and the
  /// exit's own refetch is exactly the read that resync was waiting for; left
  /// armed, it would both suppress that read and schedule a second one.
  void _handleFollowTerminalFrame(StreamEvent event) {
    if (_terminalFrameReportsFailure(event)) {
      final rawError = event.data['error'] ?? event.data['message'];
      final error = rawError?.toString().trim() ?? '';
      ScaffoldMessenger.of(context)
        ..removeCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(
              error.isEmpty
                  ? context.l10n.the_detached_reply_failed
                  : context.l10n.the_detached_reply_failed_2(error),
            ),
            persist: false,
          ),
        );
    }
    if (_pendingReattachResync) _clearPendingReattachResync();
    _exitFollowMode();
  }

  void _upsertSubagent(String eventType, Map<String, dynamic> data) {
    final update = GatewaySubagentActivity.fromGatewayEvent(eventType, data);
    if (update == null || !mounted) return;
    setState(() {
      final index = _subagentActivities.indexWhere(
        (activity) => activity.id == update.id,
      );
      if (index < 0) {
        _subagentActivities.add(update);
      } else {
        _subagentActivities[index] = _subagentActivities[index].merge(update);
      }
      if (!update.isComplete) {
        _gatewayTurnStatus = GatewayTurnStatus(
          kind: 'subagent',
          text: context.l10n.delegated_task(update.goal),
        );
      }
    });
    _scheduleStreamingFollow();
  }

  Future<void> _respondToGatewayApproval(
    String choice, {
    String? requestId,
  }) async {
    final handled =
        await _turnApplicationSession?.tryRespondToApproval(
          sessionId: widget.session.id,
          choice: choice,
          requestId: requestId,
        ) ??
        false;
    if (handled) return;
    final gateway = _desktopGateway;
    if (gateway == null) {
      throw StateError('The Desktop gateway session is no longer connected');
    }
    await gateway.respondToApproval(
      sessionId: widget.session.id,
      choice: choice,
      serverRequestId: requestId,
    );
  }

  /// Answers approvals that notification actions left pending for this
  /// connection. Entries are removed only after the gateway confirms the
  /// answer: a cold start (no route-local session yet) or a throw keeps the
  /// tap pending for a later retry instead of losing it.
  void _consumePendingNotificationApproval() {
    final mine = [
      for (final approval in pendingNotificationApprovals.value)
        if (approval.connectionId == widget.connection.id &&
            approval.sessionId == widget.session.id)
          approval,
    ];
    for (final approval in mine) {
      final age = approval.createdAt == null
          ? Duration.zero
          : DateTime.now().difference(approval.createdAt!);
      if (age > const Duration(minutes: 5)) {
        // The gateway already withdrew it; retrying on every chat open would
        // only throw and leave a ghost entry in memory.
        removePendingNotificationApproval(approval);
        continue;
      }
      unawaited(_answerPendingNotificationApproval(approval));
    }
  }

  /// Approvals whose answer is in flight, so a notifier change cannot
  /// dispatch the same request twice.
  final Set<String> _answeringPendingApprovals = {};

  Future<void> _answerPendingNotificationApproval(
    PendingNotificationApproval approval,
  ) async {
    final key =
        '${approval.connectionId}|${approval.sessionId}|${approval.requestId}';
    if (_answeringPendingApprovals.contains(key)) return;
    _answeringPendingApprovals.add(key);
    try {
      // The normal approval path: route-local turn session first, then the
      // desktop gateway. A throw means the route-local gateway is not up
      // yet (cold start/reconnect) — keep the entry and retry later.
      await _respondToGatewayApproval(
        approval.choice,
        requestId: approval.requestId,
      );
      removePendingNotificationApproval(approval);
    } catch (_) {
      // Unresolved, not answered: keep the entry for a later retry.
    } finally {
      _answeringPendingApprovals.remove(key);
    }
  }

  Future<void> _respondToGatewayClarify({
    required String requestId,
    required String answer,
    String? questionId,
  }) async {
    final handled =
        await _turnApplicationSession?.tryRespondToClarify(
          requestId: requestId,
          answer: answer,
          questionId: questionId,
        ) ??
        false;
    if (handled) return;
    final gateway = _desktopGateway;
    if (gateway == null) {
      throw StateError('The Desktop gateway session is no longer connected');
    }
    await gateway.respondToClarify(
      requestId: requestId,
      answer: answer,
      questionId: questionId,
    );
  }

  Future<void> _respondToGatewaySudo({
    required String requestId,
    required String password,
  }) async {
    final handled =
        await _turnApplicationSession?.tryRespondToSudo(
          requestId: requestId,
          password: password,
        ) ??
        false;
    if (handled) return;
    final gateway = _desktopGateway;
    if (gateway == null) {
      throw StateError('The Desktop gateway session is no longer connected');
    }
    await gateway.respondToSudo(requestId: requestId, password: password);
  }

  Future<void> _respondToGatewaySecret({
    required String requestId,
    required String value,
  }) async {
    final handled =
        await _turnApplicationSession?.tryRespondToSecret(
          requestId: requestId,
          value: value,
        ) ??
        false;
    if (handled) return;
    final gateway = _desktopGateway;
    if (gateway == null) {
      throw StateError('The Desktop gateway session is no longer connected');
    }
    await gateway.respondToSecret(requestId: requestId, value: value);
  }

  bool _ownsGatewayApproval(String requestId) {
    final turnSession = _turnApplicationSession;
    if (turnSession != null &&
        turnSession.ownsApprovalRequest(
          sessionId: widget.session.id,
          requestId: requestId,
        )) {
      return true;
    }
    return _desktopGateway?.ownsApprovalRequest(
          widget.session.id,
          requestId: requestId,
        ) ??
        false;
  }

  void _showGatewayApproval(
    Map<String, dynamic> eventData,
    int responseGeneration, {
    bool fromRegistry = false,
  }) {
    if (_approvalDialogOpen) return;
    final request = GatewayApprovalRequest.fromEventData(eventData);
    final rawServerRequestId = eventData['server_request_id']
        ?.toString()
        .trim();
    final serverRequestId = rawServerRequestId?.isEmpty == true
        ? null
        : rawServerRequestId;
    _approvalDialogOpen = true;
    _activeApprovalServerRequestId = serverRequestId;

    WidgetsBinding.instance.addPostFrameCallback((_) async {
      final wasCancelledBeforeOpen =
          serverRequestId != null &&
          _cancelledInteractiveRequestIds.remove(serverRequestId);
      if (!mounted ||
          responseGeneration != _responseGeneration ||
          wasCancelledBeforeOpen ||
          _approvalTurnEndDismissed) {
        _approvalTurnEndDismissed = false;
        _approvalDialogOpen = false;
        _activeApprovalServerRequestId = null;
        return;
      }
      if (!fromRegistry &&
          serverRequestId != null &&
          !_ownsGatewayApproval(serverRequestId)) {
        _approvalDialogOpen = false;
        _activeApprovalServerRequestId = null;
        return;
      }
      if (_desktopGateway == null && _turnApplicationSession == null) {
        _approvalDialogOpen = false;
        _activeApprovalServerRequestId = null;
        return;
      }

      _approvalRouteOpen = true;
      final responded = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (dialogContext) => GatewayApprovalDialog(
          request: request,
          onRespond: (choice) => _respondToGatewayApproval(
            choice.wireValue,
            requestId: serverRequestId,
          ),
        ),
      );
      _approvalRouteOpen = false;
      _approvalDialogOpen = false;
      final wasCancelled =
          serverRequestId != null &&
          _cancelledInteractiveRequestIds.remove(serverRequestId);
      final turnEndDismissed = _approvalTurnEndDismissed;
      _approvalTurnEndDismissed = false;
      _activeApprovalServerRequestId = null;
      _drainClarifyPromptQueue();
      _drainSensitivePromptQueue();
      // A second approval for this session is queued in the registry while the
      // first dialog is open; the client dispatches it the moment the first is
      // answered, but `_approvalDialogOpen` (still true at that instant) drops
      // that event. Re-check the registry now that the guard is clear.
      _onPendingPromptsChanged();

      // System Back is treated as a denial. This prevents a dismissed mobile
      // dialog from leaving the gateway turn blocked indefinitely. A gateway
      // cancellation closes the same route but must not emit a late denial.
      if (responded != true &&
          !wasCancelled &&
          !turnEndDismissed &&
          mounted &&
          responseGeneration == _responseGeneration) {
        try {
          await _respondToGatewayApproval(
            GatewayApprovalChoice.deny.wireValue,
            requestId: serverRequestId,
          );
        } catch (error) {
          if (!mounted) return;
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(context.l10n.could_not_deny_the_command(error)),
              backgroundColor: Colors.orange,
            ),
          );
        }
      }
    });
  }

  void _queueSensitivePrompt(StreamEvent event, int responseGeneration) {
    final kind = event.type == 'sudo.request'
        ? GatewaySensitivePromptKind.sudo
        : GatewaySensitivePromptKind.secret;
    final request = GatewaySensitivePromptRequest.fromEventData(
      kind: kind,
      data: event.data,
      l10n: context.l10n,
    );
    if (request == null) return;
    final duplicate =
        _expiredSensitivePromptIds.contains(request.requestId) ||
        _activeSensitivePrompt?.request.requestId == request.requestId ||
        _sensitivePromptQueue.any(
          (pending) => pending.request.requestId == request.requestId,
        );
    if (duplicate) return;
    _sensitivePromptQueue.add(
      _PendingSensitivePrompt(request, responseGeneration),
    );
    _drainSensitivePromptQueue();
  }

  void _drainSensitivePromptQueue() {
    if (!mounted ||
        _approvalDialogOpen ||
        _activeClarifyPrompt != null ||
        _activeSensitivePrompt != null ||
        _sensitivePromptQueue.isEmpty) {
      return;
    }
    final pending = _sensitivePromptQueue.removeAt(0);
    _activeSensitivePrompt = pending;

    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted ||
          pending.responseGeneration != _responseGeneration ||
          _expiredSensitivePromptIds.contains(pending.request.requestId) ||
          _activeSensitivePrompt?.request.requestId !=
              pending.request.requestId) {
        _expiredSensitivePromptIds.remove(pending.request.requestId);
        _activeSensitivePrompt = null;
        _drainSensitivePromptQueue();
        return;
      }
      final desktopGateway = _desktopGateway;
      if (desktopGateway == null) {
        _activeSensitivePrompt = null;
        _drainSensitivePromptQueue();
        return;
      }

      _sensitivePromptRouteOpen = true;
      final result = await showDialog<GatewaySensitivePromptDialogResult>(
        context: context,
        barrierDismissible: true,
        builder: (_) => GatewaySensitivePromptDialog(
          request: pending.request,
          onRespond: (value) => switch (pending.request.kind) {
            GatewaySensitivePromptKind.sudo => _respondToGatewaySudo(
              requestId: pending.request.requestId,
              password: value,
            ),
            GatewaySensitivePromptKind.secret => _respondToGatewaySecret(
              requestId: pending.request.requestId,
              value: value,
            ),
          },
        ),
      );
      _sensitivePromptRouteOpen = false;
      _expiredSensitivePromptIds.remove(pending.request.requestId);

      if (_activeSensitivePrompt?.request.requestId ==
          pending.request.requestId) {
        _activeSensitivePrompt = null;
      }
      if (result == null &&
          mounted &&
          pending.responseGeneration == _responseGeneration) {
        try {
          switch (pending.request.kind) {
            case GatewaySensitivePromptKind.sudo:
              await _respondToGatewaySudo(
                requestId: pending.request.requestId,
                password: '',
              );
              break;
            case GatewaySensitivePromptKind.secret:
              await _respondToGatewaySecret(
                requestId: pending.request.requestId,
                value: '',
              );
              break;
          }
        } catch (_) {
          // The request may have expired while the route was closing. Never
          // include a sensitive value in an error message or diagnostic.
        }
      }
      _drainClarifyPromptQueue();
      _drainSensitivePromptQueue();
    });
  }

  void _expireSensitivePrompt(StreamEvent event) {
    final requestId = event.data['request_id']?.toString().trim() ?? '';
    if (requestId.isEmpty) return;
    _expireSensitivePromptById(requestId);
  }

  void _expireSensitivePromptById(String requestId) {
    _expiredSensitivePromptIds.add(requestId);
    _sensitivePromptQueue.removeWhere(
      (pending) => pending.request.requestId == requestId,
    );
    if (_activeSensitivePrompt?.request.requestId == requestId &&
        _sensitivePromptRouteOpen) {
      Navigator.of(
        context,
        rootNavigator: true,
      ).pop(GatewaySensitivePromptDialogResult.expired);
    } else if (_activeSensitivePrompt?.request.requestId != requestId) {
      _expiredSensitivePromptIds.remove(requestId);
    }
  }

  /// The turn-end clear: a blocking card parked when its turn ends can never
  /// be answered — the wait died with the turn — so it is closed the way a
  /// `request.cancel` closes it: no late response is fabricated (neither the
  /// deny a back-dismissed approval would send nor the empty-value skip a
  /// dismissed sudo/secret dialog would), and sensitive prompts drain like an
  /// expiry. Mirrors the desktop's `message.complete` prompt clear; a live
  /// clarify is deliberately left alone, exactly as it is there.
  void _clearTurnEndBlockingPrompts() {
    // The turn is over: nothing it asked for can still be answered. Dropping
    // the registry entries here is what keeps a card answered on another
    // surface (no cross-client cancel) from reappearing on the next chat mount
    // and blocking the composer forever.
    _desktopGateway?.dismissPromptsForSession(widget.session.id);
    // Clarify is a dialog like approval: keeping it after its registry entry
    // vanished would let the user answer into an id the server has forgotten.
    final clarify = _activeClarifyPrompt;
    if (clarify != null) {
      _cancelledInteractiveRequestIds.add(clarify.request.requestId);
      _clarifyPromptQueue.clear();
      if (_clarifyPromptRouteOpen) {
        Navigator.of(context, rootNavigator: true).pop(false);
      }
    }
    if (_approvalDialogOpen || _approvalRouteOpen) {
      _approvalTurnEndDismissed = true;
      final approvalId = _activeApprovalServerRequestId;
      if (approvalId != null) {
        _cancelledInteractiveRequestIds.add(approvalId);
      }
      if (_approvalRouteOpen) {
        Navigator.of(context, rootNavigator: true).pop(false);
      }
    }
    final active = _activeSensitivePrompt;
    if (active != null) {
      _expireSensitivePromptById(active.request.requestId);
    }
    for (final pending in List.of(_sensitivePromptQueue)) {
      _expireSensitivePromptById(pending.request.requestId);
    }
  }

  void _cancelGatewayServerRequest(StreamEvent event) {
    final requestId = event.data['id']?.toString().trim() ?? '';
    final method = event.data['method']?.toString().trim() ?? '';
    if (requestId.isEmpty) return;

    if (method == 'sudo' || method == 'secret') {
      _expireSensitivePrompt(
        StreamEvent(type: '$method.expire', data: {'request_id': requestId}),
      );
      return;
    }

    _cancelledInteractiveRequestIds.add(requestId);
    if (method == 'clarify') {
      _clarifyPromptQueue.removeWhere(
        (pending) => pending.request.requestId == requestId,
      );
      if (_activeClarifyPrompt?.request.requestId == requestId &&
          _clarifyPromptRouteOpen) {
        Navigator.of(context, rootNavigator: true).pop(false);
      } else if (_activeClarifyPrompt?.request.requestId != requestId) {
        _cancelledInteractiveRequestIds.remove(requestId);
      }
      return;
    }

    if (method == 'approval') {
      if (_activeApprovalServerRequestId == requestId && _approvalRouteOpen) {
        Navigator.of(context, rootNavigator: true).pop(false);
      } else if (_activeApprovalServerRequestId != requestId) {
        _cancelledInteractiveRequestIds.remove(requestId);
      }
    }
  }

  void _reconcileClarifyPrompts(StreamEvent event) {
    final requestId = event.data['id']?.toString().trim() ?? '';
    final rawRemaining = event.data['remaining'];
    if (requestId.isEmpty || rawRemaining is! List) return;
    final remaining = rawRemaining.map((value) => value.toString()).toSet();
    _clarifyPromptQueue.removeWhere(
      (pending) =>
          pending.request.requestId == requestId &&
          !remaining.contains(pending.request.questionId),
    );
    final active = _activeClarifyPrompt;
    if (active?.request.requestId != requestId ||
        remaining.contains(active?.request.questionId)) {
      return;
    }
    _cancelledInteractiveRequestIds.add(requestId);
    if (_clarifyPromptRouteOpen) {
      Navigator.of(context, rootNavigator: true).pop(false);
    } else {
      _activeClarifyPrompt = null;
      _cancelledInteractiveRequestIds.remove(requestId);
      _drainClarifyPromptQueue();
    }
  }

  void _queueClarifyPrompt(
    Map<String, dynamic> eventData,
    int responseGeneration,
  ) {
    final requests = GatewayClarifyRequest.fromEventDataList(eventData);
    if (requests.isEmpty) return;
    for (final request in requests) {
      final duplicate =
          _activeClarifyPrompt?.request.identityKey == request.identityKey ||
          _clarifyPromptQueue.any(
            (pending) => pending.request.identityKey == request.identityKey,
          );
      if (duplicate) continue;
      _clarifyPromptQueue.add(
        _PendingClarifyPrompt(request, responseGeneration),
      );
    }
    _drainClarifyPromptQueue();
  }

  void _drainClarifyPromptQueue() {
    if (!mounted ||
        _approvalDialogOpen ||
        _activeSensitivePrompt != null ||
        _activeClarifyPrompt != null ||
        _clarifyPromptQueue.isEmpty) {
      return;
    }
    final pending = _clarifyPromptQueue.removeAt(0);
    _activeClarifyPrompt = pending;

    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted ||
          pending.responseGeneration != _responseGeneration ||
          _cancelledInteractiveRequestIds.remove(pending.request.requestId) ||
          _activeClarifyPrompt?.request.identityKey !=
              pending.request.identityKey) {
        _activeClarifyPrompt = null;
        _drainSensitivePromptQueue();
        _drainClarifyPromptQueue();
        return;
      }
      final desktopGateway = _desktopGateway;
      if (desktopGateway == null) {
        _activeClarifyPrompt = null;
        _drainSensitivePromptQueue();
        _drainClarifyPromptQueue();
        return;
      }

      _clarifyPromptRouteOpen = true;
      final responded = await showDialog<bool>(
        context: context,
        barrierDismissible: true,
        builder: (_) => GatewayClarifyDialog(
          request: pending.request,
          onRespond: (answer) => _respondToGatewayClarify(
            requestId: pending.request.requestId,
            questionId: pending.request.questionId,
            answer: answer,
          ),
        ),
      );
      _clarifyPromptRouteOpen = false;
      final wasCancelled = _cancelledInteractiveRequestIds.remove(
        pending.request.requestId,
      );
      if (_activeClarifyPrompt?.request.identityKey ==
          pending.request.identityKey) {
        _activeClarifyPrompt = null;
      }

      // System Back or a barrier dismiss maps to the official empty answer,
      // matching Hermes Desktop's Skip behavior. Batch questions skip
      // per-question so the remaining questions can still be answered. A
      // gateway cancellation closes the same route without answering it.
      if (responded != true &&
          !wasCancelled &&
          mounted &&
          pending.responseGeneration == _responseGeneration) {
        try {
          await _respondToGatewayClarify(
            requestId: pending.request.requestId,
            questionId: pending.request.questionId,
            answer: '',
          );
        } catch (_) {
          if (!mounted) return;
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(context.l10n.could_not_skip_the_hermes_question),
              backgroundColor: Colors.orange,
            ),
          );
        }
      }
      _drainSensitivePromptQueue();
      _drainClarifyPromptQueue();
    });
  }

  Future<void> _stopResponse() async {
    if (!_streaming) return;
    // A followed turn is not this screen's submission, so there is no local
    // transport to cancel: the stop takes the gateway's interrupt channel and
    // ends the follow with it. Reporting "no active gateway turn" here would be
    // exactly wrong — the followed turn IS the active one.
    if (_followLiveTurn) {
      await _stopFollowedTurn();
      return;
    }

    final transport = _activeResponseTransport;
    final activeClientTurnId = _activeClientTurnId;
    _stopResponseInFlight = true;
    ++_responseGeneration;
    _scrollCoordinator.cancelStreaming();
    setState(() {
      _streaming = false;
      _sending = false;
      _gatewayTurnStatus = null;
      _awaitingVoiceReply = false;
      _activeResponseTransport = _ResponseTransport.none;
      _activeClientTurnId = null;
      if (_messages.isNotEmpty &&
          _messages.last['role'] == 'assistant' &&
          (_messages.last['content']?.toString().isEmpty ?? true)) {
        _messages.removeLast();
      }
    });

    try {
      GatewayTurnRecoveryState? interruptedTurnState;
      bool interrupted;
      switch (transport) {
        case _ResponseTransport.rest:
          interrupted = await _gateway.cancelActiveMessage();
        case _ResponseTransport.desktop:
          if (_turnApplicationSession != null && activeClientTurnId != null) {
            // Keep the authoritative terminal state from the interrupt so
            // the partial assistant message gets the real final content
            // + terminal markers instead of whatever streamed before the
            // stop. Previously only .status was read for the snackbar and
            // the state was discarded: navigating away before the next
            // resume left truncated text displayed as if complete.
            final state = await _turnApplicationSession!.interrupt(
              localSessionId: widget.session.id,
              clientTurnId: activeClientTurnId,
            );
            interruptedTurnState = state;
            interrupted = state.status?.isTerminal == true;
          } else {
            interrupted =
                await _desktopGateway?.interruptPrompt(
                  sessionId: widget.session.id,
                ) ??
                false;
          }
        case _ResponseTransport.none:
          interrupted = false;
      }
      if (!mounted) return;
      if (interruptedTurnState != null) {
        // Route through the shared apply path (idempotent): the terminal
        // state updates the message content/markers and clears the
        // pending-response flag exactly as a live terminal event would.
        _applyGatewayTurnState(interruptedTurnState);
      } else if (interrupted) {
        setState(() {
          final assistant = _lastAssistantMessage();
          if (assistant != null) {
            _markAssistantComplete(assistant);
          }
        });
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            interrupted
                ? context.l10n.response_stopped
                : context
                      .l10n
                      .response_closed_locally_no_active_gateway_turn_was_found,
          ),
        ),
      );
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            context.l10n.response_closed_locally_gateway_stop_failed(error),
          ),
          backgroundColor: Colors.orange,
          duration: const Duration(seconds: 6),
        ),
      );
    } finally {
      _stopResponseInFlight = false;
      unawaited(_refreshDeferredHistoryIfIdle());
    }
  }

  /// Stops a turn this screen is only FOLLOWING.
  ///
  /// Best effort on the wire, unconditional on screen. The interrupt goes to
  /// the same `session.interrupt` the desktop transport uses; its outcome is
  /// swallowed because an unreachable socket says nothing about the server
  /// turn — the next resume snapshot reports that turn again. What matters is
  /// that the follow ends: leaving it would strand a status bar and a stop
  /// button over a turn whose frames this screen can no longer receive.
  ///
  /// `_responseGeneration` is deliberately NOT bumped: the followed turn has no
  /// generation-bound listener of its own, while a local submit running beside
  /// it (this screen submitted the same turn) does, and invalidating it would
  /// strand that submit's stream mid-reply.
  Future<void> _stopFollowedTurn() async {
    _stopResponseInFlight = true;
    try {
      final gateway = _desktopGateway;
      if (gateway != null) {
        try {
          await gateway.interruptPrompt(sessionId: widget.session.id);
        } catch (_) {
          // Swallowed on purpose: see the contract above.
        }
      }
    } finally {
      _stopResponseInFlight = false;
      if (mounted) _exitFollowMode();
      unawaited(_refreshDeferredHistoryIfIdle());
    }
  }

  /// Clears the composer and its stored draft at the same boundary, so a
  /// process kill right after sending cannot resurrect the sent prompt.
  void _clearComposerForSend() {
    _textController.clear();
    unawaited(
      ComposerDraftStore.save(
        connectionId: widget.connection.id,
        sessionId: widget.session.id,
        text: '',
      ),
    );
  }

  /// A definite send rejection: put the text back into the composer and the
  /// store so the user does not lose what they typed.
  void _restoreComposerAfterRejectedSend(String text) {
    if (text.trim().isEmpty) return;
    _textController.text = text;
    _textController.selection = TextSelection.collapsed(offset: text.length);
    unawaited(
      ComposerDraftStore.save(
        connectionId: widget.connection.id,
        sessionId: widget.session.id,
        text: text,
      ),
    );
  }

  void _handleSendError(Object e, {bool removePendingUserMessage = false}) {
    _scrollCoordinator.cancelStreaming();
    setState(() {
      _sending = false;
      _streaming = false;
      _gatewayTurnStatus = null;
      _activeResponseTransport = _ResponseTransport.none;
      _awaitingVoiceReply = false;
      if (removePendingUserMessage &&
          _messages.isNotEmpty &&
          _messages.last['role'] == 'user') {
        _messages.removeLast();
      }
    });

    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(context.l10n.send_failed(e)),
          backgroundColor: Colors.orange,
          duration: const Duration(seconds: 6),
        ),
      );
    }
  }

  void _upsertToolProgress(
    Map<String, dynamic> progress, {
    String eventType = 'tool.start',
  }) {
    final update = GatewayToolActivity.fromGatewayEvent(eventType, progress);
    if (update == null) return;
    setState(() {
      var idx = update.toolId == null
          ? -1
          : _toolActivities.indexWhere(
              (activity) => activity.toolId == update.toolId,
            );
      if (idx < 0) {
        idx = _toolActivities.lastIndexWhere(
          (activity) =>
              !activity.isTerminal &&
              activity.name.toLowerCase() == update.name.toLowerCase(),
        );
      }
      if (idx >= 0) {
        _toolActivities[idx] = _toolActivities[idx].merge(update);
      } else {
        _toolActivities.add(update);
      }
      _gatewayTurnStatus = GatewayTurnStatus(
        kind: 'tool',
        text: update.isTerminal
            ? '${update.displayName}: ${update.statusLabel.toLowerCase()}'
            : context.l10n.using(update.displayName),
      );
    });

    _scheduleStreamingFollow();
  }

  bool get _transcriptLoadBlocksComposer =>
      _loading &&
      _desktopGateway == null &&
      _turnApplicationSession == null &&
      widget.testRemotePromptSubmit == null;

  ChatConnectionStatus get _chatConnectionStatus {
    if (_desktopGateway == null) {
      if (_loading) return ChatConnectionStatus.connecting;
      return _error == null
          ? ChatConnectionStatus.connected
          : ChatConnectionStatus.offline;
    }
    return switch (_desktopConnectionState) {
      DesktopConnectionState.connected => ChatConnectionStatus.connected,
      DesktopConnectionState.connecting => ChatConnectionStatus.connecting,
      DesktopConnectionState.reconnecting => ChatConnectionStatus.reconnecting,
      DesktopConnectionState.disconnected => ChatConnectionStatus.offline,
    };
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        centerTitle: false,
        title: Text(
          widget.session.title.trim().isEmpty
              ? context.l10n.untitled_chat
              : widget.session.title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: Theme.of(context).textTheme.titleMedium,
        ),
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(48),
          child: ChatContextHeader(
            projectName: _projectName,
            model: _sessionModel ?? widget.session.model,
            reasoningEffort: _sessionReasoningEffort ?? 'default',
            connectionLabel: widget.connection.label,
            connectionStatus: _chatConnectionStatus,
          ),
        ),
        actions: [
          if ((_desktopGateway != null || widget.testYoloToggle != null) &&
              _yoloKnown)
            Padding(
              padding: const EdgeInsets.only(right: 4),
              child: IconButton(
                key: const ValueKey('chat-yolo-button'),
                tooltip: context.l10n.yolo_mode,
                onPressed: _yoloBusy ? null : () => unawaited(_toggleYolo()),
                icon: Icon(
                  _yoloEnabled ? Icons.bolt : Icons.bolt_outlined,
                  color: _yoloEnabled
                      ? Theme.of(context).colorScheme.tertiary
                      : null,
                ),
              ),
            ),
          if (_streaming)
            Padding(
              padding: EdgeInsets.only(right: 8),
              child: Row(
                children: [
                  SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                  SizedBox(width: 8),
                  Text(context.l10n.responding, style: TextStyle(fontSize: 13)),
                ],
              ),
            )
          else
            PopupMenuButton<String>(
              tooltip: context.l10n.chat_actions,
              onSelected: (action) {
                if (action == 'compress') unawaited(_confirmCompress());
                if (action == 'refresh' && !_pendingReattachResync) {
                  _fetchMessages();
                }
                if (action == 'export') _exportConversation();
              },
              itemBuilder: (_) => [
                PopupMenuItem(
                  key: const Key('chat-compress-menu-item'),
                  value: 'compress',
                  enabled: _canCompress,
                  child: ListTile(
                    leading: _compressing
                        ? const SizedBox.square(
                            dimension: 20,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.compress),
                    title: Text(context.l10n.compress_context),
                  ),
                ),
                PopupMenuItem(
                  value: 'refresh',
                  enabled: !_pendingReattachResync,
                  child: ListTile(
                    leading: Icon(Icons.refresh),
                    title: Text(context.l10n.refresh),
                  ),
                ),
                PopupMenuItem(
                  value: 'export',
                  child: ListTile(
                    leading: Icon(Icons.ios_share_outlined),
                    title: Text(context.l10n.export_share),
                  ),
                ),
              ],
            ),
        ],
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: Responsive.isTablet(context) ? 800 : double.infinity,
          ),
          child: Column(
            children: [
              for (final notification in _gatewayNotifications.values)
                _buildGatewayNotification(notification),
              if (_yoloEnabled)
                Material(
                  key: const ValueKey('yolo-banner'),
                  color: Theme.of(context).colorScheme.tertiaryContainer,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 6,
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.bolt,
                          size: 14,
                          color: Theme.of(
                            context,
                          ).colorScheme.onTertiaryContainer,
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            context.l10n.yolo_banner,
                            style: Theme.of(context).textTheme.labelSmall
                                ?.copyWith(
                                  color: Theme.of(
                                    context,
                                  ).colorScheme.onTertiaryContainer,
                                ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              if (_legacyTransportFallback)
                Container(
                  key: const ValueKey('legacy-transport-notice'),
                  width: double.infinity,
                  color: Theme.of(context).colorScheme.tertiaryContainer,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 10,
                  ),
                  child: Text(
                    _stockGatewayFallback
                        ? context
                              .l10n
                              .this_server_doesn_t_offer_background_recovery_chats_run_live
                        : context
                              .l10n
                              .background_recovery_unavailable_legacy_transport,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.onTertiaryContainer,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              Expanded(
                child: LayoutBuilder(
                  builder: (context, viewport) {
                    final slashOpen = _slashDropdownVisible;
                    final slashMax = (viewport.maxHeight * 0.4)
                        .clamp(0.0, 180.0)
                        .toDouble();
                    final slashHeight = slashOpen ? slashMax : 0.0;
                    return Column(
                      children: [
                        Expanded(
                          child: Stack(
                            children: [
                              Positioned.fill(child: _buildBody()),
                              if (_endAffordanceController.isVisible)
                                Positioned(
                                  right: 12,
                                  bottom: 12,
                                  child: ChatEndAffordance(
                                    newMessageCount:
                                        _endAffordanceController.newMessageCount,
                                    onPressed: _goToEnd,
                                  ),
                                ),
                            ],
                          ),
                        ),
                        if (slashOpen)
                          ConstrainedBox(
                            constraints: BoxConstraints(maxHeight: slashHeight),
                            child: SlashCommandDropdown(
                              controller: _slashController,
                              onSelected: _applySlashCommand,
                            ),
                          ),
                        _buildInputBar(
                          availableHeight: viewport.maxHeight - slashHeight,
                        ),
                      ],
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildGatewayNotification(GatewayNotification notification) {
    final scheme = Theme.of(context).colorScheme;
    final color = switch (notification.level) {
      GatewayNotificationLevel.success => Colors.green,
      GatewayNotificationLevel.warning => Colors.orange,
      GatewayNotificationLevel.error => scheme.error,
      GatewayNotificationLevel.info => scheme.primary,
    };
    return MaterialBanner(
      backgroundColor: color.withValues(alpha: 0.12),
      leading: Icon(Icons.notifications_outlined, color: color),
      content: SelectionArea(child: Text(notification.text)),
      actions: [
        TextButton(
          onPressed: () {
            _notificationTimers.remove(notification.key)?.cancel();
            setState(() => _gatewayNotifications.remove(notification.key));
          },
          child: Text(context.l10n.dismiss),
        ),
      ],
    );
  }

  Widget _buildInputBar({required double availableHeight}) {
    // The composer pill collapses its outer insets while the IME is open, so
    // the fixed control budget still holds at 320–344 dp widths.
    final keyboardOpen = MediaQuery.viewInsetsOf(context).bottom > 0;
    // Fork has no mid-turn steering: while a turn owns the session the Send
    // control stays visible but inert, and Stop is a separate action.
    final sendEnabled =
        !_transcriptLoadBlocksComposer &&
        !_preparingSend &&
        !_sending &&
        !_compressionActive &&
        !_pendingReattachResync &&
        !_voiceComposer.listening &&
        !_streaming;
    const minimumControlsHeight = 56.0;
    final composerMaxHeight = availableHeight <= minimumControlsHeight
        ? availableHeight
        : (availableHeight * 0.85)
              .clamp(minimumControlsHeight, availableHeight)
              .toDouble();
    return Container(
      key: const Key('chat-input-bar'),
      // Leave some transcript visible when space permits. At very small
      // heights, the fixed controls take priority and extras scroll away.
      constraints: BoxConstraints(maxHeight: composerMaxHeight),
      padding: EdgeInsets.symmetric(
        horizontal: 8,
        vertical: keyboardOpen ? 0 : 2,
      ),
      decoration: BoxDecoration(color: Theme.of(context).colorScheme.surface),
      child: SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (_liveWorkStore != null)
                      LiveWorkStatusStack(store: _liveWorkStore!),
                    if (_compressionActive ||
                        (_gatewayTurnStatus != null &&
                            (_sending || _streaming)))
                      Container(
                        key: const Key('chat-turn-status'),
                        width: double.infinity,
                        margin: const EdgeInsets.fromLTRB(4, 2, 4, 2),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 8,
                        ),
                        decoration: BoxDecoration(
                          color: Theme.of(context)
                              .colorScheme
                              .secondaryContainer
                              .withValues(alpha: 0.55),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Row(
                          children: [
                            const SizedBox.square(
                              dimension: 14,
                              child: CircularProgressIndicator(
                                strokeWidth: 1.8,
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                _compressionActive
                                    ? context.l10n.compress_in_progress
                                    : _gatewayTurnStatus!.kind == 'reasoning'
                                    ? context.l10n.reasoning
                                    : _gatewayTurnStatus!.text,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: Theme.of(context).textTheme.bodySmall,
                              ),
                            ),
                          ],
                        ),
                      ),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(4, 2, 4, 4),
                        child: Semantics(
                          label: context.l10n.choose_chat_model,
                          value: _sessionModel ?? widget.session.model,
                          button: true,
                          enabled:
                              !(_sending ||
                                  _streaming ||
                                  _pendingReattachResync ||
                                  _loadingModelOptions ||
                                  _changingModel),
                          excludeSemantics: true,
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(minHeight: 48),
                            child: TextButton.icon(
                              onPressed:
                                  (_sending ||
                                      _streaming ||
                                      _pendingReattachResync ||
                                      _loadingModelOptions ||
                                      _changingModel)
                                  ? null
                                  : _showModelSelector,
                              icon: _loadingModelOptions || _changingModel
                                  ? const SizedBox(
                                      width: 16,
                                      height: 16,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                      ),
                                    )
                                  : const Icon(Icons.tune, size: 18),
                              label: Text(
                                context.l10n.model_scope_label(
                                  _sessionModel ?? widget.session.model,
                                  _sessionModelOverride
                                      ? context.l10n.this_chat
                                      : context.l10n.profile_default,
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                    if (_contextUsage != null)
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        child: ContextUsageBar(usage: _contextUsage!),
                      )
                    else if (_lastTurnUsage != null)
                      Padding(
                        key: const Key('turn-usage-hint-bar'),
                        padding: const EdgeInsets.fromLTRB(12, 4, 12, 4),
                        child: Text(
                          context.l10n.usage_this_turn(
                            TurnUsage.formatCompact(
                              _lastTurnUsage!.totalTokens,
                            ),
                          ),
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ),
                    if (_attachmentDrafts.isNotEmpty)
                      Container(
                        width: double.infinity,
                        margin: const EdgeInsets.fromLTRB(4, 4, 4, 8),
                        padding: const EdgeInsets.symmetric(vertical: 4),
                        decoration: BoxDecoration(
                          color: Theme.of(
                            context,
                          ).colorScheme.surfaceContainerHighest,
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Material(
                          type: MaterialType.transparency,
                          child: Semantics(
                            label: context.l10n.attachment_drafts,
                            child: ConstrainedBox(
                              constraints: BoxConstraints(
                                // Scaffold has already subtracted the keyboard and app bar.
                                maxHeight: availableHeight * 0.32,
                              ),
                              child: ListView.builder(
                                shrinkWrap: true,
                                itemCount: _attachmentDrafts.length,
                                itemBuilder: (context, index) =>
                                    AttachmentDraftTile(
                                      draft: _attachmentDrafts[index],
                                      index: index,
                                      total: _attachmentDrafts.length,
                                      busy: _sending,
                                      onMovePrevious: () => _moveAttachment(
                                        _attachmentDrafts[index],
                                        -1,
                                      ),
                                      onMoveNext: () => _moveAttachment(
                                        _attachmentDrafts[index],
                                        1,
                                      ),
                                      onRetry: () => _retryAttachment(
                                        _attachmentDrafts[index],
                                      ),
                                      onRemove: () => _removeAttachment(
                                        _attachmentDrafts[index],
                                      ),
                                    ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    if (_voiceComposer.listening)
                      VoiceComposerIndicator(
                        controller: _voiceComposer,
                        onStop: () => unawaited(_voiceComposer.stop()),
                        onCancel: () => unawaited(_voiceComposer.cancel()),
                      ),
                  ],
                ),
              ),
            ),
            Container(
              key: const Key('chat-composer-pill'),
              // The fixed 56 px control budget must hold with the IME open:
              // drop the outer insets then and keep only the pill's own.
              margin: keyboardOpen
                  ? const EdgeInsets.fromLTRB(4, 0, 4, 0)
                  : const EdgeInsets.fromLTRB(4, 0, 4, 4),
              padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 2),
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(28),
                border: Border.all(color: HermesTokens.of(context).border),
                boxShadow: [
                  BoxShadow(
                    blurRadius: 24,
                    offset: const Offset(0, 8),
                    color: Theme.of(
                      context,
                    ).colorScheme.shadow.withValues(alpha: 0.45),
                  ),
                ],
              ),
              child: Row(
                // Keep the controls on the editor's line while the draft-only
                // format row sits above it; centring would float the icons
                // against the whole pill and read as misaligned.
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                Semantics(
                  label: context.l10n.add_attachment,
                  button: true,
                  enabled:
                      !_transcriptLoadBlocksComposer &&
                      !_streaming &&
                      !_sending &&
                      !_pendingReattachResync,
                  excludeSemantics: true,
                  child: IconButton(
                    icon: const Icon(Icons.attach_file),
                    onPressed:
                        (!_transcriptLoadBlocksComposer &&
                            !_streaming &&
                            !_sending &&
                            !_pendingReattachResync)
                        ? _showAttachmentPicker
                        : null,
                    tooltip: context.l10n.attach_image_or_file,
                    constraints: const BoxConstraints.tightFor(
                      width: 48,
                      height: 48,
                    ),
                  ),
                ),
                Expanded(
                  child: Semantics(
                    label: context.l10n.message,
                    textField: true,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        // Formatting is a writing aid, not chrome: keep it
                        // out of the composer until there is a draft.
                        if (!keyboardOpen)
                          ValueListenableBuilder<TextEditingValue>(
                            valueListenable: _textController,
                            builder: (context, value, _) =>
                                value.text.trim().isEmpty
                                ? const SizedBox.shrink()
                                : _composerFormatRow(context),
                          ),
                        if (!keyboardOpen) const SizedBox(height: 4),
                        ConstrainedBox(
                          constraints: BoxConstraints(
                            maxHeight: (availableHeight * 0.30).clamp(
                              48.0,
                              160.0,
                            ),
                          ),
                          child: TextField(
                            key: const Key('chat-message-composer'),
                            controller: _textController,
                            decoration: InputDecoration(
                              hintText: context.l10n.message_hermes,
                              // CJK and German hints are longer than the
                              // English one; keep them on the single-line
                              // budget instead of growing the pill.
                              hintMaxLines: 1,
                              // The pill provides the surface and border; the
                              // editor itself stays borderless and transparent.
                              filled: true,
                              fillColor: Colors.transparent,
                              border: InputBorder.none,
                              contentPadding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 8,
                              ),
                              isDense: true,
                            ),
                            minLines: 1,
                            maxLines: 5,
                            textCapitalization: TextCapitalization.sentences,
                            keyboardType: TextInputType.multiline,
                            textInputAction: TextInputAction.send,
                            enabled:
                                !_transcriptLoadBlocksComposer &&
                                !_streaming &&
                                !_pendingReattachResync &&
                                !_preparingSend,
                            onSubmitted: (_) => _sendMessage(),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                if (!_voiceComposer.listening && !_streaming)
                  VoiceComposerStartButton(
                    enabled:
                        !_transcriptLoadBlocksComposer &&
                        !_streaming &&
                        !_sending &&
                        !_pendingReattachResync,
                    onPressed: _startVoiceInput,
                  ),
                Semantics(
                  label: context.l10n.spoken_replies,
                  value: _voiceReplyEnabled
                      ? context.l10n.on
                      : context.l10n.off,
                  toggled: _voiceReplyEnabled,
                  button: true,
                  excludeSemantics: true,
                  child: IconButton(
                    icon: Icon(
                      _voiceReplyEnabled ? Icons.volume_up : Icons.volume_off,
                    ),
                    onPressed: () {
                      setState(() => _voiceReplyEnabled = !_voiceReplyEnabled);
                      if (!_voiceReplyEnabled) {
                        _flutterTts.stop();
                      }
                    },
                    tooltip: _voiceReplyEnabled
                        ? context.l10n.spoken_replies_on
                        : context.l10n.spoken_replies_off,
                    constraints: const BoxConstraints.tightFor(
                      width: 48,
                      height: 48,
                    ),
                  ),
                ),
                const SizedBox(width: 4),
                if (_streaming) ...[
                  _buildComposerAction(
                    key: const Key('chat-stop-response'),
                    label: context.l10n.stop_response,
                    tooltip: context.l10n.stop_response,
                    icon: Icons.stop_rounded,
                    onPressed: _stopResponseInFlight ? null : _stopResponse,
                  ),
                  const SizedBox(width: 4),
                ],
                _buildSendFab(
                  sendEnabled: sendEnabled,
                  sendTooltip: context.l10n.send,
                ),
              ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildComposerAction({
    required Key key,
    required String label,
    required String tooltip,
    required IconData icon,
    required VoidCallback? onPressed,
  }) {
    final tokens = HermesTokens.of(context);
    return Semantics(
      label: label,
      button: true,
      enabled: onPressed != null,
      excludeSemantics: true,
      child: SizedBox.square(
        dimension: 48,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: tokens.accentContainer,
            shape: BoxShape.circle,
          ),
          child: IconButton(
            key: key,
            icon: Icon(icon, size: 20),
            style: IconButton.styleFrom(
              foregroundColor: tokens.onAccentContainer,
            ),
            onPressed: onPressed,
            tooltip: tooltip,
            constraints: const BoxConstraints.tightFor(width: 48, height: 48),
          ),
        ),
      ),
    );
  }

  /// M3 Expressive send control: a filled accent FAB that morphs from a circle
  /// to a squircle while a turn runs. The icon and key stay stable; only shape
  /// and color move. Fork turns are not steerable, so Send is inert mid-turn.
  Widget _buildSendFab({
    required bool sendEnabled,
    required String sendTooltip,
  }) {
    final tokens = HermesTokens.of(context);
    final scheme = Theme.of(context).colorScheme;
    return Semantics(
      label: sendTooltip == context.l10n.send
          ? context.l10n.send_message
          : sendTooltip,
      button: true,
      enabled: sendEnabled,
      excludeSemantics: true,
      child: SizedBox.square(
        dimension: 48,
        child: AnimatedContainer(
          duration: Duration.zero,
          curve: Curves.easeOutBack,
          decoration: BoxDecoration(
            color: sendEnabled ? tokens.accent : tokens.raised,
            borderRadius: BorderRadius.circular(_streaming ? 14 : 24),
            boxShadow: [
              BoxShadow(
                blurRadius: 10,
                offset: const Offset(0, 3),
                color: scheme.shadow.withValues(alpha: 0.3),
              ),
            ],
          ),
          child: IconButton(
            key: const Key('chat-send-message'),
            icon: const Icon(Icons.send, size: 20),
            style: IconButton.styleFrom(
              foregroundColor: sendEnabled ? tokens.onAccent : tokens.muted,
            ),
            onPressed: sendEnabled ? _sendMessage : null,
            tooltip: sendTooltip,
            constraints: const BoxConstraints.tightFor(width: 48, height: 48),
          ),
        ),
      ),
    );
  }

  Widget _composerFormatRow(BuildContext context) {
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          _composerFormatButton(
            tooltip: context.l10n.code_format,
            icon: Icons.code,
            onPressed: () => _insertFormatting('```\n', '\n```'),
          ),
          _composerFormatButton(
            tooltip: context.l10n.bold_format,
            icon: Icons.format_bold,
            onPressed: () => _insertFormatting('**', '**'),
          ),
          _composerFormatButton(
            tooltip: context.l10n.italic_format,
            icon: Icons.format_italic,
            onPressed: () => _insertFormatting('*', '*'),
          ),
        ],
      ),
    );
  }

  Widget _composerFormatButton({
    required String tooltip,
    required IconData icon,
    required VoidCallback onPressed,
  }) {
    return Semantics(
      label: tooltip,
      button: true,
      child: IconButton(
        icon: Icon(icon, size: 18),
        onPressed: onPressed,
        constraints: const BoxConstraints.tightFor(width: 36, height: 36),
      ),
    );
  }

  void _insertFormatting(String before, String after) {
    final controller = _textController;
    final text = controller.text;
    final selection = controller.selection;
    // A controller assigned in code has no valid selection; treat that as a
    // caret at the end instead of indexing with -1.
    final start = selection.isValid ? selection.start : text.length;
    final end = selection.isValid ? selection.end : text.length;
    final newText = text.replaceRange(
      start,
      end,
      '$before${text.substring(start, end)}$after',
    );
    controller.value = TextEditingValue(
      text: newText,
      selection: TextSelection.collapsed(
        offset: end + before.length + after.length,
      ),
    );
  }

  Widget _buildBody() {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }

    if (_error != null) {
      // A foldable's cover display with the IME open leaves ~150 dp for this
      // state, less than the icon + copy + retry. Scroll rather than overflow.
      return Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.warning_amber, size: 48, color: Colors.orange),
              const SizedBox(height: 16),
              Text(
                context.l10n.failed_to_load_messages,
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: 8),
              Text(
                _error!,
                style: Theme.of(context).textTheme.bodySmall,
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 24),
              ElevatedButton(
                onPressed: _fetchMessages,
                child: Text(context.l10n.retry),
              ),
            ],
          ),
        ),
      );
    }

    final displayMessages = <dynamic>[
      ...buildChatDisplayItems(
        messages: _messages,
        toolActivities: _toolActivities,
        subagentActivities: _subagentActivities,
        notices: _gatewayNotices,
        verbose: _verboseMode,
        quiet: true,
      ),
      ..._slashNotices,
    ];
    final lastMessageIndex = lastChatMessageIndex(displayMessages);
    final showOlderHistoryControl = _loadingOlderHistory || _canLoadOlder;

    return Listener(
      onPointerDown: (_) => _transcriptPointerDown = true,
      onPointerUp: (_) => _releaseTranscriptPointer(),
      onPointerCancel: (_) => _releaseTranscriptPointer(),
      child: NotificationListener<ScrollMetricsNotification>(
        onNotification: (notification) {
          _syncEndAffordance(notification.metrics, clearUnreadAtEnd: false);
          return false;
        },
        child: NotificationListener<ScrollNotification>(
          onNotification: _handleScrollNotification,
          child: ListView.builder(
            controller: _scrollController,
            padding: EdgeInsets.only(bottom: _chatDensity.listEndPadding),
            itemCount: displayMessages.length + (showOlderHistoryControl ? 1 : 0),
            itemBuilder: (context, index) {
              if (showOlderHistoryControl && index == 0) {
                return Padding(
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  child: Center(
                    child: _loadingOlderHistory
                        ? const SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : TextButton(
                            onPressed: _loadOlderHistory,
                            child: Text(context.l10n.load_more),
                          ),
                  ),
                );
              }
              final itemIndex = showOlderHistoryControl
                  ? index - 1
                  : index;
              final item = displayMessages[itemIndex];

              if (item is List<GatewayToolActivity>) {
                return GatewayActivityCard(
                  activities: item,
                  verbose: _verboseMode,
                );
              }
              if (item is List<GatewaySubagentActivity>) {
                return GatewaySubagentCard(activities: item);
              }
              if (item is ChatReasoningItem) {
                return GatewayReasoningCard(
                  text: item.text,
                  initiallyExpanded: item.initiallyExpanded,
                  identity: item.identity,
                );
              }
              if (item is SlashCommandNotice) {
                return SlashCommandNoticeCard(
                  key: ValueKey<String>('slash-command-notice-${item.identity}'),
                  command: item.command,
                  output: item.output,
                );
              }
              if (item is SystemEvent) {
                return SystemEventCard(
                  key: ValueKey<String>('system-event-${item.identity}'),
                  event: item,
                );
              }
              if (item is GatewayNotice) {
                return GatewayNoticeCard(
                  notice: item,
                  onDismiss: () => _dismissGatewayNotice(item),
                );
              }

              final msg = item as Map<String, dynamic>;
              final role = (msg['role'] as String?) ?? 'assistant';
              final content =
                  (msg['_display_content'] as String?) ??
                  stripToolResultText(messageContentToText(msg['content']));
              final isUser = role == 'user';
              final timestamp = messageTimestamp(msg);
              final attachments =
                  (msg['_display_attachments'] as List<dynamic>? ?? const [])
                      .whereType<MessageAttachmentRef>()
                      .toList(growable: false);
              final retryPrompt = msg['_retry_prompt']?.toString() ?? '';

              return MessageBubble(
                content: content,
                isUser: isUser,
                verbose: _verboseMode,
                density: _chatDensity,
                metadata: msg,
                attachments: attachments,
                timestamp: isUser || msg['_gateway_pending_response'] != true
                    ? timestamp
                    : null,
                mediaReferencesFinal: msg['_gateway_pending_response'] != true,
                mediaFilesClient: () =>
                    widget.testMediaFilesClient?.call(_storedSessionKey) ??
                    RemoteFilesClient.fromConnection(
                      widget.connection,
                      sessionId: _storedSessionKey,
                    ),
                showQuickActions:
                    !isUser &&
                    itemIndex == lastMessageIndex &&
                    msg['_gateway_pending_response'] != true &&
                    !_streaming &&
                    !_sending &&
                    !_compressionActive &&
                    !_pendingReattachResync,
                onReadAloud: isUser
                    ? null
                    : () => _readAssistantText(content, announce: true),
                onEdit: isUser ? () => _editAndResend(content) : null,
                onRetry: isUser || retryPrompt.trim().isEmpty
                    ? null
                    : () => _retryPrompt(retryPrompt),
              );
            },
          ),
        ),
      ),
    );
  }

  Future<void> _applySessionModelOverride(
    DesktopGatewayClient desktopGateway,
  ) async {
    final provider = _sessionProvider;
    final model = _sessionModel;
    if (!_sessionModelOverride || provider == null || model == null) return;
    await desktopGateway.setSessionModel(
      sessionId: widget.session.id,
      provider: provider,
      model: model,
    );
    final effort = _sessionReasoningEffort;
    if (effort != null) {
      await desktopGateway.setSessionReasoning(
        sessionId: widget.session.id,
        effort: effort,
      );
    }
  }
}

class MessageBubble extends StatelessWidget {
  final String content;
  final bool isUser;
  final bool verbose;
  final ChatDensity density;
  final Map<String, dynamic> metadata;
  final Future<void> Function()? onReadAloud;
  final VoidCallback? onEdit;
  final Future<void> Function()? onRetry;
  final bool mediaReferencesFinal;

  /// Always-visible quick actions under the newest completed assistant reply.
  final bool showQuickActions;
  final DateTime? timestamp;
  final List<MessageAttachmentRef> attachments;

  /// Gateway files client factory for `MEDIA:` artifact cards. Assistant
  /// bubbles without it render `MEDIA:` tags as prose (e.g. transcript views
  /// with no session to resolve paths against — a same-path local file on
  /// the phone would be worse than a dead link).
  final RemoteFilesDataSource Function()? mediaFilesClient;

  const MessageBubble({
    super.key,
    required this.content,
    required this.isUser,
    this.verbose = false,
    this.density = ChatDensity.comfortable,
    this.metadata = const {},
    this.onReadAloud,
    this.onEdit,
    this.onRetry,
    this.mediaFilesClient,
    this.mediaReferencesFinal = true,
    this.showQuickActions = false,
    this.timestamp,
    this.attachments = const [],
  });

  Future<void> _copyMessage(BuildContext context) async {
    await Clipboard.setData(ClipboardData(text: content));
    if (!context.mounted) return;

    final messenger = ScaffoldMessenger.of(context);
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(context.l10n.message_copied),
          duration: Duration(seconds: 2),
        ),
      );
  }

  /// Opens the message in a selection-enabled dialog so a single sentence can
  /// be copied without taking the whole message. The rendering matches the
  /// bubble; the text is selectable with the platform handles, which keeps the
  /// long-press actions on the bubble itself untouched.
  Future<void> _showSelectTextDialog(BuildContext context) async {
    await showDialog<void>(
      context: context,
      builder: (dialogContext) {
        // The dialog renders on the dialog surface, not on a bubble: use the
        // prose colours with the dialog's own onSurface. The user-bubble
        // foreground is hardcoded for the gold bubble and would be unreadable
        // on the dark dialog surface in dark mode.
        final dialogTheme = Theme.of(dialogContext);
        return AlertDialog(
          title: Text(context.l10n.select_text),
          content: SingleChildScrollView(
            child: MarkdownBody(
              data: content,
              selectable: true,
              styleSheet: _messageStyleSheet(
                dialogTheme,
                isUser: false,
                assistantTextColor: dialogTheme.colorScheme.onSurface,
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: Text(context.l10n.close),
            ),
          ],
        );
      },
    );
  }

  MarkdownStyleSheet _messageStyleSheet(
    ThemeData theme, {
    required bool isUser,
    required Color assistantTextColor,
  }) {
    return MarkdownStyleSheet(
      p: (isUser
          ? theme.textTheme.bodyMedium?.copyWith(
              color: hermesUserMessageForeground,
            )
          : theme.textTheme.bodyMedium?.copyWith(color: assistantTextColor)),
      code: TextStyle(
        backgroundColor: (isUser ? Colors.white : Colors.black).withValues(
          alpha: 0.12,
        ),
        fontFamily: 'monospace',
        color: isUser ? hermesUserMessageForeground : null,
      ),
      a: TextStyle(
        color: isUser ? hermesUserMessageForeground : theme.colorScheme.primary,
      ),
      h1: isUser
          ? theme.textTheme.headlineSmall?.copyWith(
              color: hermesUserMessageForeground,
            )
          : theme.textTheme.headlineSmall,
      h2: isUser
          ? theme.textTheme.titleLarge?.copyWith(
              color: hermesUserMessageForeground,
            )
          : theme.textTheme.titleLarge,
      h3: isUser
          ? theme.textTheme.titleMedium?.copyWith(
              color: hermesUserMessageForeground,
            )
          : theme.textTheme.titleMedium,
      blockquote: TextStyle(
        color: isUser ? hermesUserMessageForeground : Colors.grey,
        fontStyle: FontStyle.italic,
      ),
      blockquoteDecoration: BoxDecoration(
        border: Border(
          left: BorderSide(
            color: isUser
                ? hermesUserMessageForeground.withValues(alpha: 0.65)
                : theme.colorScheme.primary,
            width: 3,
          ),
        ),
      ),
      em: isUser
          ? theme.textTheme.bodyMedium?.copyWith(
              fontStyle: FontStyle.italic,
              color: hermesUserMessageForeground,
            )
          : theme.textTheme.bodyMedium?.copyWith(fontStyle: FontStyle.italic),
      strong: isUser
          ? theme.textTheme.bodyMedium?.copyWith(
              fontWeight: FontWeight.bold,
              color: hermesUserMessageForeground,
            )
          : theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.bold),
    );
  }

  Widget _buildSkillInvocation(
    BuildContext context,
    ThemeData theme,
    bool isUser,
  ) {
    final tokens = HermesTokens.of(context);
    final foreground = isUser
        ? hermesUserMessageForeground
        : theme.colorScheme.onSurface;
    final accent = isUser ? hermesUserMessageForeground : tokens.accent;
    final rawLabel = content.split(RegExp(r'\s+')).first;
    final label = rawLabel.startsWith('/')
        ? rawLabel.substring(1)
        : rawLabel;
    final instruction = content.substring(rawLabel.length).trim();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
          decoration: BoxDecoration(
            color: foreground.withValues(alpha: 0.10),
            borderRadius: BorderRadius.circular(999),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.bolt_rounded, size: 14, color: accent),
              const SizedBox(width: 4),
              Text(
                label,
                style: theme.textTheme.labelMedium?.copyWith(
                  color: accent,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
        ),
        if (instruction.isNotEmpty) ...[
          const SizedBox(height: 6),
          Text(
            instruction,
            style: theme.textTheme.bodyMedium?.copyWith(color: foreground),
          ),
        ],
      ],
    );
  }

  /// Splits assistant text on `MEDIA:` refs (when a files client is
  /// available) and renders each piece: prose through the markdown/code-block
  /// pipeline, standalone-line refs as download cards. Code fences are split
  /// out FIRST and stay verbatim — a `MEDIA:` example inside a code block is
  /// documentation, not a delivery. Mid-line refs stay in the prose as
  /// markdown links so they never fragment a list item or table row.
  List<Widget> _renderContent(
    BuildContext context,
    ThemeData theme,
    bool isUser,
    Color assistantTextColor,
  ) {
    if (content.trim().isEmpty) return const [];
    if (metadata['_skill_invocation'] == true) {
      return [_buildSkillInvocation(context, theme, isUser)];
    }
    final styleSheet = _messageStyleSheet(
      theme,
      isUser: isUser,
      assistantTextColor: assistantTextColor,
    );
    final filesClient = !isUser ? mediaFilesClient : null;
    Widget prose(String text) => MarkdownBody(
      data: text,
      selectable: false,
      styleSheet: styleSheet,
      onTapLink: filesClient == null
          ? null
          : (linkText, href, title) {
              final path = href == null
                  ? null
                  : mediaPathFromArtifactHref(href);
              if (path == null) return;
              final ref = MediaTagRef(path: path);
              if (isVideoAsset(ref) || isOfficeAsset(ref)) {
                unawaited(
                  showAssetPreview(
                    context: context,
                    ref: ref,
                    filesClient: filesClient,
                  ),
                );
                return;
              }
              unawaited(
                downloadAndShareMediaFile(
                  filesClient: filesClient,
                  ref: ref,
                ).catchError((Object e) {
                  debugPrint('media link download failed: $e');
                }),
              );
            },
    );

    final parseMedia = filesClient != null;
    final blocks = splitMarkdownCodeBlocks(content);
    final mediaOccurrences = <String, int>{};

    List<Widget> renderProse(String text) {
      if (!parseMedia) return [prose(text)];
      final segments = splitMediaTags(text, isFinal: mediaReferencesFinal);
      if (!segments.any((s) => s.isMedia)) {
        return [
          prose(inlineMediaTagsAsLinks(text, isFinal: mediaReferencesFinal)),
        ];
      }
      final widgets = <Widget>[];
      for (final segment in segments) {
        if (segment.isMedia) {
          final path = segment.media!.path;
          final occurrence = mediaOccurrences.update(
            path,
            (value) => value + 1,
            ifAbsent: () => 0,
          );
          widgets.add(
            MediaArtifactCard(
              // The occurrence ordinal keeps repeated paths unique while
              // remaining stable as a streamed suffix grows.
              key: ValueKey((path, occurrence)),
              ref: segment.media!,
              filesClient: filesClient,
            ),
          );
        } else if (segment.text.trim().isNotEmpty) {
          // Inline refs (mid-line) become markdown links in place.
          widgets.add(
            prose(
              inlineMediaTagsAsLinks(
                segment.text,
                isFinal: mediaReferencesFinal,
              ),
            ),
          );
        }
      }
      return widgets;
    }

    return [
      for (final block in blocks)
        if (block is MarkdownCodeBlock)
          block
        else
          ...renderProse(block as String),
    ];
  }

  Future<void> _showActions(BuildContext context) async {
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      // The sheet scrolls: at large text scales four 48 dp tiles plus the
      // header exceed the default sheet height, and an action a user cannot
      // reach is worse than one that scrolls.
      builder: (sheetContext) => SafeArea(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
                child: Text(
                  context.l10n.message_actions,
                  style: Theme.of(sheetContext).textTheme.titleSmall,
                ),
              ),
              _actionTile(
                sheetContext,
                label: context.l10n.copy_message,
                tooltip: context.l10n.copy_message,
                icon: Icons.copy_outlined,
                onTap: () {
                  Navigator.of(sheetContext).pop();
                  unawaited(_copyMessage(context));
                },
              ),
              _actionTile(
                sheetContext,
                label: context.l10n.select_text,
                tooltip: context.l10n.select_text,
                icon: Icons.select_all,
                onTap: () {
                  Navigator.of(sheetContext).pop();
                  unawaited(_showSelectTextDialog(context));
                },
              ),
              if (onReadAloud != null)
                _actionTile(
                  sheetContext,
                  label: context.l10n.read_aloud,
                  tooltip: context.l10n.read_aloud,
                  icon: Icons.volume_up_outlined,
                  onTap: () {
                    Navigator.of(sheetContext).pop();
                    unawaited(onReadAloud!());
                  },
                ),
              if (onEdit != null)
                _actionTile(
                  sheetContext,
                  label: context.l10n.edit_and_resend,
                  tooltip: context.l10n.edit_and_resend,
                  icon: Icons.edit_outlined,
                  onTap: () {
                    Navigator.of(sheetContext).pop();
                    onEdit!();
                  },
                ),
              if (onRetry != null)
                _actionTile(
                  sheetContext,
                  label: context.l10n.regenerate_response,
                  tooltip: context.l10n.regenerate_response,
                  icon: Icons.refresh,
                  onTap: () {
                    Navigator.of(sheetContext).pop();
                    unawaited(onRetry!());
                  },
                ),
              const SizedBox(height: 8),
            ],
          ),
        ),
      ),
    );
  }

  /// Always-visible affordances for the most recent completed assistant
  /// reply. The long-press sheet stays the full action set; this row surfaces
  /// the actions users reach for most (copy, select, read aloud, regenerate).
  Widget _quickActionBar(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 2),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _quickAction(
            context,
            key: const Key('message-action-copy'),
            icon: Icons.copy_outlined,
            label: context.l10n.copy_message,
            onTap: () => unawaited(_copyMessage(context)),
          ),
          _quickAction(
            context,
            key: const Key('message-action-select'),
            icon: Icons.select_all,
            label: context.l10n.select_text,
            onTap: () => unawaited(_showSelectTextDialog(context)),
          ),
          if (onReadAloud != null)
            _quickAction(
              context,
              key: const Key('message-action-read'),
              icon: Icons.volume_up_outlined,
              label: context.l10n.read_aloud,
              onTap: () => unawaited(onReadAloud!()),
            ),
          if (onRetry != null)
            _quickAction(
              context,
              key: const Key('message-action-retry'),
              icon: Icons.refresh,
              label: context.l10n.regenerate_response,
              onTap: () => unawaited(onRetry!()),
            ),
        ],
      ),
    );
  }

  Widget _quickAction(
    BuildContext context, {
    required Key key,
    required IconData icon,
    required String label,
    required VoidCallback onTap,
  }) {
    final tokens = HermesTokens.of(context);
    return Semantics(
      label: label,
      button: true,
      excludeSemantics: true,
      child: Tooltip(
        message: label,
        child: InkWell(
          key: key,
          onTap: onTap,
          // A long press anywhere on the reply still opens the full action
          // sheet, including on these buttons: on short replies the row
          // covers the bubble's centre, which used to swallow the gesture.
          onLongPress: () => unawaited(_showActions(context)),
          customBorder: const CircleBorder(),
          child: Container(
            width: 40,
            height: 40,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.surfaceContainerHighest,
              shape: BoxShape.circle,
            ),
            child: Icon(icon, size: 18, color: tokens.muted),
          ),
        ),
      ),
    );
  }

  Widget _actionTile(
    BuildContext context, {
    required String label,
    required String tooltip,
    required IconData icon,
    required VoidCallback onTap,
  }) {
    return Semantics(
      label: label,
      button: true,
      excludeSemantics: true,
      child: Tooltip(
        message: tooltip,
        child: ListTile(
          leading: Icon(icon),
          title: Text(label),
          minTileHeight: 48,
          onTap: onTap,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final rawMediaClient = mediaFilesClient?.call();
    final attachmentMediaClient = rawMediaClient is RemoteMediaDataSource
        ? rawMediaClient as RemoteMediaDataSource
        : null;

    // Bubble colors
    const userBubbleColor = hermesUserMessageBubbleBackground;
    final assistantBubbleColor = isDark
        ? const Color(0xFF2A2A2A)
        : const Color(0xFFEAEAEA);
    final assistantTextColor = isDark ? Colors.white : Colors.black87;

    // Collect extra metadata for verbose mode
    final List<String> metaLines = [];
    if (verbose) {
      final role = (metadata['role'] as String?) ?? 'unknown';
      metaLines.add('role: $role');
      // Show any extra fields that aren't role/content
      for (final entry in metadata.entries) {
        if (entry.key == 'role' || entry.key == 'content') continue;
        final value = entry.value?.toString() ?? 'null';
        if (value.length > 80) {
          metaLines.add('${entry.key}: ${value.substring(0, 80)}…');
        } else {
          metaLines.add('${entry.key}: $value');
        }
      }
    }

    final bubble = GestureDetector(
      key: const Key('message-bubble'),
      onLongPress: () => _showActions(context),
      behavior: HitTestBehavior.opaque,
      child: Container(
        margin: density.bubbleMargin,
        constraints: BoxConstraints(
          maxWidth: MediaQuery.of(context).size.width - density.maxWidthInset,
        ),
        padding: density.bubblePadding,
        decoration: BoxDecoration(
          color: isUser ? userBubbleColor : assistantBubbleColor,
          borderRadius: BorderRadius.circular(density.bubbleRadius),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            // Role header keeps user and assistant prose clearly separated.
            // Compact drops it: alignment and colour already identify the
            // speaker, and the label costs a line per message.
            if (density.showsSenderLabel)
              Padding(
                padding: EdgeInsets.only(bottom: density.senderLabelGap),
                child: Text(
                  isUser ? 'You' : 'Hermes',
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: isUser
                        ? hermesUserMessageForeground.withValues(alpha: 0.75)
                        : theme.colorScheme.onSurfaceVariant,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.4,
                  ),
                ),
              ),
            // Verbose metadata header
            if (metaLines.isNotEmpty) ...[
              Container(
                margin: const EdgeInsets.only(bottom: 8),
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: (isUser ? Colors.white : Colors.black).withValues(
                    alpha: 0.1,
                  ),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: metaLines
                      .map(
                        (line) => Text(
                          line,
                          style: TextStyle(
                            fontSize: 11,
                            fontFamily: 'monospace',
                            color: isUser
                                ? hermesUserMessageForeground
                                : (isDark
                                      ? Colors.grey[400]
                                      : Colors.grey[600]),
                          ),
                        ),
                      )
                      .toList(),
                ),
              ),
            ],
            // Message content: assistant `MEDIA:` refs become file cards;
            // prose renders as markdown and fenced code blocks render with
            // language, copy, and wrap controls. User bubbles never parse
            // MEDIA: — the contract is assistant-side delivery, and quoted
            // tags in a prompt must stay verbatim.
            ..._renderContent(context, theme, isUser, assistantTextColor),
            if (attachments.isNotEmpty)
              MessageAttachmentRow(
                attachments: attachments,
                filesClient: attachmentMediaClient is RemoteMediaDataSource
                    ? attachmentMediaClient
                    : null,
              ),
            if (timestamp case final time?) ...[
              SizedBox(height: density.timestampGap),
              Align(
                alignment: isUser
                    ? Alignment.centerRight
                    : Alignment.centerLeft,
                child: Text(
                  formatMessageClock(context, time),
                  key: const Key('message-timestamp'),
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: isUser
                        ? hermesUserMessageForeground.withValues(alpha: 0.65)
                        : theme.colorScheme.onSurfaceVariant,
                    fontSize: 11,
                    letterSpacing: 0.2,
                  ),
                ),
              ),
            ],
            if (showQuickActions) _quickActionBar(context),
            SizedBox(height: density.bodyBottomGap),
          ],
        ),
      ),
    );

    return Align(
      alignment: isUser ? Alignment.centerRight : Alignment.centerLeft,
      // Compact drops the visible label, but the speaker is still information:
      // keep it for screen readers instead of removing it from the tree.
      child: density.showsSenderLabel
          ? bubble
          : Semantics(
              container: true,
              label: isUser ? 'You' : 'Hermes',
              child: bubble,
            ),
    );
  }
}
