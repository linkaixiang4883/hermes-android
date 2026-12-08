/// The Hermes workspace: the navigation shell bound to one saved connection.
///
/// This is the entry point of the new information architecture — Home,
/// Projects, Activity, More — wired to real server-owned Projects. It is
/// additive: the existing session-list flow is untouched, so the app keeps
/// working while the remaining destinations are built out.
///
/// See `docs/ANDROID_DAILY_DRIVER_ROADMAP.md`.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import '../models/attachment_draft.dart';
import '../models/hermes_project.dart';
import '../models/live_work.dart';
import '../models/plugin_capability.dart';
import '../models/projects_tree_overview.dart';
import '../services/android_share_intent_service.dart';
import '../services/app_update_service.dart';
import '../services/attachment_draft_service.dart';
import '../services/chat_space_store.dart';
import '../services/chat_visibility.dart';
import '../services/connection_manager.dart';
import '../services/connection_rest_client.dart';
import '../services/desktop_gateway_client.dart';
import '../services/gateway_client_registry.dart';
import '../services/gateway_turn_application_controller.dart';
import '../services/gateway_turn_journal.dart';
import '../services/keep_alive_controller.dart';
import '../services/live_session_watcher.dart';
import '../services/observed_turn_store.dart';
import '../services/local_chat_pin_store.dart';
import '../services/plugin_capability_store.dart';
import '../services/plugin_preferences.dart';
import '../services/prompt_notifier.dart';
import '../services/project_folder_provisioner.dart';
import '../services/projects_repository.dart';
import '../services/quick_chat_store.dart';
import '../services/remote_files_client.dart';
import '../services/turn_completion_notifier.dart';
import '../services/turn_notification_service.dart';
import '../services/shared_attachment_preparer.dart';
import '../widgets/update_available_dialog.dart';
import '../theme/hermes_theme.dart';
import 'user_todo_screen.dart';
import '../models/pending_prompt.dart';
import '../utils/activity_feed.dart';
import '../utils/home_turn_signals.dart';
import '../utils/new_chat_options.dart';
import '../widgets/activity_pane.dart';
import '../widgets/cron_upcoming_pane.dart';
import '../widgets/crons_pane.dart';
import '../widgets/hermes_components.dart';
import '../widgets/hermes_shell.dart';
import '../widgets/more_pane.dart';
import '../widgets/new_chat_sheet.dart';
import '../widgets/project_detail_screen.dart';
import '../widgets/projects_pane.dart';
import 'chat_screen.dart';
import 'files_screen.dart';
import 'cron_screen.dart';
import 'memory_screen.dart';
import 'settings_screen.dart';
import 'skills_screen.dart';
import '../widgets/share_text_review_sheet.dart';
import 'bots_screen.dart';
import 'workspace_sessions_screen.dart';

import 'package:hermes_android/core/l10n/l10n.dart';

/// Whether a connection-state transition should invalidate the session list.
///
/// The first `connected` after mounting is already covered by the initial
/// load; only a reconnect after an actual drop needs a full reload.
@visibleForTesting
bool shouldReloadSessionsForConnection({
  required DesktopConnectionState previous,
  required DesktopConnectionState next,
}) =>
    previous != DesktopConnectionState.connected &&
    next == DesktopConnectionState.connected;

/// Loads the session rows used by the Workspace Chats pane.
///
/// Kept beside [WorkspaceScreen] after the retired Home pane was removed; the
/// workspace test seam and production loader share this shape.
typedef HomeSessionsLoader = Future<List<Session>> Function();

/// Builds the Projects repository for a connection. Injectable for tests.
typedef ProjectsRepositoryFactory =
    ProjectsRepository Function(SavedConnection connection);

/// Opens the authenticated Hermes dashboard for a URL. Injectable for tests so
/// the fallback can be asserted without launching a real browser.
typedef DashboardLauncher = Future<void> Function(String url);

/// Builds the screen a Home row opens. Injectable so the navigation contract
/// can be asserted without constructing a live chat transport.
typedef WorkspaceSessionScreenBuilder = Widget Function(Session session);

/// Builds the native remote Files destination. Injectable for navigation tests.
typedef WorkspaceFilesScreenBuilder =
    Widget Function(SavedConnection connection);

/// Reads the attention/running signals Home ranks by. Injectable so the
/// ranking can be asserted without a real recovery journal.
typedef WorkspaceTurnSignalsLoader =
    Future<HomeTurnSignals> Function(SavedConnection connection);

/// Reads the Activity timeline. Injectable so the destination can be asserted
/// without a real recovery journal.
///
/// Receives the session titles the screen has cached, because the turn
/// journal deliberately stores no prose: the titles are an input to the feed,
/// not something it can discover.
typedef WorkspaceActivityFeedLoader =
    Future<ActivityFeed> Function(
      SavedConnection connection,
      Map<String, String> sessionTitles,
    );

/// Identifies Home's global New button, so a test asserts the affordance
/// itself rather than an icon that another widget could also draw.
const Key kWorkspaceNewChatButtonKey = Key('workspace-new-chat');

/// Generates the id a new chat is created under. Injectable so a test can pin
/// it; the app uses the same generator the session list already uses.
typedef NewChatSessionIdFactory = String Function();
typedef SharedAttachmentPreparer =
    Future<List<AttachmentDraft>> Function(List<AndroidSharedFile> files);

/// The chat screen a Home row opens by default.
///
/// Exposed so a test can assert what actually ships rather than only the
/// injected stand-in. [turnApplicationController] is threaded through
/// deliberately: it owns durable turn recovery above the Navigator, so a chat
/// opened from Home must resume exactly like one opened from the session list.
/// [gatewayRegistry] is threaded through for the same reason: without it every
/// chat would build a private socket against a connection the app already
/// holds, and leaving the chat would drop it.
Widget buildWorkspaceChatScreen({
  required SavedConnection connection,
  required Session session,
  String? projectName,
  String? projectWorkingDirectory,
  String? initialComposerText,
  List<AttachmentDraft> initialAttachmentDrafts = const [],
  GatewayTurnApplicationController? turnApplicationController,
  GatewayClientRegistry? gatewayRegistry,
}) {
  return ChatScreen(
    connection: connection,
    session: session,
    projectName: projectName,
    projectWorkingDirectory: projectWorkingDirectory,
    initialComposerText: initialComposerText,
    initialAttachmentDrafts: initialAttachmentDrafts,
    turnApplicationController: turnApplicationController,
    gatewayRegistry: gatewayRegistry,
  );
}

class WorkspaceScreen extends StatefulWidget {
  final SavedConnection connection;

  /// Overrides repository construction. When provided, the caller keeps
  /// ownership of the repository lifecycle and this screen will not close it.
  final ProjectsRepositoryFactory? repositoryFactory;

  /// Called when the user opens a project.
  final ValueChanged<String>? onOpenProject;

  /// Called when the user opens a chat from the Home digest. When null, this
  /// screen pushes the chat itself, so the shell is never a dead end.
  final ValueChanged<Session>? onOpenSession;

  /// Periodic silent refresh for the session lists (running/idle chips).
  /// Null (tests) disables the timer; the app passes a modest interval.
  final Duration? sessionsRefreshInterval;

  /// Owns durable turn recovery above this screen's lifetime. Passed to every
  /// chat opened from Home so a turn survives leaving the chat.
  final GatewayTurnApplicationController? turnApplicationController;

  /// The application's shared gateway connections. Every chat opened from this
  /// shell borrows its client from here instead of building its own socket.
  final GatewayClientRegistry? gatewayRegistry;

  /// Overrides how Home reads the sessions it ranks. Injectable for tests so
  /// the digest can be asserted without a live gateway.
  final HomeSessionsLoader? sessionsLoader;

  /// Test-only HTTP client injected into Home's session-list [ApiClient] so
  /// the real paging loop (pinned back-fills, offset advance, dedupe) can
  /// be driven against a fake server without a live gateway. Ignored when
  /// [sessionsLoader] is set.
  final http.Client? testSessionsHttpClient;

  /// Overrides the screen a Home row opens.
  final WorkspaceSessionScreenBuilder? sessionScreenBuilder;

  /// Overrides the native Files screen.
  final WorkspaceFilesScreenBuilder? filesScreenBuilder;

  /// Overrides how Home reads its attention and running signals.
  final WorkspaceTurnSignalsLoader? turnSignalsLoader;

  /// Overrides how Activity reads its timeline.
  final WorkspaceActivityFeedLoader? activityFeedLoader;

  /// Called when the user starts a chat from Home's New button. When null,
  /// this screen opens the chat itself, so New is never an inert affordance.
  final ValueChanged<NewChatDraft>? onNewChat;

  /// Overrides the id a new chat is created under.
  final NewChatSessionIdFactory? newChatSessionIdFactory;

  /// Text received through Android's share sheet. Kept for callers that only
  /// support the original text-only contract.
  final String? initialSharedText;

  /// Text and files received through Android's ACTION_SEND contract.
  final AndroidSharePayload? initialSharedPayload;

  /// Opens a fresh Quick Chat immediately, as requested by an Android launcher
  /// shortcut. The value is consumed by the caller before this screen opens.
  final bool initialQuickChat;

  /// Test seams for the launch-time update prompt. Production leaves both
  /// null and uses the real service/package info.
  final AppUpdateService? updateService;
  final Future<String?> Function()? installedVersionLoader;

  /// Converts native-cached shared files into validated composer drafts.
  final SharedAttachmentPreparer? sharedAttachmentPreparer;

  /// Overrides how the Hermes dashboard fallback is opened.
  final DashboardLauncher? onOpenDashboard;

  const WorkspaceScreen({
    required this.connection,
    this.repositoryFactory,
    this.onOpenProject,
    this.onOpenSession,
    this.turnApplicationController,
    this.gatewayRegistry,
    this.sessionsLoader,
    this.testSessionsHttpClient,
    this.sessionScreenBuilder,
    this.filesScreenBuilder,
    this.turnSignalsLoader,
    this.activityFeedLoader,
    this.onNewChat,
    this.newChatSessionIdFactory,
    this.initialSharedText,
    this.initialSharedPayload,
    this.initialQuickChat = false,
    this.updateService,
    this.installedVersionLoader,
    this.sharedAttachmentPreparer,
    this.onOpenDashboard,
    this.sessionsRefreshInterval,
    super.key,
  });

  @override
  State<WorkspaceScreen> createState() => _WorkspaceScreenState();
}

class _WorkspaceScreenState extends State<WorkspaceScreen> {
  ProjectsRepository? _repository;
  DesktopGatewayClient? _ownedGateway;
  ChatSpaceStore? _spaceStore;
  LocalChatPinStore? _pinStore;
  QuickChatStore? _quickChats;
  HermesRestClient? _sessionsApi;
  DashboardClient? _archivedSessionsClient;
  DashboardClient? _ownedPluginDashboard;
  late final PluginCapabilityStore _pluginCapability;
  bool _ownsRepository = false;
  bool _initialized = false;
  late final Future<void> _initialization;

  /// Quick chats past their retention deadline, recomputed on every session
  /// read. Held here rather than derived inside [HomePane] so the store is
  /// touched once per refresh instead of once per build.
  Set<String> _archivedQuickChats = const {};

  /// Reaches the live Activity pane for the same reason.
  final _activityKey = GlobalKey<ActivityPaneState>();
  final _cronUpcomingKey = GlobalKey<CronUpcomingPaneState>();

  LiveSessionWatcher? _sessionWatcher;
  Object? _sessionWatcherConnectionToken;
  PromptNotifier? _promptNotifier;
  TurnCompletionNotifier? _completionNotifier;
  ObservedTurnStore? _observedTurns;
  final _sessionsChangedTick = ValueNotifier<int>(0);
  final _sessionsReloadTick = ValueNotifier<int>(0);
  bool _sessionsWereDisconnected = false;
  bool _sessionsSeenConnected = false;
  final _projectsChangedTick = ValueNotifier<int>(0);
  ValueNotifier<List<PendingPrompt>>? _promptBadgeSource;
  VoidCallback? _promptBadgeListener;
  Object? _observedTurnsToken;
  bool _notificationsAttached = false;

  /// Reaches the action-only Activity view opened from Home.
  final _inboxKey = GlobalKey<ActivityPaneState>();

  /// The destination currently on screen. The New button is a Home
  /// affordance: over Projects or More it would be ambiguous what it creates.
  HermesDestination _destination = HermesDestination.chats;

  /// The last known attention/running signals. Home ranks with these; an
  /// empty value simply means everything falls back to `Continue working`.
  HomeTurnSignals _turnSignals = HomeTurnSignals.empty;

  /// How much work Activity reports as blocked, for the shell badge. Held
  /// separately from the feed so the badge survives a destination switch that
  /// disposes the pane.
  int _activityBlockedCount = 0;

  /// Blocked plus failed turns shown by the Home Inbox action.
  int _inboxActionCount = 0;

  /// Session id to title, from the last successful session read.
  ///
  /// The turn journal deliberately stores no prose, so Activity has no titles
  /// of its own. Reusing what Home already fetched costs no extra request and
  /// no new gateway contract; a turn whose chat is absent simply stays
  /// untitled rather than being dropped or given a fabricated name.
  Map<String, String> _sessionTitles = const {};

  /// Best-effort Project labels learned from the latest projects.tree read,
  /// used to carry context into chats opened from the global Chats browser.
  Map<String, String> _chatProjectLabels = const {};

  /// Incremented for every workspace list read. A late projects/overview reply
  /// from an older read must not replace labels/titles a newer read produced.
  int _sessionsDataGeneration = 0;

  /// Read lazily so a connection that never opens Home never touches secure
  /// storage, and so tests that inject a loader never construct one at all.
  GatewayTurnJournal? _journal;

  /// Home reads the same REST session list the session list screen uses; the
  /// injected loader wins so tests never touch a transport.
  late final HomeSessionsLoader _loadSessions =
      widget.sessionsLoader ?? _loadSessionsFromGateway;

  late final WorkspaceTurnSignalsLoader _loadTurnSignals =
      widget.turnSignalsLoader ?? _loadTurnSignalsFromJournal;

  static const int _workspaceSessionPageSize = 100;

  HermesRestClient _sessionsClient() {
    final connection = widget.connection;
    return _sessionsApi ??= buildConnectionRestClient(
      connection,
      dashboard: usesDashboardRest(connection)
          ? widget.gatewayRegistry?.clientFor(connection).dashboard
          : null,
      httpClient: widget.testSessionsHttpClient,
    );
  }

  Future<bool> _setSessionPinned(Session session, bool pinned) {
    return _sessionsClient().setSessionPinned(
      sessionId: session.id,
      pinned: pinned,
      profile: session.profile ?? widget.connection.gatewayProfile,
    );
  }

  Future<bool> _setSessionArchived(Session session, bool archived) {
    return _sessionsClient().setSessionArchived(
      sessionId: session.id,
      archived: archived,
      clearPin: archived && session.pinned,
      profile: session.profile ?? widget.connection.gatewayProfile,
    );
  }

  Future<void> _renameSession(Session session, String title) async {
    final profile = session.profile ?? widget.connection.gatewayProfile;
    final shared =
        _ownedGateway ?? widget.gatewayRegistry?.clientFor(widget.connection);
    if (shared != null) {
      await shared.renameSession(
        sessionId: session.id,
        title: title,
        profile: profile,
      );
      return;
    }
    final owned = DesktopGatewayClient.fromConnection(widget.connection);
    try {
      await owned.renameSession(
        sessionId: session.id,
        title: title,
        profile: profile,
      );
    } finally {
      owned.close();
    }
  }

  /// Move legacy device pins to the server after the first frame. Running this
  /// before the repository is ready delays the Chats loader and hides project
  /// labels; an empty store is a no-op, and failures keep the local ids.
  Future<void> _migrateLegacyPins() async {
    final store = _pinStore;
    if (store == null || !usesDashboardRest(widget.connection)) return;
    try {
      await migrateLegacyChatPins(
        _sessionsClient(),
        store,
        profile: widget.connection.gatewayProfile,
      );
    } catch (_) {
      // The local ids remain; a later list load retries.
    }
  }

  /// One request for the silent refresh: the newest page only.
  Future<List<Session>> _loadSessionsHead() async {
    final page = await _sessionsClient().getSessionsPage(
      limit: _workspaceSessionPageSize,
    );
    return page.sessions;
  }

  Future<List<Session>> _loadSessionsFromGateway() async {
    final api = _sessionsClient();
    // One page, like Desktop: `listSessions(limit)` asks for offset=0 only.
    // Paging the whole history made every Home/Chats refresh cost five requests
    // on a 500-session store, and Project conversations never needed it — the
    // Projects pane asks `projects.project_sessions` for exactly its own chats.
    // Older chats in the Chats pane load lazily through the list's load-more.
    final page = await api.getSessionsPage(limit: _workspaceSessionPageSize);
    final all = <Session>[...page.sessions];
    final pins = await _pinStore?.load() ?? const <String>[];
    if (pins.isNotEmpty) {
      all.addAll(await loadUnlistedLocalPins(api, all, pins));
    }
    return all;
  }

  /// The next page of the global Chats list, requested only when the list is
  /// scrolled near its end.
  Future<List<Session>> _loadMoreWorkspaceSessions(int offset) async {
    final page = await _sessionsClient().getSessionsPage(
      limit: _workspaceSessionPageSize,
      offset: offset,
    );
    return page.sessions;
  }

  /// Derives Home's signals from the durable turn recovery journal.
  ///
  /// The journal is the only store that already survives process death and
  /// knows what a chat was doing, so no new gateway contract is required and
  /// legacy REST connections keep working — they simply have no scope, and
  /// [readHomeTurnSignals] then reports nothing.
  Future<HomeTurnSignals> _loadTurnSignalsFromJournal(
    SavedConnection connection,
  ) {
    final endpointDigest = endpointDigestForConnection(connection);
    if (endpointDigest == null) {
      return Future.value(HomeTurnSignals.empty);
    }
    return readHomeTurnSignals(
      journal: _journal ??= GatewayTurnJournal(),
      connectionId: connection.id,
      endpointDigest: endpointDigest,
      l10n: context.l10n,
    );
  }

  /// Opens the Quick chat lifecycle store for this connection.
  ///
  /// Lazy so a connection that never starts a Quick chat never touches
  /// SharedPreferences for one.
  Future<QuickChatStore> _quickChatStore() async {
    final existing = _quickChats;
    if (existing != null) return existing;
    final preferences = await SharedPreferences.getInstance();
    return _quickChats ??= QuickChatStore(
      preferences,
      connectionId: widget.connection.id,
    );
  }

  /// Recomputes which quick chats have passed their 72 h deadline.
  ///
  /// Also prunes records for chats the gateway no longer lists, so the store
  /// cannot grow without bound. A failure costs the archive rule for this
  /// refresh — never the session list itself.
  Future<void> _refreshQuickChats(List<Session> sessions) async {
    Set<String> archived;
    try {
      final store = await _quickChatStore();
      final now = DateTime.now();
      await store.prune({for (final session in sessions) session.id}, now: now);
      archived = (await store.load()).archivedAt(now);
    } catch (_) {
      archived = const {};
    }
    if (!mounted) return;
    if (archived.length == _archivedQuickChats.length &&
        archived.every(_archivedQuickChats.contains)) {
      return;
    }
    setState(() => _archivedQuickChats = Set.unmodifiable(archived));
  }

  /// Reads the timeline purely to keep the shell badge honest.
  ///
  /// Failures are swallowed: an unreadable journal costs a badge, and must
  /// never surface as an error on a destination the user is not looking at.
  Future<void> _refreshActivityBadge() async {
    try {
      await _loadActivity();
    } catch (_) {
      if (!mounted || (_activityBlockedCount == 0 && _inboxActionCount == 0)) {
        return;
      }
      setState(() {
        _activityBlockedCount = 0;
        _inboxActionCount = 0;
      });
    }
  }

  void _cacheSessionTitles(List<Session> sessions) {
    final titles = <String, String>{};
    for (final session in sessions) {
      final title = session.title.trim();
      if (title.isEmpty) continue;
      titles[session.id] = title;
    }
    _sessionTitles = Map.unmodifiable(titles);
  }

  /// Reads the Activity timeline from the durable turn journal.
  ///
  /// Same store, same scope, and same degradation rule as Home's signals: a
  /// connection with no Desktop Gateway has no journal scope and reports an
  /// empty timeline instead of an error, so a legacy REST connection keeps
  /// working.
  Future<ActivityFeed> _loadActivityFeedFromJournal(
    SavedConnection connection,
    Map<String, String> sessionTitles,
  ) async {
    final l10n = context.l10n;
    final endpointDigest = endpointDigestForConnection(connection);
    if (endpointDigest == null) {
      return const ActivityFeed(groups: [], blockedCount: 0, runningCount: 0);
    }
    final journalFeed = await readActivityFeed(
      journal: _journal ??= GatewayTurnJournal(),
      connectionId: connection.id,
      endpointDigest: endpointDigest,
      l10n: l10n,
      sessionTitles: sessionTitles,
    );
    final client = widget.gatewayRegistry?.existingFor(connection.id);
    final prompts = client?.pendingPrompts.value ?? const <PendingPrompt>[];
    if (!journalFeed.isEmpty) {
      // Activity answers approvals, so the live registry rides on top of the
      // journal instead of being replaced by it.
      return withBlockingPrompts(
        feed: journalFeed,
        prompts: prompts,
        l10n: l10n,
        sessionTitles: sessionTitles,
      );
    }
    // Stock gateways have no turn-recovery journal. The observed store hears
    // every fan-out frame, and the prompt registry is the live "needs you"
    // half — together they keep Activity honest without one.
    final observed = _observedTurns;
    if (observed == null) return journalFeed;
    return buildObservedActivityFeed(
      turns: observed.entries,
      prompts: prompts,
      l10n: l10n,
      now: DateTime.now(),
      sessionTitles: sessionTitles,
    );
  }

  /// Reads the feed and keeps the shell badge in step with it.
  Future<ActivityFeed> _loadActivity() async {
    final loader = widget.activityFeedLoader ?? _loadActivityFeedFromJournal;
    // Titles may not be cached yet when Activity is the first destination the
    // user opens; read the sessions once so rows are not all untitled. A
    // failed read degrades a row's title, never the timeline itself.
    if (_sessionTitles.isEmpty) {
      try {
        _cacheSessionTitles(await _loadSessions());
      } catch (_) {}
    }
    final feed = await loader(widget.connection, _sessionTitles);
    final inboxCount = feed.groups
        .where(
          (group) =>
              group.kind == ActivityGroupKind.needsYou ||
              group.kind == ActivityGroupKind.failed,
        )
        .fold<int>(0, (count, group) => count + group.totalCount);
    if (mounted &&
        (feed.blockedCount != _activityBlockedCount ||
            inboxCount != _inboxActionCount)) {
      // Deferred: the pane calls this from its own build-triggered load, and
      // setState during that frame would rebuild the shell mid-layout.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        setState(() {
          _activityBlockedCount = feed.blockedCount;
          _inboxActionCount = inboxCount;
        });
      });
    }
    return feed;
  }

  /// Live inputs for the Activity feed: observed frames + the prompt registry.
  /// Both are process-scoped; a listener therefore survives tab switches and
  /// makes the destination update silently, without pull-to-refresh.
  Listenable? get _activityLiveSignals {
    final observed = _observedTurns;
    final client = widget.gatewayRegistry?.existingFor(widget.connection.id);
    final prompts = client?.pendingPrompts;
    if (observed == null && prompts == null) return null;
    return Listenable.merge([observed, prompts]);
  }

  /// Answers a prompt from its Activity/Inbox row without opening the chat.
  /// The registry owns the request, so this works for a session this screen
  /// has never mounted.
  Future<void> _respondToActivityPrompt(String requestId, String choice) async {
    final client = widget.gatewayRegistry?.existingFor(widget.connection.id);
    final answered =
        client?.respondToPendingPrompt(requestId, {'choice': choice}) ?? false;
    if (answered || !mounted) return;
    // The prompt expired (timeout / answered elsewhere) between the feed read
    // and the tap. Say so instead of looking like a dead button.
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(context.l10n.approval_no_longer_active)),
    );
  }

  Future<void> _refreshTurnSignals() async {
    HomeTurnSignals signals;
    try {
      signals = await _loadTurnSignals(widget.connection);
    } catch (_) {
      // A journal that cannot be read degrades the ranking, never the screen.
      signals = HomeTurnSignals.empty;
    }
    if (!mounted) return;
    setState(() => _turnSignals = signals);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _attachGatewayNotifications();
  }

  void _onGatewayConnectionForSessions(DesktopConnectionState state) {
    if (!mounted) return;
    // The client is often still connecting when the listener is attached.
    // Treat its first connected transition as the initial bind, not a
    // reconnect: the Chats pane's mount load already covers that moment.
    if (!_sessionsSeenConnected) {
      if (state == DesktopConnectionState.connected) {
        _sessionsSeenConnected = true;
        _sessionsWereDisconnected = false;
      } else {
        _sessionWatcher?.resetAttachments();
      }
      return;
    }
    final previous = _sessionsWereDisconnected
        ? DesktopConnectionState.disconnected
        : DesktopConnectionState.connected;
    if (shouldReloadSessionsForConnection(previous: previous, next: state)) {
      _sessionsReloadTick.value++;
    }
    if (state == DesktopConnectionState.connected) {
      _sessionsWereDisconnected = false;
      return;
    }
    _sessionsWereDisconnected = true;
    _sessionWatcher?.resetAttachments();
  }

  /// App-level notification wiring: watcher (attach running sessions), prompt
  /// notifier (approvals/input for any session), completion notifier.
  ///
  /// Attached once the gateway client exists. A REST-only connection has no
  /// shared client and therefore no prompts to notify about.
  void _attachGatewayNotifications() {
    if (_notificationsAttached) return;
    final registry = widget.gatewayRegistry;
    if (registry == null) return;
    // A legacy 8642 connection has no desktop socket: starting the watcher
    // would issue a failing `session.active_list` every five seconds forever.
    if (!usesDashboardRest(widget.connection)) return;
    final client = registry.clientFor(widget.connection);
    _notificationsAttached = true;
    _sessionsSeenConnected =
        client.connectionState == DesktopConnectionState.connected;
    final l10n = context.l10n;
    final watcher = LiveSessionWatcher(client: client);
    _sessionWatcher = watcher;
    // A fresh socket has no session attachments. Clear the watcher's cache on
    // every drop so its next tick re-activates running sessions; otherwise
    // approvals/clarify for an unwatched chat stay silent after reconnect.
    _sessionWatcherConnectionToken = client.addConnectionListener(
      _onGatewayConnectionForSessions,
    );
    watcher.start();
    _promptNotifier = PromptNotifier(
      notifications: TurnNotificationService.shared,
      titleFor: watcher.titleFor,
      isSessionVisible: (mobileId) =>
          mobileId != null && ChatVisibility.visible.shows(mobileId),
      formatTitle: ({required approval, sessionTitle}) {
        final base = approval ? l10n.approval_needed : l10n.input_needed;
        return sessionTitle == null || sessionTitle.isEmpty
            ? base
            : '$base — $sessionTitle';
      },
      approveLabel: () => l10n.approve,
      denyLabel: () => l10n.deny,
    )..attach(client.pendingPrompts, connectionId: widget.connection.id);
    // The Activity badge must react to a prompt arriving while the user sits
    // on Projects/More, not only when the Activity pane loads.
    void onPromptsChanged() {
      if (!mounted) return;
      final pending = client.pendingPrompts.value.length;
      if (pending != _activityBlockedCount) {
        setState(() => _activityBlockedCount = pending);
      }
    }

    _promptBadgeSource = client.pendingPrompts;
    _promptBadgeListener = onPromptsChanged;
    client.pendingPrompts.addListener(onPromptsChanged);
    final observed = ObservedTurnStore();
    _observedTurns = observed;
    unawaited(observed.load());
    _observedTurnsToken = client.addGlobalEventListener((event, mobileId) {
      if (event.type == 'sessions.changed') {
        _sessionsChangedTick.value++;
        return;
      }
      if (event.type == 'projects.changed') {
        _projectsChangedTick.value++;
        return;
      }
      final gatewayId = event.data['session_id']?.toString() ?? '';
      observed.observe(event, mobileId, title: watcher.titleFor(gatewayId));
    });
    _completionNotifier = TurnCompletionNotifier(
      notifications: TurnNotificationService.shared,
      titleFor: watcher.titleFor,
      isSessionVisible: (gatewaySessionId) {
        final mobileId = client.mobileSessionIdForGateway(gatewaySessionId);
        return mobileId != null && ChatVisibility.visible.shows(mobileId);
      },
      formatTitle: ({required failed, sessionTitle}) {
        final base = failed ? l10n.the_turn_failed : l10n.hermes_response_ready;
        return sessionTitle == null || sessionTitle.isEmpty
            ? base
            : '$base — $sessionTitle';
      },
    )..attach(client, connectionId: widget.connection.id);
    unawaited(TurnNotificationService.shared.ensureInitialized());
    unawaited(
      KeepAliveController.shared.syncForConnections(hasGatewayConnection: true),
    );
  }

  @override
  void initState() {
    super.initState();
    _pluginCapability = PluginCapabilityStore(
      pluginId: 'user-todo',
      loadPlugins: () => _pluginDashboard.apiGetPublicList(
        'dashboard/plugins',
        queryParameters: widget.connection.profileQuery,
      ),
      loadEnabled: () =>
          PluginPreferences.isEnabled(widget.connection.id, 'user-todo'),
    )..addListener(_onPluginCapabilityChanged);
    unawaited(_pluginCapability.refresh());
    _initialization = _initialize();
    final legacyText = widget.initialSharedText?.trim();
    final sharedPayload =
        widget.initialSharedPayload ??
        (legacyText == null || legacyText.isEmpty
            ? null
            : AndroidSharePayload(text: legacyText));
    if (sharedPayload != null && !sharedPayload.isEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_startSharedChat(sharedPayload));
      });
    } else if (widget.initialQuickChat) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_startQuickChat());
      });
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_promptForUpdateOnLaunch());
      });
    }
  }

  void _onPluginCapabilityChanged() {
    if (mounted) setState(() {});
  }

  DashboardClient get _pluginDashboard {
    final registry = widget.gatewayRegistry;
    if (registry != null) {
      return registry.clientFor(widget.connection).dashboard;
    }
    return _ownedPluginDashboard ??= buildConnectionDashboard(
      widget.connection,
    );
  }

  /// Advisory only: a launch must never be delayed or blocked by this check.
  Future<void> _promptForUpdateOnLaunch() async {
    try {
      final service = widget.updateService ?? AppUpdateService();
      final current =
          await (widget.installedVersionLoader ?? installedAppVersion)();
      if (current == null || !mounted) return;
      final release = await service.launchPromptRelease(
        currentVersion: current,
      );
      if (release == null || !mounted) return;
      if (ModalRoute.of(context)?.isCurrent != true) return;
      final action = await showUpdateAvailableDialog(context, release: release);
      if (action == UpdatePromptAction.skipVersion) {
        await service.skipVersion(release.version);
      }
    } catch (_) {
      // Offline, malformed feed, no browser: the launch stays untouched.
    }
  }

  Future<void> _startQuickChat() async {
    await _initialization;
    if (!mounted) return;
    final draft = buildNewChatDraft(
      l10n: context.l10n,
      mode: NewChatMode.quickChat,
      sessionId:
          (widget.newChatSessionIdFactory ??
                  GatewayChatClient.generateSessionId)
              .call(),
      now: DateTime.now(),
    );
    final expiresAt = draft.expiresAt;
    if (expiresAt != null) {
      try {
        await (await _quickChatStore()).record(
          draft.session.id,
          expiresAt: expiresAt,
        );
      } catch (_) {}
    }
    if (!mounted) return;
    await _finishNewChat(draft);
  }

  Future<void> _startSharedChat(AndroidSharePayload payload) async {
    await _initialization;
    if (!mounted) return;

    final text = payload.text ?? '';
    final projectsView = await _projectsForNewChat();
    if (!mounted) return;
    final activeProjects = projectsView.projects
        .where((project) => !project.archived)
        .toList();
    final decision = await showModalBottomSheet<ShareTextDecision>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => ShareTextReviewSheet(
        sharedText: text,
        sharedFiles: payload.files,
        projectChatEnabled: activeProjects.isNotEmpty,
      ),
    );
    if (decision == null || !mounted) return;

    HermesProject? project;
    if (decision.mode == NewChatMode.projectChat) {
      project = activeProjects.length == 1
          ? activeProjects.single
          : await showModalBottomSheet<HermesProject>(
              context: context,
              isScrollControlled: true,
              builder: (_) => ProjectPickerSheet(projects: activeProjects),
            );
      if (project == null || !mounted) return;
    }

    List<AttachmentDraft> attachments;
    try {
      attachments = payload.files.isEmpty
          ? const []
          : await (widget.sharedAttachmentPreparer ??
                    (files) => prepareAndroidSharedFiles(files))
                .call(payload.files);
    } on AttachmentDraftException catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(error.message)));
      return;
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(context.l10n.couldn_t_prepare_the_shared_files)),
      );
      return;
    }
    if (!mounted) return;

    final draft = buildNewChatDraft(
      l10n: context.l10n,
      mode: decision.mode,
      sessionId:
          (widget.newChatSessionIdFactory ??
                  GatewayChatClient.generateSessionId)
              .call(),
      now: DateTime.now(),
      project: project,
    );
    final expiresAt = draft.expiresAt;
    if (draft.isQuick && expiresAt != null) {
      try {
        final store = await _quickChatStore();
        await store.record(draft.session.id, expiresAt: expiresAt);
      } catch (_) {}
    }
    if (!mounted) return;
    await _finishNewChat(
      draft,
      initialComposerText: buildSharedPrompt(
        decision.action,
        text,
        hasAttachments: attachments.isNotEmpty,
        l10n: context.l10n,
      ),
      initialAttachmentDrafts: attachments,
    );
  }

  @override
  void dispose() {
    final badgeSource = _promptBadgeSource;
    final badgeListener = _promptBadgeListener;
    if (badgeSource != null && badgeListener != null) {
      badgeSource.removeListener(badgeListener);
    }
    _sessionWatcher?.stop();
    final watcherToken = _sessionWatcherConnectionToken;
    final watcherClient = widget.gatewayRegistry?.existingFor(
      widget.connection.id,
    );
    if (watcherToken != null && watcherClient != null) {
      watcherClient.removeConnectionListener(watcherToken);
    }
    _promptNotifier?.detach();
    _completionNotifier?.detach();
    _sessionsChangedTick.dispose();
    _sessionsReloadTick.dispose();
    _projectsChangedTick.dispose();
    final observedToken = _observedTurnsToken;
    final observedClient = widget.gatewayRegistry?.existingFor(
      widget.connection.id,
    );
    if (observedToken != null && observedClient != null) {
      observedClient.removeGlobalEventListener(observedToken);
    }
    // Only tear down what this screen created; an injected repository stays
    // owned by whoever supplied it.
    if (_ownsRepository) {
      unawaited(_repository?.close());
      _ownedGateway?.close();
    }
    // Screen-owned transport clients close with the screen — both hold live
    // http.Client pools that leak otherwise.
    _sessionsApi?.close();
    _archivedSessionsClient?.close();
    _pluginCapability.removeListener(_onPluginCapabilityChanged);
    _pluginCapability.dispose();
    if (widget.gatewayRegistry == null) _ownedPluginDashboard?.close();
    _observedTurns?.dispose();
    super.dispose();
  }

  Future<void> _initialize() async {
    final factory = widget.repositoryFactory;
    // The legacy local Spaces store is read-only here: it exists so the
    // migration preview can show what still lives on the phone.
    final preferences = await SharedPreferences.getInstance();
    if (!mounted) return;
    final spaceStore = ChatSpaceStore(
      preferences,
      connectionId: widget.connection.id,
    );
    _pinStore = LocalChatPinStore(
      preferences,
      connectionId: widget.connection.id,
    );

    if (factory != null) {
      final repository = factory(widget.connection);
      if (!mounted) return;
      setState(() {
        _repository = repository;
        _spaceStore = spaceStore;
        _ownsRepository = false;
        _initialized = true;
      });
      unawaited(_migrateLegacyPins());
      return;
    }

    // Projects live on the Desktop Gateway JSON-RPC transport; a legacy REST
    // connection simply has nowhere to ask.
    final gatewayUrl = widget.connection.desktopGatewayUrl?.trim() ?? '';
    if (gatewayUrl.isEmpty) {
      if (mounted) setState(() => _initialized = true);
      return;
    }

    try {
      final gateway = DesktopGatewayClient.fromConnection(widget.connection);
      if (!mounted) {
        gateway.close();
        return;
      }
      setState(() {
        _ownedGateway = gateway;
        _repository = ProjectsRepository(
          client: gateway.projects,
          preferences: preferences,
          connectionId: widget.connection.id,
          folderProvisioner: DashboardFolderProvisioner(gateway.dashboard),
        );
        _spaceStore = spaceStore;
        _ownsRepository = true;
        _initialized = true;
      });
      unawaited(_migrateLegacyPins());
    } catch (_) {
      // A malformed gateway URL is a configuration problem, not a crash: fall
      // through to the same explanation a legacy connection gets.
      if (mounted) setState(() => _initialized = true);
    }
  }

  Widget _pane(BuildContext context, HermesDestination destination) {
    switch (destination) {
      case HermesDestination.chats:
        return WorkspaceSessionsScreen(
          title: context.l10n.chats,
          view: WorkspaceSessionView.all,
          embedded: true,
          pinStore: _pinStore,
          onSetPinned: usesDashboardRest(widget.connection)
              ? _setSessionPinned
              : null,
          onSetArchived: usesDashboardRest(widget.connection)
              ? _setSessionArchived
              : null,
          onRename: usesDashboardRest(widget.connection)
              ? _renameSession
              : null,
          refreshInterval: widget.sessionsRefreshInterval,
          refreshSignal: _sessionsChangedTick,
          reloadSignal: _sessionsReloadTick,
          load: _loadWorkspaceSessionsData,
          loadHead: _loadSessionsHead,
          loadMore: _loadMoreWorkspaceSessions,
          onOpenSession: (session) => unawaited(
            _openSession(session, projectName: _chatProjectLabels[session.id]),
          ),
          // The Unassigned chip inside this browser gets the same
          // move-to-project affordance as the standalone Unassigned view.
          onPromote: _moveUnassignedChat,
        );
      case HermesDestination.projects:
        final repository = _repository;
        if (!_initialized) {
          return const Padding(
            padding: EdgeInsets.only(top: HermesSpacing.lg),
            child: LoadingSkeleton(rows: 4),
          );
        }
        if (repository == null) {
          return ErrorState.unsupported(
            title: context.l10n.projects_unavailable,
            message: context
                .l10n
                .projects_need_a_desktop_gateway_connection_add_the_desktop_gateway,
          );
        }
        return ProjectsPane(
          repository: repository,
          onProjectSelected: (projectId) => _openProject(repository, projectId),
          spaceStore: _spaceStore,
          refreshSignal: _projectsChangedTick,
        );
      case HermesDestination.crons:
        return CronsPane(
          upcoming: CronUpcomingPane(
            key: _cronUpcomingKey,
            connection: widget.connection,
            refreshInterval: widget.sessionsRefreshInterval,
            onOpenManager: usesDashboardRest(widget.connection)
                ? _openCronManager
                : null,
          ),
          history: WorkspaceSessionsScreen(
            title: context.l10n.crons,
            view: WorkspaceSessionView.all,
            embedded: true,
            crons: true,
            pinStore: _pinStore,
            refreshInterval: widget.sessionsRefreshInterval,
            load: _loadWorkspaceSessionsData,
            loadHead: _loadSessionsHead,
            loadMore: _loadMoreWorkspaceSessions,
            onOpenSession: (session) => unawaited(
              _openSession(
                session,
                projectName: _chatProjectLabels[session.id],
              ),
            ),
          ),
        );
      case HermesDestination.activity:
        return ActivityPane(
          key: _activityKey,
          loadFeed: _loadActivity,
          liveUpdates: _activityLiveSignals,
          onOpenItem: _openActivityItem,
          onRespondPrompt: _respondToActivityPrompt,
          blockedOnly: true,
        );
      case HermesDestination.more:
        return ListenableBuilder(
          listenable: _pluginCapability,
          builder: (context, _) => MorePane(
            sections: buildMoreSections(
              dashboardReachable: _dashboardReachable,
              l10n: context.l10n,
              userTodo: _pluginCapability.snapshot,
            ),
            onSelect: _openMoreEntry,
          ),
        );
    }
  }

  /// The dashboard only exists when the connection names a host to reach it
  /// on. Without one, every dashboard-backed entry is disabled *with a reason*
  /// rather than hidden, per the roadmap's capability-discovery rule.
  bool get _dashboardReachable => widget.connection.host.trim().isNotEmpty;

  /// The dashboard origin, which is not the gateway chat origin: it has its
  /// own port and optional path prefix.
  String get _dashboardUrl {
    final connection = widget.connection;
    final scheme = connection.useHttps ? 'https' : 'http';
    return SavedConnection.joinBaseUrl(
      '$scheme://${connection.host}:${connection.dashboardPort}',
      connection.dashboardPrefix ?? '',
    );
  }

  Future<void> _openDashboard() async {
    final launcher = widget.onOpenDashboard;
    if (launcher != null) {
      await launcher(_dashboardUrl);
      return;
    }
    final uri = Uri.tryParse(_dashboardUrl);
    if (uri == null) return;
    final launched = await launchUrl(uri, mode: LaunchMode.externalApplication);
    if (launched || !mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(context.l10n.could_not_open_the_hermes_dashboard)),
    );
  }

  Future<void> _push(Widget screen) {
    return Navigator.of(
      context,
    ).push(MaterialPageRoute<void>(builder: (_) => screen));
  }

  /// Opens a chat from the Home digest.
  ///
  /// A host that supplied [WorkspaceScreen.onOpenSession] owns navigation, so
  /// this screen must not also push a route underneath it. Otherwise it opens
  /// the chat itself and re-reads Home on return, because the reason a chat
  /// was blocked usually stops being true while the user is inside it.
  Future<void> _openSession(
    Session session, {
    String? projectName,
    String? projectWorkingDirectory,
    String? initialComposerText,
    List<AttachmentDraft> initialAttachmentDrafts = const [],
  }) async {
    final report = widget.onOpenSession;
    if (report != null) {
      report(session);
      return;
    }

    final builder = widget.sessionScreenBuilder;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) =>
            builder?.call(session) ??
            buildWorkspaceChatScreen(
              connection: widget.connection,
              session: session,
              projectName: projectName,
              projectWorkingDirectory: projectWorkingDirectory,
              initialComposerText: initialComposerText,
              initialAttachmentDrafts: initialAttachmentDrafts,
              turnApplicationController: widget.turnApplicationController,
              gatewayRegistry: widget.gatewayRegistry,
            ),
      ),
    );
    if (!mounted) return;
  }

  /// Opens one project's detail screen.
  ///
  /// A host that supplied [WorkspaceScreen.onOpenProject] owns navigation, so
  /// this screen must not also push a route underneath it — the same rule
  /// [_openSession] follows. Otherwise it opens the project itself, because a
  /// project card that does nothing is a dead end in the shell.
  Future<void> _openProject(
    ProjectsRepository repository,
    String projectId,
  ) async {
    final report = widget.onOpenProject;
    if (report != null) {
      report(projectId);
      return;
    }

    // The name is read from the list we already hold, so the screen opens with
    // the real title instead of "Untitled" until the drill-in lands.
    final known = repository.current.projects
        .where((project) => project.id == projectId)
        .firstOrNull;

    final project =
        known ??
        HermesProject(
          id: projectId,
          slug: projectId,
          name: context.l10n.project,
        );

    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ProjectDetailScreen(
          projectId: projectId,
          projectName: project.name,
          loadSessions: ({required bool refresh}) =>
              repository.projectSessions(projectId, refresh: refresh),
          onOpenSession: (session) => _openSession(
            session,
            projectName: project.name,
            projectWorkingDirectory: project.workingDirectory,
          ),
          onNewChat: () => _startProjectChat(project),
          projects: repository.current.projects,
          onMoveSession: (session, targetProjectId) =>
              repository.moveSessionToProject(
                session.id,
                targetProjectId,
                storedSessionKey: _ownedGateway?.storedSessionKeyFor(
                  session.id,
                ),
              ),
          onRenameProject: (name) => repository.rename(projectId, name),
          onArchiveProject: () => repository.archive(projectId),
          onDeleteProject: () => repository.delete(projectId),
        ),
      ),
    );
    if (mounted) {
      repository.invalidateProjects();
      _projectsChangedTick.value++;
      _sessionsReloadTick.value++;
    }
  }

  /// Opens the Home action Inbox. It deliberately reuses the Activity feed but
  /// filters out informational Running/Completed rows, so this route contains
  /// only work that can change what the user does next.
  void _openInbox() {
    _push(
      Scaffold(
        appBar: AppBar(title: Text(context.l10n.inbox)),
        body: ActivityPane(
          key: _inboxKey,
          loadFeed: _loadActivity,
          liveUpdates: _activityLiveSignals,
          onOpenItem: _openActivityItem,
          onRespondPrompt: _respondToActivityPrompt,
          actionableOnly: true,
        ),
      ),
    );
  }

  /// Opens the chat an Activity row belongs to.
  ///
  /// The journal outlives a deleted session, so a row can name a chat the
  /// gateway no longer has. Pushing a chat screen for it would open a surface
  /// that can never load, so an unknown session is a deliberate no-op rather
  /// than a broken navigation.
  Future<void> _openActivityItem(ActivityItem item) async {
    final session = _sessionForActivity(item);
    if (session == null) return;
    await _openSession(session);
    if (!mounted) return;
    unawaited(_activityKey.currentState?.refresh() ?? Future<void>.value());
    unawaited(_inboxKey.currentState?.refresh() ?? Future<void>.value());
  }

  /// The live session an Activity row points at, or `null` when the chat is
  /// no longer known.
  Session? _sessionForActivity(ActivityItem item) {
    if (item.sessionId.trim().isEmpty) return null;
    // A prompt can name a chat whose title was never cached (the session was
    // attached by the watcher, not opened). Opening it still shows the card —
    // an untitled chat is better than a tap that does nothing.
    final cachedTitle = _sessionTitles[item.sessionId];
    // A journal row for a deleted chat must not open a phantom screen; a live
    // prompt row may name a chat whose title was never cached, and opening it
    // is how the user reaches the question card.
    if (cachedTitle == null && item.promptRequestId == null) return null;
    final title = cachedTitle ?? item.title ?? '';
    return Session(
      id: item.sessionId,
      title: title,
      model: '',
      source: '',
      messageCount: 0,
      isActive: true,
      preview: '',
      startedAt: item.updatedAt.millisecondsSinceEpoch / 1000.0,
    );
  }

  /// The Projects state the New sheet reasons about.
  ///
  /// A connection with no Desktop Gateway has nowhere to host projects, which
  /// is the same situation for the user as a gateway that predates them: the
  /// mode is offered, disabled, with a reason.
  Future<ProjectsView> _projectsForNewChat() async {
    final repository = _repository;
    if (repository == null) {
      return const ProjectsView(support: ProjectsSupport.unsupported);
    }
    // Home may be the first screen the user ever opens, in which case nothing
    // has probed the gateway yet. Probe now rather than claiming `unknown`.
    if (repository.current.support == ProjectsSupport.unknown) {
      return repository.refresh();
    }
    return repository.current;
  }

  /// Starts directly inside a Project without asking the user to choose the
  /// mode or Project again. The same commit-before-open path is reused.
  Future<void> _startProjectChat(HermesProject project) async {
    final draft = buildNewChatDraft(
      l10n: context.l10n,
      mode: NewChatMode.projectChat,
      sessionId:
          (widget.newChatSessionIdFactory ??
                  GatewayChatClient.generateSessionId)
              .call(),
      now: DateTime.now(),
      project: project,
    );
    await _finishNewChat(draft);
  }

  /// Runs Home's global New affordance.
  ///
  /// Every product rule it depends on lives in `new_chat_options.dart`; this
  /// method only sequences the two questions (which mode, then which project)
  /// and opens the result.
  Future<void> _startNewChat() async {
    final view = await _projectsForNewChat();
    if (!mounted) return;

    final mode = await showModalBottomSheet<NewChatMode>(
      context: context,
      builder: (_) =>
          NewChatSheet(options: buildNewChatOptionsFor(context.l10n, view)),
    );
    if (mode == null || !mounted) return;

    HermesProject? project;
    if (mode == NewChatMode.projectChat) {
      final projects = view.projects
          .where((candidate) => !candidate.archived)
          .toList();
      if (projects.isEmpty) return;
      // A single project carries no decision, so do not charge a tap for it.
      project = projects.length == 1
          ? projects.single
          : await showModalBottomSheet<HermesProject>(
              context: context,
              isScrollControlled: true,
              builder: (_) => ProjectPickerSheet(projects: projects),
            );
      if (project == null || !mounted) return;
    }

    final draft = buildNewChatDraft(
      l10n: context.l10n,
      mode: mode,
      sessionId:
          (widget.newChatSessionIdFactory ??
                  GatewayChatClient.generateSessionId)
              .call(),
      now: DateTime.now(),
      project: project,
    );

    // Start the retention clock now, before the chat opens. Recorded even
    // when a host owns navigation: the lifecycle belongs to the chat, not to
    // whoever displays it. A failure costs the archive rule for this chat,
    // never the chat itself.
    final expiresAt = draft.expiresAt;
    if (draft.isQuick && expiresAt != null) {
      try {
        final store = await _quickChatStore();
        await store.record(draft.session.id, expiresAt: expiresAt);
      } catch (_) {}
      if (!mounted) return;
    }

    await _finishNewChat(draft);
  }

  /// Commits a drafted Project chat before exposing it to navigation.
  ///
  /// Stock-gateway-only path: the chat is opened with the Project's folder as
  /// its session `cwd` (threaded via `draft.projectWorkingDirectory` into
  /// `session.create`), and the gateway derives project membership from cwd
  /// (`project_for_path`) — the same way Hermes Desktop files chats. There
  /// is no pre-open assignment RPC to commit: `projects.assign_session`
  /// never shipped upstream, so there is nothing to fail or retry here.
  ///
  /// A Project with no folder cannot be bound this way (Android allows
  /// name-only Projects), so the message must not claim a folder that was
  /// never sent. The chat still opens; the user is told plainly it is
  /// unassigned and what to do about it.
  Future<void> _finishNewChat(
    NewChatDraft draft, {
    String? initialComposerText,
    List<AttachmentDraft> initialAttachmentDrafts = const [],
  }) async {
    if (draft.projectId != null) {
      final hasFolder =
          (draft.projectWorkingDirectory?.trim().isNotEmpty ?? false);
      if (!hasFolder && mounted) {
        final messenger = ScaffoldMessenger.of(context);
        messenger.hideCurrentSnackBar();
        messenger.showSnackBar(
          SnackBar(
            content: Text(
              context.l10n.this_project_has_no_folder_to_open_the_chat_in,
            ),
            duration: Duration(seconds: 6),
          ),
        );
      }
    }

    final report = widget.onNewChat;
    if (report != null) {
      report(draft);
      return;
    }
    await _openSession(
      draft.session,
      projectName: draft.projectName,
      projectWorkingDirectory: draft.projectWorkingDirectory,
      initialComposerText: initialComposerText,
      initialAttachmentDrafts: initialAttachmentDrafts,
    );
    // The chat is created on its first send inside ChatScreen; when the route
    // returns, the project's drill-in cache may already hold the pre-create
    // view. Invalidate the whole map (source project unknown) and let the
    // Projects pane refresh its counts.
    _repository?.invalidateProjects();
    if (mounted) {
      _projectsChangedTick.value++;
      _sessionsReloadTick.value++;
    }
  }

  Future<WorkspaceSessionsData> _loadWorkspaceSessionsData() async {
    final loadGeneration = ++_sessionsDataGeneration;
    // Chats is now the default surface: keep the Activity badge honest even
    // when Activity itself has never been opened.
    unawaited(_refreshActivityBadge());
    unawaited(_refreshTurnSignals());
    final sessions = await _loadSessions();
    if (loadGeneration == _sessionsDataGeneration) {
      _cacheSessionTitles(sessions);
    }
    unawaited(_refreshQuickChats(sessions));

    Set<String> claimed = const {};
    Map<String, String> projectLabels = const {};
    var projectsKnown = true;
    final repository = _repository;
    if (repository != null) {
      try {
        // The session list is the primary surface and must never wait on the
        // Projects transport: a wedged Desktop Gateway (unreachable host,
        // slow connect) would otherwise hide every conversation behind an
        // infinite skeleton. Bounded, best-effort, additive metadata only.
        final overview = await repository
            .overview(refresh: true)
            .timeout(const Duration(seconds: 8));
        claimed = {
          // scoped_session_ids is server-computed over EVERY tier including
          // the synthetic Home bucket, so it names unfiled chats too —
          // using it raw would make the Unassigned filter permanently
          // empty. A chat is claimed only when its owner is a real
          // project, not the Home bucket.
          for (final entry in overview.sessionProjects.entries)
            if (entry.value != ProjectsTreeOverview.noProjectId) entry.key,
        };
        // Best-effort session → project label from the server's full placement
        // map (every claimed chat names its owner, not just the top-N
        // previews). A conversation the map does not name stays honest as
        // "Unassigned" in the Chats row.
        projectLabels = {
          for (final entry in overview.sessionProjects.entries)
            if (overview.ownerLabelOf(entry.key) != null)
              entry.key: overview.ownerLabelOf(entry.key)!,
        };
      } catch (_) {
        // A gateway without projects.tree still gets All chats and Search.
        // But the claim map is UNKNOWN, not empty: the Unassigned chip
        // must not present every chat as unfiled on a timeout.
        projectsKnown = false;
      }
    }

    Set<String> archived = const {};
    try {
      final store = await _quickChatStore();
      archived = (await store.load()).archivedAt(DateTime.now());
    } catch (_) {
      // Quick-chat metadata is additive; session access must survive its loss.
    }

    // Server-archived chats come from the dashboard, not the gateway: the
    // api_server behind the chat transport ignores `archived` and never
    // returns archived rows (live-verified). Best-effort like the reads
    // above — a connection without dashboard credentials keeps the
    // Archived chip on quick-chat expiries only.
    List<Session> archivedSessions = const [];
    if (_dashboardReachable) {
      try {
        final dashboard = _archivedSessionsClient ??= DashboardClient(
          host: widget.connection.host,
          port: widget.connection.dashboardPort,
          useHttps: widget.connection.useHttps,
          pathPrefix: widget.connection.dashboardPrefix ?? '',
          proxied: widget.connection.dashboardProxied,
          username: widget.connection.dashboardUsername,
          password: widget.connection.dashboardPassword,
        );
        archivedSessions = await dashboard
            .getArchivedSessions(
              gatewayProfile: widget.connection.gatewayProfile,
            )
            .timeout(const Duration(seconds: 8));
      } catch (_) {
        // Same additive contract: no dashboard, no server-archived rows.
      }
    }

    if (loadGeneration == _sessionsDataGeneration && projectsKnown) {
      _chatProjectLabels = Map.unmodifiable(projectLabels);
    }
    Map<String, LiveWorkCounts> liveWork = const {};
    try {
      liveWork = await _loadLiveWorkRoster(
        sessions,
      ).timeout(const Duration(seconds: 5));
    } catch (_) {
      // Badges are additive; the chat list must load without them.
    }
    return WorkspaceSessionsData(
      sessions: sessions,
      claimedSessionIds: Set.unmodifiable(claimed),
      archivedQuickChatIds: Set.unmodifiable(archived),
      archivedSessions: List.unmodifiable(archivedSessions),
      liveWork: Map.unmodifiable(liveWork),
      projectLabels: _chatProjectLabels,
      projectsKnown: projectsKnown,
    );
  }

  /// Reads `subagent.roster` for the profiles represented in [sessions].
  ///
  /// The roster is profile-scoped, not session-scoped. Grouping first prevents
  /// a Bot/profile session's counts from leaking into the default profile and
  /// keeps one roster call per profile instead of one per row.
  Future<Map<String, LiveWorkCounts>> _loadLiveWorkRoster(
    List<Session> sessions,
  ) async {
    if (sessions.isEmpty) return const {};
    final gateway =
        _ownedGateway ??
        widget.gatewayRegistry?.existingFor(widget.connection.id);
    if (gateway == null) return const {};

    final profiles = <String>{};
    for (final session in sessions) {
      final profile = session.profile?.trim();
      if (profile != null && profile.isNotEmpty) {
        profiles.add(profile);
      }
    }
    final effectiveProfiles = profiles.isEmpty
        ? <String?>{widget.connection.gatewayProfile}
        : profiles.cast<String?>();

    final merged = <String, LiveWorkCounts>{};
    for (final profile in effectiveProfiles) {
      try {
        final counts = await gateway.liveWorkRoster(profile: profile);
        for (final entry in counts.entries) {
          final previous = merged[entry.key];
          merged[entry.key] = previous == null
              ? entry.value
              : LiveWorkCounts(
                  subagents: previous.subagents + entry.value.subagents,
                  background: previous.background + entry.value.background,
                );
        }
      } catch (_) {
        // An older gateway without subagent.roster simply has no badges.
      }
    }
    return merged;
  }

  void _openWorkspaceSessionView(WorkspaceSessionView view) {
    final title = switch (view) {
      WorkspaceSessionView.all => context.l10n.all_chats,
      WorkspaceSessionView.unassigned => context.l10n.unassigned_chats,
      WorkspaceSessionView.archivedQuick => context.l10n.archived_quick_chats,
      WorkspaceSessionView.search => context.l10n.search,
    };
    _push(
      WorkspaceSessionsScreen(
        title: title,
        view: view,
        pinStore: _pinStore,
        onSetPinned:
            usesDashboardRest(widget.connection) &&
                view != WorkspaceSessionView.archivedQuick
            ? _setSessionPinned
            : null,
        onSetArchived:
            usesDashboardRest(widget.connection) &&
                view != WorkspaceSessionView.archivedQuick
            ? _setSessionArchived
            : null,
        onRename:
            usesDashboardRest(widget.connection) &&
                view != WorkspaceSessionView.archivedQuick
            ? _renameSession
            : null,
        refreshInterval: widget.sessionsRefreshInterval,
        refreshSignal: _sessionsChangedTick,
        reloadSignal: _sessionsReloadTick,
        load: _loadWorkspaceSessionsData,
        loadHead: _loadSessionsHead,
        loadMore: _loadMoreWorkspaceSessions,
        onOpenSession: (session) => unawaited(_openSession(session)),
        onPromote: switch (view) {
          WorkspaceSessionView.archivedQuick => _promoteQuickChat,
          WorkspaceSessionView.unassigned => _moveUnassignedChat,
          WorkspaceSessionView.all || WorkspaceSessionView.search => null,
        },
      ),
    );
  }

  /// Files one unassigned chat into an existing Project.
  ///
  /// Same repository move as the quick-chat promotion (explicit assign,
  /// cwd re-home fallback on stock gateways); the only difference is no
  /// quick-chat store bookkeeping — the chat was never a quick chat.
  Future<String> _moveUnassignedChat(Session session) async {
    final repository = _repository;
    if (repository == null) {
      throw StateError('Projects are unavailable for this connection');
    }
    var view = repository.current;
    if (view.support == ProjectsSupport.unknown) {
      view = await repository.refresh();
    }
    final projects = view.projects
        .where((project) => !project.archived)
        .toList(growable: false);
    if (projects.isEmpty) {
      throw StateError('Create a Project before moving this chat');
    }

    if (!mounted) throw const QuickChatPromotionCancelled();
    final project = projects.length == 1
        ? projects.single
        : await showModalBottomSheet<HermesProject>(
            context: context,
            isScrollControlled: true,
            builder: (_) => ProjectPickerSheet(projects: projects),
          );
    if (project == null) throw const QuickChatPromotionCancelled();

    final reason = await repository.moveSessionToProject(
      session.id,
      project.id,
      storedSessionKey: _ownedGateway?.storedSessionKeyFor(session.id),
    );
    if (reason != null) {
      throw StateError(reason);
    }
    _sessionsDataGeneration++;
    _chatProjectLabels = Map.unmodifiable({
      ..._chatProjectLabels,
      session.id: project.name,
    });
    if (mounted) _projectsChangedTick.value++;
    if (mounted) _sessionsReloadTick.value++;
    return project.name;
  }

  Future<String> _promoteQuickChat(Session session) async {
    final repository = _repository;
    if (repository == null) {
      throw StateError('Projects are unavailable for this connection');
    }
    var view = repository.current;
    if (view.support == ProjectsSupport.unknown) {
      view = await repository.refresh();
    }
    final projects = view.projects
        .where((project) => !project.archived)
        .toList(growable: false);
    if (projects.isEmpty) {
      throw StateError('Create a Project before promoting this chat');
    }

    if (!mounted) throw const QuickChatPromotionCancelled();
    final project = projects.length == 1
        ? projects.single
        : await showModalBottomSheet<HermesProject>(
            context: context,
            isScrollControlled: true,
            builder: (_) => ProjectPickerSheet(projects: projects),
          );
    if (project == null) throw const QuickChatPromotionCancelled();

    final reason = await repository.moveSessionToProject(
      session.id,
      project.id,
    );
    if (reason != null) {
      throw StateError(reason);
    }
    await (await _quickChatStore()).promote(session.id);
    if (mounted) _projectsChangedTick.value++;
    if (mounted) _sessionsReloadTick.value++;
    if (mounted) {
      setState(() {
        _archivedQuickChats = {
          for (final id in _archivedQuickChats)
            if (id != session.id) id,
        };
      });
    }
    _sessionsDataGeneration++;
    _chatProjectLabels = Map.unmodifiable({
      ..._chatProjectLabels,
      session.id: project.name,
    });
    return project.name;
  }

  Future<void> _openFiles() async {
    final builder = widget.filesScreenBuilder;
    if (builder != null) {
      _push(builder(widget.connection));
      return;
    }
    final files = RemoteFilesClient.fromConnection(widget.connection);
    try {
      await Navigator.of(context).push(
        MaterialPageRoute<void>(builder: (_) => FilesScreen(files: files)),
      );
    } finally {
      files.close();
    }
  }

  void _openCronManager() {
    final connection = widget.connection;
    unawaited(
      Navigator.of(context)
          .push(
            MaterialPageRoute<void>(
              builder: (_) => CronScreen(connection: connection),
            ),
          )
          .then((_) => _cronUpcomingKey.currentState?.refresh()),
    );
  }

  void _openMoreEntry(MoreEntry entry) {
    final connection = widget.connection;
    switch (entry.id) {
      case 'unassigned':
        _openWorkspaceSessionView(WorkspaceSessionView.unassigned);
      case 'archived-quick':
        _openWorkspaceSessionView(WorkspaceSessionView.archivedQuick);
      case 'bots':
        final registry = widget.gatewayRegistry;
        final client =
            registry?.clientFor(connection) ??
            DesktopGatewayClient.fromConnection(connection);
        _push(
          BotsScreen(
            connection: connection,
            client: client,
            ownsClient: registry == null,
            onOpenSession: (session) => unawaited(_openSession(session)),
          ),
        );
      case 'files':
        unawaited(_openFiles());
      case 'cron':
        _push(CronScreen(connection: connection));
      case 'skills':
        _push(SkillsScreen(connection: connection));
      case 'memory':
        _push(MemoryScreen(connection: connection));
      case 'user-todo':
        final snapshot = _pluginCapability.snapshot;
        if (snapshot.status == PluginCapabilityStatus.idle ||
            snapshot.status == PluginCapabilityStatus.loading) {
          unawaited(_pluginCapability.refresh(force: true));
          return;
        }
        if (snapshot.status == PluginCapabilityStatus.available) {
          _push(
            UserTodoScreen(connection: connection, dashboard: _pluginDashboard),
          );
        } else if (snapshot.reason == PluginCapabilityReason.probeFailed) {
          unawaited(_pluginCapability.refresh(force: true));
        } else {
          unawaited(
            _push(
              SettingsScreen(
                connection: connection,
                userTodoCapability: _pluginCapability,
              ),
            ).then((_) {
              if (!mounted) return;
              unawaited(_pluginCapability.refresh(force: true));
            }),
          );
        }
      case 'settings':
        unawaited(
          _push(
            SettingsScreen(
              connection: connection,
              userTodoCapability: _pluginCapability,
            ),
          ).then((_) {
            if (!mounted) return;
            unawaited(_pluginCapability.refresh(force: true));
          }),
        );
      case 'dashboard':
        unawaited(_openDashboard());
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = HermesTokens.of(context);

    return Scaffold(
      // The nested HermesShell owns keyboard resizing and the bottom navigation.
      resizeToAvoidBottomInset: false,
      backgroundColor: tokens.surface,
      appBar: AppBar(
        title: Text(widget.connection.label),
        centerTitle: false,
        actions: [
          if (_destination == HermesDestination.chats) ...[
            IconButton(
              tooltip: _inboxActionCount == 0
                  ? context.l10n.open_inbox
                  : context.l10n.open_inbox_2(_inboxActionCount),
              onPressed: _openInbox,
              icon: Badge(
                isLabelVisible: _inboxActionCount > 0,
                label: Text('$_inboxActionCount'),
                child: const Icon(Icons.inbox_outlined),
              ),
            ),
            IconButton(
              tooltip: context.l10n.search_all_chats,
              onPressed: () =>
                  _openWorkspaceSessionView(WorkspaceSessionView.search),
              icon: const Icon(Icons.search),
            ),
          ],
        ],
      ),
      body: HermesShell(
        initialDestination: HermesDestination.chats,
        // The badge is the only attention signal visible from another
        // destination, so blocked work has to raise it even while the user is
        // in Projects or More.
        badges: {
          HermesDestination.chats: _turnSignals.attention.length,
          HermesDestination.activity: _activityBlockedCount,
        },
        onDestinationChanged: (destination) =>
            setState(() => _destination = destination),
        // The FAB belongs to the shell, not to this Scaffold: above the shell
        // it would float over the bottom bar and swallow taps on More.
        floatingActionButton: _destination == HermesDestination.chats
            ? FloatingActionButton.extended(
                key: kWorkspaceNewChatButtonKey,
                // Unique tag: the workspace IndexedStack keeps ProjectsPane's own
                // FAB alive in the same route, so the default tag would clash.
                heroTag: 'workspace-new-chat-fab',
                onPressed: () => unawaited(_startNewChat()),
                icon: const Icon(Icons.add),
                label: Text(context.l10n.new_label),
              )
            : null,
        builder: _pane,
      ),
    );
  }
}
