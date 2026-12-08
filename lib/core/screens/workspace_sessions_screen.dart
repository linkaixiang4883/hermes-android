import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../models/live_work.dart';
import '../models/session.dart';
import '../services/hermes_rest_client.dart';
import '../services/local_chat_pin_store.dart';
import '../theme/hermes_theme.dart';
import '../utils/relative_time.dart';
import '../widgets/hermes_components.dart';
import '../widgets/hermes_shell.dart';
import '../widgets/session_name_dialog.dart';

import 'package:hermes_android/core/l10n/l10n.dart';

const kWorkspaceSessionSearchKey = Key('workspace-session-search');

enum WorkspaceSessionView { all, unassigned, archivedQuick, search }

/// The chip filters the Chats browser offers (decision #4 of the final UI
/// spec): every conversation, recent activity, unassigned, and archived.
enum WorkspaceChatsFilter {
  all,
  recent,
  unassigned,
  archived;

  String label(AppLocalizations l10n) {
    return switch (this) {
      WorkspaceChatsFilter.all => l10n.filter_all,
      WorkspaceChatsFilter.recent => l10n.filter_recent,
      WorkspaceChatsFilter.unassigned => l10n.unassigned,
      WorkspaceChatsFilter.archived => l10n.archived,
    };
  }
}

/// How recently a conversation was last active, for date group headers.
enum ChatDateBucket {
  today,
  yesterday,
  thisWeek,
  earlier;

  String label(AppLocalizations l10n) {
    return switch (this) {
      ChatDateBucket.today => l10n.date_today,
      ChatDateBucket.yesterday => l10n.date_yesterday,
      ChatDateBucket.thisWeek => l10n.this_week,
      ChatDateBucket.earlier => l10n.date_earlier,
    };
  }
}

/// How long "Recent" means in the Chats browser.
const Duration kRecentChatsWindow = Duration(days: 7);

/// Machine-generated session sources. The server's `projects.tree`
/// deliberately never claims these (`_PROJECT_TREE_EXCLUDED_SOURCES` in
/// tui_gateway/methods_projects.py), and `filing.suggest` skips them too —
/// automated runs carry no human filing intent. The Unassigned view must
/// mirror that exclusion or every cron run shows up as "unfiled" noise the
/// filing engine can never answer for. The Chats browser excludes them from
/// every chip (desktop parity): cron runs are browsed per-job from the
/// Cron screen's run list, not as chat-list entries.
const Set<String> kMachineSessionSources = {'cron', 'kanban', 'oneshot'};

bool isMachineSession(Session session) =>
    kMachineSessionSources.contains(session.source);

/// Cron runs are machine sessions with a scheduler source or a legacy
/// `cron_<job>_<time>` id. They are browsed in Crons, not in human Chats.
bool isCronSession(Session session) =>
    session.source == 'cron' || session.id.startsWith('cron_');

/// Cron browser filter. Mirrors [filterChats] but admits cron rows instead of
/// excluding machine sessions.
List<Session> filterCronChats({
  required List<Session> sessions,
  required WorkspaceChatsFilter filter,
  String query = '',
  DateTime? now,
}) {
  final current = now ?? DateTime.now();
  final normalized = query.trim().toLowerCase();
  final recentCutoff =
      current.subtract(kRecentChatsWindow).millisecondsSinceEpoch / 1000.0;
  return [
    for (final session in sessions)
      if (isCronSession(session) &&
          switch (filter) {
            WorkspaceChatsFilter.all => !session.archived,
            WorkspaceChatsFilter.recent =>
              !session.archived && session.lastActive >= recentCutoff,
            WorkspaceChatsFilter.archived => session.archived,
            WorkspaceChatsFilter.unassigned => false,
          } &&
          (normalized.isEmpty ||
              session.title.toLowerCase().contains(normalized) ||
              session.preview.toLowerCase().contains(normalized) ||
              session.id.toLowerCase().contains(normalized) ||
              session.model.toLowerCase().contains(normalized)))
        session,
  ];
}

/// Assigns a conversation to its date bucket, by calendar day.
ChatDateBucket chatDateBucket(DateTime now, double lastActiveSeconds) {
  final activity = DateTime.fromMillisecondsSinceEpoch(
    (lastActiveSeconds * 1000).round(),
  );
  final today = DateTime(now.year, now.month, now.day);
  final day = DateTime(activity.year, activity.month, activity.day);
  final diff = today.difference(day).inDays;
  if (diff <= 0) return ChatDateBucket.today;
  if (diff == 1) return ChatDateBucket.yesterday;
  if (diff < 7) return ChatDateBucket.thisWeek;
  return ChatDateBucket.earlier;
}

/// Filters and sorts the Chats browser list for one chip filter.
///
/// Sorting is always by most recent activity, so a conversation moving up in
/// the list is the honest signal that it changed. [now] is injectable so the
/// "Recent" window and date buckets are deterministic in tests.
List<Session> filterChats({
  required List<Session> sessions,
  required WorkspaceChatsFilter filter,
  Set<String> claimedSessionIds = const {},
  Set<String> archivedQuickChatIds = const {},
  String query = '',
  DateTime? now,
  bool projectsKnown = true,
}) {
  final current = now ?? DateTime.now();
  final normalized = query.trim().toLowerCase();
  final recentCutoff =
      current.subtract(kRecentChatsWindow).millisecondsSinceEpoch / 1000.0;

  final filtered = [
    for (final session in sessions)
      if (switch (filter) {
            // Machine-generated runs (cron/kanban/oneshot) never enter the
            // chat browser at all — the desktop's sidebar applies the same
            // exclusion (SIDEBAR_EXCLUDED_SOURCES in
            // use-session-list-actions.ts). Cron runs live in the Cron
            // screen's per-job run list instead, so the scheduler's
            // always-newest sessions can't crowd human chats out.
            WorkspaceChatsFilter.all =>
              !session.archived && !isMachineSession(session),
            WorkspaceChatsFilter.recent =>
              !session.archived &&
                  !isMachineSession(session) &&
                  session.lastActive >= recentCutoff,
            WorkspaceChatsFilter.unassigned =>
              // When the claim map is unknown (projects.tree timed out),
              // every chat would pass as 'unassigned' — a lie that turns
              // the whole archive into filing noise. Show none instead;
              // the UI surfaces the read failure.
              projectsKnown &&
                  !session.archived &&
                  !isMachineSession(session) &&
                  !claimedSessionIds.contains(session.id),
            WorkspaceChatsFilter.archived =>
              // Machine runs stay excluded even once archived — an archived
              // cron run is still cron noise, and its home is the Cron
              // screen's run drill-down. Quick-chat archives are human
              // rows and stay.
              !isMachineSession(session) &&
                  (session.archived ||
                      archivedQuickChatIds.contains(session.id)),
          } &&
          (normalized.isEmpty ||
              session.title.toLowerCase().contains(normalized) ||
              session.preview.toLowerCase().contains(normalized) ||
              session.id.toLowerCase().contains(normalized) ||
              session.model.toLowerCase().contains(normalized)))
        session,
  ]..sort((a, b) => b.lastActive.compareTo(a.lastActive));
  return filtered;
}

/// Groups conversations into date buckets, newest bucket first.
List<MapEntry<ChatDateBucket, List<Session>>> groupChatsByDate(
  DateTime now,
  List<Session> sessions,
) {
  final buckets = <ChatDateBucket, List<Session>>{
    for (final bucket in ChatDateBucket.values) bucket: <Session>[],
  };
  for (final session in sessions) {
    buckets[chatDateBucket(now, session.lastActive)]!.add(session);
  }
  return [
    for (final bucket in ChatDateBucket.values)
      if (buckets[bucket]!.isNotEmpty)
        MapEntry(bucket, List.unmodifiable(buckets[bucket]!)),
  ];
}

class WorkspaceSessionsData {
  final List<Session> sessions;
  final Set<String> claimedSessionIds;
  final Set<String> archivedQuickChatIds;

  /// Server-archived sessions, fetched from the dashboard's
  /// `archived=only` router. The gateway chat transport never returns
  /// archived rows, so without this the Archived chip only ever showed
  /// quick-chat expiries. Empty when the dashboard is unreachable — the
  /// chip then degrades to quick-chat-only rather than lying.
  final List<Session> archivedSessions;

  /// Best-effort stored-session-id → live-work counts from `subagent.roster`.
  /// Empty when the dashboard/gateway cannot answer; no badge is better than a
  /// stale one.
  final Map<String, LiveWorkCounts> liveWork;

  /// Best-effort session id → project label mapping.
  ///
  /// Built from the server `projects.tree` preview rows; a conversation whose
  /// project is unknown stays honest as "Unassigned" in the UI.
  final Map<String, String> projectLabels;

  /// Whether the claim map above actually reflects the server. False when
  /// `projects.tree` timed out or failed: an empty `claimedSessionIds` then
  /// means "unknown", not "nothing is filed", and the Unassigned chip must
  /// say so instead of presenting the whole archive as unfiled noise.
  final bool projectsKnown;

  WorkspaceSessionsData copyWith({List<Session>? sessions}) {
    return WorkspaceSessionsData(
      sessions: sessions ?? this.sessions,
      claimedSessionIds: claimedSessionIds,
      archivedQuickChatIds: archivedQuickChatIds,
      archivedSessions: archivedSessions,
      liveWork: liveWork,
      projectLabels: projectLabels,
      projectsKnown: projectsKnown,
    );
  }

  const WorkspaceSessionsData({
    this.sessions = const [],
    this.claimedSessionIds = const {},
    this.archivedQuickChatIds = const {},
    this.archivedSessions = const [],
    this.liveWork = const {},
    this.projectLabels = const {},
    this.projectsKnown = true,
  });
}

typedef WorkspaceSessionsLoader = Future<WorkspaceSessionsData> Function();

/// Moves a session and returns the destination Project label. Returning the
/// label lets the row update ownership and presentation in one state change,
/// without waiting for a second projects.tree request.
typedef WorkspaceSessionPromoter = Future<String> Function(Session session);

/// Persists a new session title. The V3 list owns the dialog; the workspace
/// owns the gateway call so the list does not need a second transport client.
typedef WorkspaceSessionRenamer =
    Future<void> Function(Session session, String title);

class QuickChatPromotionCancelled implements Exception {
  const QuickChatPromotionCancelled();
}

List<Session> filterWorkspaceSessions({
  required List<Session> sessions,
  required WorkspaceSessionView view,
  Set<String> claimedSessionIds = const {},
  Set<String> archivedQuickChatIds = const {},
  String query = '',
  bool projectsKnown = true,
}) {
  final normalized = query.trim().toLowerCase();
  return [
    for (final session in sessions)
      if (switch (view) {
            // Same contract as filterChats' unassigned chip: an unknown
            // claim map (projects.tree timed out) must not render every
            // chat as unfiled, and machine-source runs (cron/kanban/
            // oneshot) carry no human filing intent — they live in the
            // Cron screen's run drill-down, never in the Unassigned
            // bucket.
            WorkspaceSessionView.unassigned =>
              projectsKnown &&
                  !isMachineSession(session) &&
                  !claimedSessionIds.contains(session.id),
            WorkspaceSessionView.archivedQuick => archivedQuickChatIds.contains(
              session.id,
            ),
            // Machine sessions stay out of every human-facing list, the
            // archived view included — an archived cron run is still
            // cron noise. Quick-chat archives are human rows and stay.
            WorkspaceSessionView.all ||
            WorkspaceSessionView.search => !isMachineSession(session),
          } &&
          (normalized.isEmpty ||
              session.title.toLowerCase().contains(normalized) ||
              session.preview.toLowerCase().contains(normalized) ||
              session.id.toLowerCase().contains(normalized) ||
              session.model.toLowerCase().contains(normalized)))
        session,
  ];
}

class WorkspaceSessionsScreen extends StatefulWidget {
  final String title;
  final WorkspaceSessionView view;
  final WorkspaceSessionsLoader load;

  /// Cheap first-page refresh for the periodic tick. New/updated chats arrive
  /// at the top of the gateway's newest-first window, so re-paging the whole
  /// history every interval bought nothing. Null falls back to [load].
  final Future<List<Session>> Function()? loadHead;

  /// Next page of the global list, requested when the visible list nears its
  /// end. Without it the pane would only ever show the first 100 chats.
  final Future<List<Session>> Function(int offset)? loadMore;

  final ValueChanged<Session> onOpenSession;
  final WorkspaceSessionPromoter? onPromote;
  final LocalChatPinStore? pinStore;

  /// Persists a server-owned pin. Returning false means the gateway refused
  /// to confirm the requested state; throwing [SyncedPinsUnsupportedException]
  /// tells the row to fall back to the device-only pin.
  final Future<bool> Function(Session session, bool pinned)? onSetPinned;

  /// Persists the server-owned archive flag. Null keeps the archive action
  /// hidden (Crons and legacy-only views).
  final Future<bool> Function(Session session, bool archived)? onSetArchived;

  /// Renames a session through the gateway. Null keeps the rename action
  /// hidden (Crons and legacy-only views).
  final WorkspaceSessionRenamer? onRename;

  final bool embedded;

  /// Render only cron runs (the Crons destination), not human chats.
  final bool crons;

  /// Clock injection for deterministic filter/date tests. When null the
  /// screen uses `DateTime.now()`.
  final DateTime? now;

  /// Periodic silent refresh for the running/idle chips. Null (the default,
  /// used by tests that drive loads explicitly) disables the timer; the
  /// production surfaces pass a modest interval.
  final Duration? refreshInterval;

  /// Bumped by the owning workspace when the gateway reports
  /// `sessions.changed`. The screen owns visibility and the single-flight
  /// head load, so the signal is consumed here rather than in the shell.
  final ValueListenable<int>? refreshSignal;

  /// Bumped after a local Project create/move. A head merge keeps the old
  /// `projectLabels` map, so ownership changes need a full reload (which
  /// re-reads `projects.tree`) instead of the cheap head refresh.
  final ValueListenable<int>? reloadSignal;

  const WorkspaceSessionsScreen({
    required this.title,
    required this.view,
    required this.load,
    this.loadHead,
    required this.onOpenSession,
    this.loadMore,
    this.onPromote,
    this.pinStore,
    this.onSetPinned,
    this.onSetArchived,
    this.onRename,
    this.embedded = false,
    this.crons = false,
    this.now,
    this.refreshInterval,
    this.refreshSignal,
    this.reloadSignal,
    super.key,
  });

  @override
  State<WorkspaceSessionsScreen> createState() =>
      _WorkspaceSessionsScreenState();
}

class _WorkspaceSessionsScreenState extends State<WorkspaceSessionsScreen>
    with WidgetsBindingObserver {
  WorkspaceSessionsData? _data;
  Object? _error;
  String _query = '';
  final Set<String> _promoting = {};
  final Set<String> _pinChanges = {};
  List<String> _pinnedIds = const [];

  /// Periodic silent refresh so running/idle chips stay honest while the
  /// list is actually visible (not behind a pushed chat, another shell tab,
  /// or a backgrounded app).
  Timer? _refreshTimer;
  Timer? _changeDebounce;
  bool _changeRefreshPending = false;
  bool _fullReloadPending = false;
  bool _visible = true;
  bool _wasBackgrounded = false;

  /// Coalesces refresh ticks with manual pulls: a slow load must never
  /// overlap the next tick (an older completion would win the setState).
  bool _loadInFlight = false;

  static const int _pageSize = 100;
  final ScrollController _scroll = ScrollController();
  bool _loadingMore = false;
  bool _loadMorePending = false;
  bool _canLoadMore = true;
  bool _hasTailRows = false;
  Set<String> _lastHeadIds = const {};
  int _nextOffset = _pageSize;

  /// Bumped by every full/head refresh. A load-more that started before a
  /// refresh must not write its stale page over the newer list (and vice
  /// versa); this is the same generation guard `WorkspaceSessionsScreen`
  /// uses.
  int _generation = 0;

  /// The active chip filter in the embedded Chats browser.
  WorkspaceChatsFilter _filter = WorkspaceChatsFilter.all;

  /// Injectable clock for deterministic tests.
  DateTime get _now => widget.now ?? DateTime.now();

  /// Whether the current surface is an Unassigned one (standalone view or
  /// the embedded chip browser with the Unassigned chip active).
  bool get _isUnassignedSurface =>
      widget.view == WorkspaceSessionView.unassigned ||
      (widget.embedded && _filter == WorkspaceChatsFilter.unassigned);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _scroll.addListener(_onScroll);
    widget.refreshSignal?.addListener(_onRefreshSignal);
    widget.reloadSignal?.addListener(_onReloadSignal);
    unawaited(_load());
  }

  @override
  void dispose() {
    widget.refreshSignal?.removeListener(_onRefreshSignal);
    widget.reloadSignal?.removeListener(_onReloadSignal);
    _changeDebounce?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    _refreshTimer?.cancel();
    _scroll.dispose();
    super.dispose();
  }

  void _onRefreshSignal() {
    _changeDebounce?.cancel();
    _changeDebounce = Timer(const Duration(milliseconds: 400), () {
      if (!mounted) return;
      if (_computeVisible()) {
        if (_loadInFlight) {
          _changeRefreshPending = true;
        } else {
          unawaited(_load(headOnly: true));
        }
      } else {
        _changeRefreshPending = true;
      }
    });
  }

  void _onReloadSignal() {
    if (!mounted) return;
    if (_computeVisible()) {
      if (_loadInFlight) {
        _fullReloadPending = true;
      } else {
        _fullReloadPending = false;
        _changeRefreshPending = false;
        unawaited(_load());
      }
    } else {
      _fullReloadPending = true;
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncRefreshTimer();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      _wasBackgrounded = true;
    }
    if (state == AppLifecycleState.resumed && _wasBackgrounded) {
      _wasBackgrounded = false;
      // Consume an already-queued full reload first; leave it queued when a
      // load is in flight so _load's finally can run it after that response.
      final hadFullReloadPending = _fullReloadPending;
      _syncRefreshTimer();
      if (hadFullReloadPending) return;
      if (_loadInFlight) {
        _fullReloadPending = true;
      } else {
        _onReloadSignal();
      }
      return;
    }
    _syncRefreshTimer();
  }

  /// True when this pane is on screen: the route is current (no chat pushed
  /// over it), the shell tab is selected, and the app is foregrounded.
  bool _computeVisible() {
    if (!(ModalRoute.of(context)?.isCurrent ?? true)) return false;
    if (!HermesPaneVisibility.of(context)) return false;
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    return lifecycle == null || lifecycle == AppLifecycleState.resumed;
  }

  /// Starts the periodic refresh only while visible: hidden panes must not
  /// hit the gateway, and the pull-to-refresh keeps working regardless.
  void _syncRefreshTimer() {
    final visible = _computeVisible();
    if (visible == _visible && _refreshTimer != null) return;
    final becameVisible = visible && !_visible;
    _visible = visible;
    _refreshTimer?.cancel();
    _refreshTimer = null;
    if (becameVisible) {
      if (_fullReloadPending) {
        if (!_loadInFlight) {
          _fullReloadPending = false;
          _changeRefreshPending = false;
          unawaited(_load());
        }
        // If a load is already in flight, leave the pending flag for its
        // finally block; consuming it here would silently drop the reload.
      } else if (_changeRefreshPending) {
        if (!_loadInFlight) {
          _changeRefreshPending = false;
          unawaited(_load(headOnly: true));
        }
      } else {
        unawaited(_refreshPins());
      }
    }
    final interval = widget.refreshInterval;
    if (interval == null || !visible) return;
    _refreshTimer = Timer.periodic(interval, (_) {
      if (_visible) unawaited(_load(headOnly: true));
    });
  }

  Future<void> _refreshPins() async {
    final store = widget.pinStore;
    if (store == null) return;
    try {
      final pins = await store.load();
      if (mounted) setState(() => _pinnedIds = pins);
    } catch (_) {
      // A failed pin read must not hide conversations on a visible pane.
    }
  }

  /// Search filters locally, so it must see the whole list. Typing a query
  /// eagerly drains the remaining pages (bounded) instead of reporting
  /// "no matches" while older chats simply were not fetched yet.
  void _onSearchChanged(String value) {
    setState(() => _query = value);
    if (value.trim().isEmpty || widget.loadMore == null) return;
    unawaited(_loadAllForSearch());
  }

  Future<void> _loadAllForSearch() async {
    var guard = 0;
    while (mounted && _canLoadMore && widget.loadMore != null && guard < 20) {
      guard++;
      final before = _data?.sessions.length ?? 0;
      await _loadMore();
      final after = _data?.sessions.length ?? 0;
      if (after == before) break;
    }
  }

  void _onScroll() {
    if (!_scroll.hasClients) return;
    if (_scroll.position.extentAfter > 480) return;
    if (widget.loadMore != null) unawaited(_loadMore());
  }

  /// A filtered view can be shorter than the viewport, so no scroll event will
  /// ever ask for the next page. Pull pages until the list fills the viewport
  /// or the gateway says there is no more; bounded to avoid a runaway chain.
  Future<void> _autoFillIfShort() async {
    if (widget.loadMore == null) return;
    for (var guard = 0; guard < 20; guard++) {
      if (!mounted || !_canLoadMore) return;
      if (_scroll.hasClients && _scroll.position.extentAfter > 0) return;
      final before = _data?.sessions.length ?? 0;
      await _loadMore();
      final after = _data?.sessions.length ?? 0;
      if (after == before) return;
      await WidgetsBinding.instance.endOfFrame;
    }
  }

  void _scheduleAutoFill() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_autoFillIfShort());
    });
  }

  Future<void> _loadMore() async {
    final loadMore = widget.loadMore;
    final data = _data;
    if (loadMore == null || data == null || _loadingMore || !_canLoadMore) {
      return;
    }
    if (_loadInFlight) {
      // A scroll that lands during a head/full read is not a decision to stop
      // paging: remember it and retry once the current accumulator settles.
      _loadMorePending = true;
      return;
    }
    setState(() => _loadingMore = true);
    try {
      final generation = _generation;
      final offset = _nextOffset;
      final page = await loadMore(offset);
      if (!mounted) return;
      if (generation != _generation || offset != _nextOffset) {
        // A refresh replaced the accumulator while this page was in flight.
        setState(() => _loadingMore = false);
        return;
      }
      final latest = _data ?? data;
      final existing = {for (final session in latest.sessions) session.id};
      final incoming = [
        for (final session in page)
          if (!existing.contains(session.id)) session,
      ];
      setState(() {
        _data = latest.copyWith(sessions: [...latest.sessions, ...incoming]);
        _loadingMore = false;
        _canLoadMore = page.length >= _pageSize;
        // Latch: once any page advanced the offset, a later empty page (a
        // total that is an exact multiple of the page size, or a page of
        // duplicate pinned rows) must not erase the tail state.
        _hasTailRows = _hasTailRows || page.isNotEmpty;
        if (page.isNotEmpty) _nextOffset += _pageSize;
      });
    } catch (_) {
      if (mounted) setState(() => _loadingMore = false);
    }
  }

  Future<void> _refreshFromUser() => _load(queueIfBusy: true);

  Future<void> _load({bool headOnly = false, bool queueIfBusy = false}) async {
    if (_loadInFlight) {
      if (queueIfBusy) {
        // Pull-to-refresh and the error-page retry are explicit user actions:
        // queue a stronger load instead of silently dropping the gesture.
        if (headOnly) {
          _changeRefreshPending = true;
        } else {
          _fullReloadPending = true;
        }
      }
      return;
    }
    _loadInFlight = true;
    _generation++;
    final generation = _generation;
    try {
      final current = _data;
      final loadHead = widget.loadHead;
      if (headOnly && loadHead != null && current != null) {
        final head = await loadHead();
        if (!mounted || generation != _generation) return;
        // Merge onto the LATEST list: a load-more may have appended since the
        // snapshot above was taken, and overwriting it would drop those rows.
        final latest = _data ?? current;
        final headIds = {for (final session in head) session.id};
        // While the visible list is still the first page, its membership is
        // authoritative: rows that vanished from head were archived/deleted,
        // not an older page to preserve. Unlisted local pins are the one row
        // class the head endpoint cannot return, so keep those. Once loadMore
        // has advanced the offset, preserve the loaded tail.
        final previousHeadIds = _lastHeadIds;
        // A *short* head is authoritative for everything it used to contain:
        // an absent row was archived/deleted. A full head is not: an old row
        // can simply have been pushed past rank 100, so keep it as tail rather
        // than losing it until the next full reload.
        final headIsFull = head.length >= _pageSize;
        final merged = [
          ...head,
          for (final session in latest.sessions)
            if (!headIds.contains(session.id) &&
                (!previousHeadIds.contains(session.id) || headIsFull) &&
                (_hasTailRows ||
                    localPinIdForSession(session, _pinnedIds) != null))
              session,
        ];
        setState(() {
          _data = latest.copyWith(sessions: merged);
          _lastHeadIds = headIds;
          _error = null;
        });
        return;
      }
      final data = await widget.load();
      if (!mounted || generation != _generation) return;
      final pins = await widget.pinStore?.load() ?? const <String>[];
      if (!mounted || generation != _generation) return;
      if (mounted) {
        setState(() {
          _data = data;
          _nextOffset = _pageSize;
          _canLoadMore = true;
          _hasTailRows = false;
          _lastHeadIds = {
            for (final session in data.sessions.take(_pageSize)) session.id,
          };
          _pinnedIds = pins;
          _error = null;
        });
        _scheduleAutoFill();
      }
    } catch (error) {
      debugPrint('[workspace-sessions] load failed: $error');
      if (mounted) setState(() => _error = error);
    } finally {
      _loadInFlight = false;
      if (mounted && _fullReloadPending && _computeVisible()) {
        _fullReloadPending = false;
        _changeRefreshPending = false;
        unawaited(_load());
      } else if (mounted && _changeRefreshPending && _computeVisible()) {
        _changeRefreshPending = false;
        unawaited(_load(headOnly: true));
      }
      if (mounted && _loadMorePending) {
        _loadMorePending = false;
        if (_canLoadMore) unawaited(_loadMore());
      }
    }
  }

  Future<void> _promote(Session session) async {
    final promote = widget.onPromote;
    if (promote == null || _promoting.contains(session.id)) return;
    setState(() => _promoting.add(session.id));
    try {
      final projectLabel = await promote(session);
      if (!mounted) return;
      final data = _data;
      if (data != null) {
        setState(() {
          _data = WorkspaceSessionsData(
            sessions: data.sessions,
            // The move claims the chat: add it to the claim set so the
            // Unassigned view drops the row immediately instead of
            // waiting for the next reload.
            claimedSessionIds: {...data.claimedSessionIds, session.id},
            archivedQuickChatIds: {
              for (final id in data.archivedQuickChatIds)
                if (id != session.id) id,
            },
            // Ownership and its visible label are one piece of state. Updating
            // only claimedSessionIds made the row disappear from Unassigned,
            // then show "Unassigned" when All was selected immediately.
            projectLabels: {...data.projectLabels, session.id: projectLabel},
            archivedSessions: data.archivedSessions,
            projectsKnown: data.projectsKnown,
          );
          _promoting.remove(session.id);
        });
      }
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(context.l10n.moved_to_a_project)));
    } catch (error) {
      if (!mounted) return;
      setState(() => _promoting.remove(session.id));
      if (error is QuickChatPromotionCancelled) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          persist: false,
          content: Text(context.l10n.couldn_t_promote_conversation),
          action: SnackBarAction(
            label: context.l10n.retry,
            onPressed: () => unawaited(_promote(session)),
          ),
        ),
      );
    }
  }

  Future<void> _togglePin(Session session) async {
    final store = widget.pinStore;
    final setPinned = widget.onSetPinned;
    if (store == null || !_pinChanges.add(session.id)) return;
    try {
      final localPinId = localPinIdForSession(session, _pinnedIds);
      final currentlyPinned = session.pinned || localPinId != null;
      final nextPinned = !currentlyPinned;
      if (setPinned != null) {
        try {
          final confirmed = await setPinned(session, nextPinned);
          if (!mounted) return;
          // The server is authoritative once it confirms. Drop the legacy
          // device pin for this row so it cannot disagree after a refresh.
          if (localPinId != null) {
            final pins = await store.setPinned(localPinId, pinned: false);
            if (!mounted) return;
            setState(() => _pinnedIds = pins);
          }
          _applyPinned(session, confirmed);
          return;
        } on SyncedPinsUnsupportedException {
          // Older gateway: keep the device-only behavior, but say so rather
          // than pretending the server accepted the pin.
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text(context.l10n.chat_pin_server_unsupported)),
            );
          }
        }
      }
      final pins = await store.setPinned(
        localPinId ?? session.id,
        pinned: nextPinned,
      );
      if (mounted) setState(() => _pinnedIds = pins);
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(context.l10n.could_not_update_chat_pin)),
      );
    } finally {
      _pinChanges.remove(session.id);
    }
  }

  /// Applies a server-confirmed pin immediately, without waiting for the next
  /// list tick. Compression tips and roots are the same logical chat.
  void _applyPinned(Session session, bool pinned) {
    final data = _data;
    if (data == null) return;
    final rows = [
      for (final row in data.sessions)
        if (row.id == session.id ||
            (session.lineageRootId != null &&
                (row.id == session.lineageRootId ||
                    row.lineageRootId == session.lineageRootId)))
          row.withPinned(pinned)
        else
          row,
    ];
    setState(() => _data = data.copyWith(sessions: rows));
  }

  Future<void> _renameSession(Session session) async {
    final rename = widget.onRename;
    if (rename == null) return;
    final title = await showSessionNameDialog(
      context: context,
      title: context.l10n.rename_chat,
      initialValue: session.title,
      actionLabel: context.l10n.rename,
    );
    if (title == null || !mounted) return;
    try {
      await rename(session, title);
      if (!mounted) return;
      final data = _data;
      if (data != null) {
        final rows = [
          for (final row in data.sessions)
            if (row.id == session.id) row.withTitle(title) else row,
        ];
        setState(() => _data = data.copyWith(sessions: rows));
      }
      // No full reload here: renaming from page 2+ must not collapse the list
      // back to page 1, and the local patch already reflects the write.
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(context.l10n.could_not_rename_chat(error))),
      );
    }
  }

  Future<void> _archiveSession(Session session) async {
    final setArchived = widget.onSetArchived;
    final store = widget.pinStore;
    if (setArchived == null || !_pinChanges.add(session.id)) return;
    try {
      final archived = await setArchived(session, !session.archived);
      if (!mounted) return;
      if (archived && store != null) {
        final localPinId = localPinIdForSession(session, _pinnedIds);
        if (localPinId != null) {
          final pins = await store.setPinned(localPinId, pinned: false);
          if (!mounted) return;
          setState(() => _pinnedIds = pins);
        }
      }
      // The archive write also emits `sessions.changed`, which can start a
      // head refresh while this action is still awaiting. A full reload must
      // not be dropped by the single-flight guard, or the archived row stays
      // visible until the next app run.
      if (_loadInFlight) {
        _fullReloadPending = true;
      } else {
        await _load();
      }
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(context.l10n.could_not_update_chat_archive)),
      );
    } finally {
      _pinChanges.remove(session.id);
    }
  }

  @override
  Widget build(BuildContext context) {
    final data = _data;
    final body = data == null
        ? _error == null
              ? const Padding(
                  padding: EdgeInsets.only(top: HermesSpacing.lg),
                  child: LoadingSkeleton(rows: 5),
                )
              : ErrorState(
                  title: context.l10n.could_not_load_conversations,
                  message: context.l10n.check_the_connection_and_try_again,
                  onRetry: _refreshFromUser,
                )
        : _buildLoaded(data);
    if (widget.embedded) {
      return Material(color: Colors.transparent, child: body);
    }
    return Scaffold(
      appBar: AppBar(title: Text(widget.title)),
      body: body,
    );
  }

  Widget _buildLoaded(WorkspaceSessionsData data) {
    // The embedded browser filters over the union of the gateway's active
    // list and the dashboard's archived list: the Archived chip needs the
    // archived rows, and every other chip explicitly excludes
    // `session.archived`, so the union cannot leak them into All/Recent/
    // Unassigned. The two lists come from different backends at
    // different instants, so dedupe by id — the archived copy wins for
    // a session archived between the two fetches.
    final archivedIds = data.archivedSessions.map((s) => s.id).toSet();
    final unionSessions = <Session>[
      for (final s in data.sessions)
        if (!archivedIds.contains(s.id)) s,
      ...data.archivedSessions,
    ];
    final sessions = widget.embedded
        ? (widget.crons
              ? filterCronChats(
                  sessions: unionSessions,
                  filter: _filter,
                  query: _query,
                  now: _now,
                )
              : filterChats(
                  sessions: unionSessions,
                  filter: _filter,
                  claimedSessionIds: data.claimedSessionIds,
                  archivedQuickChatIds: data.archivedQuickChatIds,
                  query: _query,
                  now: _now,
                  projectsKnown: data.projectsKnown,
                ))
        : filterWorkspaceSessions(
            sessions: data.sessions,
            view: widget.view,
            claimedSessionIds: data.claimedSessionIds,
            archivedQuickChatIds: data.archivedQuickChatIds,
            query: _query,
            projectsKnown: data.projectsKnown,
          );

    final ordered = orderChatPins(sessions, _pinnedIds);
    bool isPinned(Session session) =>
        session.pinned || localPinIdForSession(session, _pinnedIds) != null;
    final pinnedSessions = ordered.where(isPinned).toList();
    final unpinnedSessions = ordered
        .where((session) => !isPinned(session))
        .toList();
    final groups = widget.embedded
        ? groupChatsByDate(_now, unpinnedSessions)
        : [
            MapEntry(
              ChatDateBucket.today,
              List<Session>.unmodifiable(unpinnedSessions),
            ),
          ];

    return RefreshIndicator(
      onRefresh: _refreshFromUser,
      child: ListView(
        controller: _scroll,
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(
          HermesSpacing.lg,
          HermesSpacing.md,
          HermesSpacing.lg,
          HermesSpacing.xl,
        ),
        children: [
          TextField(
            key: kWorkspaceSessionSearchKey,
            autofocus: widget.view == WorkspaceSessionView.search,
            decoration: InputDecoration(
              hintText: context.l10n.search_conversations,
              prefixIcon: const Icon(Icons.search),
              suffixIcon: _query.isEmpty
                  ? null
                  : IconButton(
                      tooltip: context.l10n.clear_search,
                      onPressed: () => setState(() => _query = ''),
                      icon: const Icon(Icons.clear),
                    ),
            ),
            onChanged: _onSearchChanged,
          ),
          if (widget.embedded) ...[
            const SizedBox(height: HermesSpacing.md),
            _buildChips(),
          ],
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(bottom: HermesSpacing.md),
              child: Card(
                color: Theme.of(context).colorScheme.errorContainer,
                child: Padding(
                  padding: const EdgeInsets.all(HermesSpacing.md),
                  child: Text(
                    context.l10n.could_not_refresh_conversations,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.onErrorContainer,
                    ),
                  ),
                ),
              ),
            ),
          const SizedBox(height: HermesSpacing.lg),
          if (sessions.isEmpty)
            EmptyState(
              icon: _emptyIcon,
              title: _query.isEmpty
                  ? context.l10n.nothing_here
                  : context.l10n.no_matches,
              message: _emptyMessage,
            )
          else ...[
            if (pinnedSessions.isNotEmpty) ...[
              Padding(
                padding: const EdgeInsets.only(
                  top: HermesSpacing.xs,
                  bottom: HermesSpacing.sm,
                ),
                child: Text(
                  widget.onSetPinned != null
                      ? context.l10n.pinned_chats
                      : context.l10n.pinned_on_this_device,
                  style: HermesTokens.of(context).typography.section,
                ),
              ),
              for (final session in pinnedSessions)
                Padding(
                  padding: const EdgeInsets.only(bottom: HermesSpacing.sm),
                  child: _buildSessionRow(session, data),
                ),
            ],
            for (final group in groups)
              if (group.value.isNotEmpty) ...[
                Padding(
                  padding: const EdgeInsets.only(
                    top: HermesSpacing.xs,
                    bottom: HermesSpacing.sm,
                  ),
                  child: Text(
                    widget.embedded
                        ? group.key.label(context.l10n)
                        : widget.title,
                    style: HermesTokens.of(context).typography.section,
                  ),
                ),
                for (final session in group.value)
                  Padding(
                    padding: const EdgeInsets.only(bottom: HermesSpacing.sm),
                    child: _buildSessionRow(session, data),
                  ),
              ],
          ],
          if (_loadingMore)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: HermesSpacing.md),
              child: Center(
                child: SizedBox.square(
                  dimension: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildChips() {
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          for (final filter in WorkspaceChatsFilter.values)
            if (!widget.crons || filter != WorkspaceChatsFilter.unassigned)
              Padding(
                padding: const EdgeInsets.only(right: HermesSpacing.sm),
                child: ChoiceChip(
                  label: Text(filter.label(context.l10n)),
                  selected: _filter == filter,
                  onSelected: (_) {
                    setState(() {
                      _filter = filter;
                    });
                    _scheduleAutoFill();
                  },
                ),
              ),
        ],
      ),
    );
  }

  Widget _buildSessionRow(Session session, WorkspaceSessionsData data) {
    final tokens = HermesTokens.of(context);
    final projectLabel = data.projectLabels[session.id];
    final liveWork = data.liveWork[session.id];
    final locallyPinned = localPinIdForSession(session, _pinnedIds) != null;
    final serverPinAvailable = widget.onSetPinned != null && session.pinKnown;
    final pinned = session.pinned || locallyPinned;
    // The move-to-project affordance serves the Archived-Quick view
    // (promote a lapsed quick chat) and any Unassigned surface — the
    // standalone view or the embedded chip browser with the Unassigned
    // chip active. Both call the same repository move.
    final showPromote =
        (widget.view == WorkspaceSessionView.archivedQuick ||
            _isUnassignedSurface) &&
        widget.onPromote != null;
    return HermesCard(
      onTap: () => widget.onOpenSession(session),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            pinned ? Icons.push_pin : Icons.chat_bubble_outline,
            size: 20,
            color: pinned ? tokens.accent : tokens.muted,
          ),
          const SizedBox(width: HermesSpacing.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  session.title.isEmpty
                      ? context.l10n.untitled_chat
                      : session.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                if (session.preview.isNotEmpty)
                  Text(
                    session.preview,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: tokens.muted),
                  ),
                const SizedBox(height: HermesSpacing.xs),
                Wrap(
                  spacing: HermesSpacing.sm,
                  runSpacing: HermesSpacing.xs,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    StatusChip(
                      status: session.isActive
                          ? HermesStatus.running
                          : HermesStatus.completed,
                      label: session.isActive
                          ? context.l10n.status_running
                          : context.l10n.status_done,
                    ),
                    if (projectLabel != null)
                      _MetaChip(
                        label: projectLabel,
                        icon: Icons.folder_outlined,
                      )
                    else if (data.projectsKnown)
                      _MetaChip(
                        label: context.l10n.unassigned,
                        icon: Icons.inbox_outlined,
                      ),
                    if (liveWork != null && liveWork.hasWork)
                      Tooltip(
                        message: context.l10n.live_work_badge_tooltip,
                        child: Container(
                          key: const Key('session-live-work-badge'),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: tokens.accent.withValues(alpha: 0.14),
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.bolt_outlined,
                                size: 12,
                                color: tokens.accent,
                              ),
                              const SizedBox(width: 3),
                              Text(
                                '${liveWork.subagents + liveWork.background}',
                                style: tokens.typography.label.copyWith(
                                  color: tokens.accent,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    Text(
                      _relativeTime(_now, session.lastActive),
                      style: tokens.typography.label.copyWith(
                        color: tokens.muted,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          if (showPromote)
            _promoting.contains(session.id)
                ? const SizedBox.square(
                    dimension: 24,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : IconButton(
                    tooltip: _isUnassignedSurface
                        ? context.l10n.move_to_project
                        : context.l10n.promote_to_project,
                    onPressed: () => unawaited(_promote(session)),
                    icon: const Icon(Icons.drive_file_move_outline),
                  ),
          if (widget.pinStore != null ||
              (widget.onRename != null && !widget.crons) ||
              (widget.onSetArchived != null && !widget.crons))
            PopupMenuButton<String>(
              tooltip: context.l10n.chat_actions,
              onSelected: (value) {
                switch (value) {
                  case 'archive':
                    unawaited(_archiveSession(session));
                  case 'rename':
                    unawaited(_renameSession(session));
                  case 'pin':
                    unawaited(_togglePin(session));
                }
              },
              itemBuilder: (_) => [
                if (widget.onRename != null && !widget.crons)
                  PopupMenuItem(
                    value: 'rename',
                    child: Text(context.l10n.rename),
                  ),
                if (widget.pinStore != null)
                  PopupMenuItem(
                    value: 'pin',
                    child: Text(
                      serverPinAvailable
                          ? (pinned
                                ? context.l10n.unpin_chat
                                : context.l10n.pin_chat)
                          : (locallyPinned
                                ? context.l10n.unpin_on_this_device
                                : context.l10n.pin_on_this_device),
                    ),
                  ),
                if (widget.onSetArchived != null && !widget.crons)
                  PopupMenuItem(
                    value: 'archive',
                    child: Text(
                      session.archived
                          ? context.l10n.unarchive_chat
                          : context.l10n.archive_chat,
                    ),
                  ),
              ],
            ),
        ],
      ),
    );
  }

  IconData get _emptyIcon {
    if (widget.embedded) {
      return switch (_filter) {
        WorkspaceChatsFilter.unassigned => Icons.inbox_outlined,
        WorkspaceChatsFilter.archived => Icons.archive_outlined,
        WorkspaceChatsFilter.recent => Icons.history_outlined,
        WorkspaceChatsFilter.all => Icons.search_off,
      };
    }
    return widget.view == WorkspaceSessionView.unassigned
        ? Icons.inbox_outlined
        : Icons.search_off;
  }

  String get _emptyMessage {
    if (widget.embedded) {
      if (widget.crons) {
        return switch (_filter) {
          WorkspaceChatsFilter.archived =>
            context.l10n.archived_conversations_appear_here,
          WorkspaceChatsFilter.recent =>
            context.l10n.nothing_changed_in_the_last_seven_days,
          WorkspaceChatsFilter.all ||
          WorkspaceChatsFilter.unassigned => context.l10n.no_cron_runs_match,
        };
      }
      return switch (_filter) {
        WorkspaceChatsFilter.unassigned =>
          context.l10n.every_conversation_is_already_assigned_to_a_project,
        WorkspaceChatsFilter.archived =>
          context.l10n.archived_conversations_appear_here,
        WorkspaceChatsFilter.recent =>
          context.l10n.nothing_changed_in_the_last_seven_days,
        WorkspaceChatsFilter.all =>
          context.l10n.no_conversation_matches_this_view,
      };
    }
    return switch (widget.view) {
      WorkspaceSessionView.unassigned =>
        context.l10n.every_conversation_is_already_assigned_to_a_project,
      WorkspaceSessionView.archivedQuick =>
        context.l10n.quick_chats_appear_here_after_their_retention_period,
      WorkspaceSessionView.all || WorkspaceSessionView.search =>
        context.l10n.no_conversation_matches_this_view,
    };
  }

  /// Compact relative time: "now", "5m", "2h", "3d", else a date.
  String _relativeTime(DateTime now, double lastActiveSeconds) =>
      formatRelativeTime(now, lastActiveSeconds);
}

/// A small neutral label under a conversation row (project, unassigned).
class _MetaChip extends StatelessWidget {
  final String label;
  final IconData icon;

  const _MetaChip({required this.label, required this.icon});

  @override
  Widget build(BuildContext context) {
    final tokens = HermesTokens.of(context);
    return Semantics(
      label: label,
      container: true,
      child: ExcludeSemantics(
        child: Container(
          padding: const EdgeInsets.symmetric(
            horizontal: HermesSpacing.sm,
            vertical: HermesSpacing.xs,
          ),
          decoration: BoxDecoration(
            color: tokens.raised,
            borderRadius: BorderRadius.circular(HermesRadius.sm),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 12, color: tokens.muted),
              const SizedBox(width: 4),
              Text(label, style: tokens.typography.label),
            ],
          ),
        ),
      ),
    );
  }
}
