/// The Activity destination pane.
///
/// Draws the operational timeline produced by [buildActivityFeed]: what needs
/// the user, what is running, what failed, what finished — in that order. The
/// grouping rules live in the pure helper; this file owns only the
/// presentation and the four states Phase 1 acceptance requires (loading,
/// empty, offline, error).
///
/// Two behaviours are deliberate rather than incidental, and match
/// [WorkspaceSessionsScreen] on purpose so the two screens never disagree
/// about the same failure:
///
/// 1. **A later failure never blanks Activity.** Once a read has succeeded, a
///    failing refresh keeps the last known timeline behind an offline notice.
///    Only a *first* read with nothing to show becomes an error screen.
/// 2. **Nothing is silently hidden.** A group capped by
///    [kActivityGroupLimit] says how many rows it hid, and an untitled turn
///    still draws a row — the journal is the truth about work, so a turn whose
///    chat is missing from the session list is still real.
///
/// See `docs/ANDROID_DAILY_DRIVER_ROADMAP.md`.
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../theme/hermes_theme.dart';
import '../utils/activity_feed.dart';
import 'hermes_components.dart';

import 'package:hermes_android/core/l10n/l10n.dart';
/// Reads the timeline. Injectable so the pane can be tested — and later
/// re-pointed at a cache or a gateway feed — without reaching for a journal.
typedef ActivityFeedLoader = Future<ActivityFeed> Function();

/// Supplies "now", so the elapsed-time labels stay assertable.
typedef ActivityClock = DateTime Function();

class ActivityPane extends StatefulWidget {
  final ActivityFeedLoader loadFeed;

  /// Live signals (observed turns, pending prompts). Any change re-reads the
  /// feed after a short debounce, so Activity is never a snapshot the user has
  /// to pull to refresh.
  final Listenable? liveUpdates;

  /// When true, this pane becomes the action Inbox: only blocked and failed
  /// work is shown. Running and completed work do not belong on a screen whose
  /// only job is "what needs me now".
  final bool actionableOnly;

  /// Stricter than [actionableOnly]: only `needsYou` rows (approvals and
  /// questions). The Activity destination uses this so it never shows a stale
  /// running/completed turn.
  final bool blockedOnly;

  /// Called when the user taps a row. When null, rows are drawn inert rather
  /// than looking tappable and doing nothing.
  final ValueChanged<ActivityItem>? onOpenItem;

  final ActivityClock? clock;

  /// Answers a blocking prompt straight from its row (approval right now).
  /// [requestId] is the prompt registry key carried by the item.
  final Future<void> Function(String requestId, String choice)? onRespondPrompt;

  const ActivityPane({
    required this.loadFeed,
    this.liveUpdates,
    this.actionableOnly = false,
    this.blockedOnly = false,
    this.onOpenItem,
    this.onRespondPrompt,
    this.clock,
    super.key,
  });

  @override
  State<ActivityPane> createState() => ActivityPaneState();
}

class ActivityPaneState extends State<ActivityPane>
    with WidgetsBindingObserver {
  /// The last successful read. `null` until one lands, which is exactly the
  /// condition for showing the skeleton.
  ActivityFeed? _feed;

  /// Coalesces a burst of turn frames into one read.
  Timer? _liveDebounce;

  /// A live change that arrived mid-read; re-read once the current one lands.
  bool _reloadQueued = false;

  /// Set when the most recent read failed. Combined with [_feed] it tells
  /// stale-but-usable apart from nothing-to-show.
  Object? _error;

  bool _loading = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.liveUpdates?.addListener(_onLiveUpdate);
    unawaited(_load());
  }

  @override
  void didUpdateWidget(ActivityPane oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.liveUpdates == widget.liveUpdates) return;
    oldWidget.liveUpdates?.removeListener(_onLiveUpdate);
    widget.liveUpdates?.addListener(_onLiveUpdate);
  }

  @override
  void dispose() {
    _liveDebounce?.cancel();
    widget.liveUpdates?.removeListener(_onLiveUpdate);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Frames that arrived while the app was frozen may never reach the pane's
    // listeners; a resume is a cheap point to re-read the feed.
    if (state == AppLifecycleState.resumed) {
      unawaited(_load());
    }
  }

  void _onLiveUpdate() {
    _liveDebounce?.cancel();
    _liveDebounce = Timer(const Duration(milliseconds: 300), () {
      if (mounted) unawaited(_load());
    });
  }

  /// Re-reads the timeline.
  ///
  /// Public so a host can refresh Activity after the user acts elsewhere —
  /// coming back from a chat to a row that still claims the turn is blocked
  /// would be worse than a spinner.
  Future<void> refresh() => _load();

  Future<void> _load() async {
    if (_loading) {
      _reloadQueued = true;
      return;
    }
    setState(() => _loading = true);
    try {
      final feed = await widget.loadFeed();
      if (!mounted) return;
      setState(() {
        _feed = feed;
        _error = null;
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error;
        _loading = false;
      });
    } finally {
      if (_reloadQueued && mounted) {
        _reloadQueued = false;
        unawaited(_load());
      }
    }
  }

  DateTime get _now => (widget.clock ?? DateTime.now)();

  @override
  Widget build(BuildContext context) {
    final feed = _feed;

    if (feed == null) {
      if (_error != null) {
        return ErrorState(
          title: context.l10n.could_not_read_activity,
          message:
              context.l10n.activity_reads_the_durable_turn_journal_to_know_what_hermes,
          onRetry: _load,
        );
      }
      return const Padding(
        padding: EdgeInsets.only(top: HermesSpacing.lg),
        child: LoadingSkeleton(rows: 4),
      );
    }

    final groups = widget.blockedOnly
        ? feed.groups
              .where((group) => group.kind == ActivityGroupKind.needsYou)
              .toList(growable: false)
        : widget.actionableOnly
        ? feed.groups
              .where(
                (group) =>
                    group.kind == ActivityGroupKind.needsYou ||
                    group.kind == ActivityGroupKind.failed,
              )
              .toList(growable: false)
        : feed.groups;

    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        padding: const EdgeInsets.only(bottom: HermesSpacing.xxl),
        physics: const AlwaysScrollableScrollPhysics(),
        children: [
          if (_error != null) const _OfflineBanner(),
          if (groups.isEmpty)
            Padding(
              padding: EdgeInsets.only(
                top: MediaQuery.sizeOf(context).height * 0.12,
              ),
              child: EmptyState(
                icon: widget.actionableOnly || widget.blockedOnly
                    ? Icons.inbox_outlined
                    : Icons.bolt_outlined,
                title: widget.actionableOnly || widget.blockedOnly
                    ? context.l10n.inbox_is_clear
                    : context.l10n.nothing_is_running,
                message: widget.actionableOnly || widget.blockedOnly
                    ? context.l10n.no_turn_needs_your_input_or_has_failed
                    : context.l10n.no_turn_is_blocked_in_flight_or_recently_finished_work,
              ),
            )
          else
            for (final group in groups) ..._group(group),
        ],
      ),
    );
  }

  List<Widget> _group(ActivityGroup group) {
    return [
      SectionHeader(
        title: group.title(context.l10n),
        count: group.totalCount,
      ),
      for (final item in group.items)
        Padding(
          padding: const EdgeInsets.fromLTRB(
            HermesSpacing.lg,
            0,
            HermesSpacing.lg,
            HermesSpacing.md,
          ),
          child: _ActivityItemCard(
            item: item,
            now: _now,
            onTap: widget.onOpenItem == null
                ? null
                : () => widget.onOpenItem!(item),
            onRespond: item.promptRequestId == null ||
                    item.promptMethod != 'approval' ||
                    widget.onRespondPrompt == null
                ? null
                : (choice) => unawaited(
                    widget.onRespondPrompt!(item.promptRequestId!, choice),
                  ),
          ),
        ),
      if (group.overflow > 0) _OverflowNote(count: group.overflow),
    ];
  }
}

/// Says how many rows a cap hid, so Activity never quietly loses work.
class _OverflowNote extends StatelessWidget {
  final int count;

  const _OverflowNote({required this.count});

  @override
  Widget build(BuildContext context) {
    final tokens = HermesTokens.of(context);

    return Padding(
      padding: const EdgeInsets.fromLTRB(
        HermesSpacing.lg,
        0,
        HermesSpacing.lg,
        HermesSpacing.lg,
      ),
      child: Text(
        context.l10n.and_more(count),
        style: tokens.typography.label.copyWith(color: tokens.muted),
      ),
    );
  }
}

class _OfflineBanner extends StatelessWidget {
  const _OfflineBanner();

  @override
  Widget build(BuildContext context) {
    final tokens = HermesTokens.of(context);

    return Padding(
      padding: const EdgeInsets.fromLTRB(
        HermesSpacing.lg,
        HermesSpacing.lg,
        HermesSpacing.lg,
        0,
      ),
      child: HermesCard(
        status: HermesStatus.idle,
        padding: const EdgeInsets.all(HermesSpacing.md),
        child: Row(
          children: [
            Icon(Icons.cloud_off_outlined, size: 18, color: tokens.muted),
            const SizedBox(width: HermesSpacing.sm),
            Expanded(
              child: Text(
                context.l10n.offline_showing_the_last_known_activity,
                style: tokens.typography.label.copyWith(color: tokens.muted),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ActivityItemCard extends StatelessWidget {
  final ActivityItem item;
  final DateTime now;
  final VoidCallback? onTap;
  final ValueChanged<String>? onRespond;

  const _ActivityItemCard({
    required this.item,
    required this.now,
    this.onTap,
    this.onRespond,
  });

  @override
  Widget build(BuildContext context) {
    final tokens = HermesTokens.of(context);
    final title = item.title?.trim();

    return HermesCard(
      onTap: onTap,
      // Only work that needs the user or broke is tinted: tinting every row
      // would make none of them read as urgent.
      status:
          item.status == HermesStatus.blocked ||
              item.status == HermesStatus.failed
          ? item.status
          : null,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Text(
                  title == null || title.isEmpty ? context.l10n.untitled_chat : title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: tokens.typography.section.copyWith(
                    color: tokens.onSurface,
                  ),
                ),
              ),
              const SizedBox(width: HermesSpacing.sm),
              StatusChip(status: item.status),
            ],
          ),
          const SizedBox(height: HermesSpacing.xs),
          Row(
            children: [
              Expanded(
                child: Text(
                  item.label,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: tokens.typography.body.copyWith(
                    color: tokens.colorForStatus(item.status),
                  ),
                ),
              ),
              const SizedBox(width: HermesSpacing.sm),
              Text(
                formatActivityAge(context.l10n, item.updatedAt, now),
                style: tokens.typography.label.copyWith(color: tokens.muted),
              ),
            ],
          ),
          if (onRespond != null) ...[
            const SizedBox(height: HermesSpacing.sm),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton(
                  key: ValueKey('activity-deny-${item.promptRequestId}'),
                  onPressed: () => onRespond!('deny'),
                  child: Text(context.l10n.deny),
                ),
                const SizedBox(width: HermesSpacing.sm),
                FilledButton(
                  key: ValueKey('activity-approve-${item.promptRequestId}'),
                  onPressed: () => onRespond!('once'),
                  child: Text(context.l10n.approve),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

/// How long ago [updatedAt] happened, in the compact form a timeline row uses.
///
/// A blocked row without an elapsed time is not actionable, so this is a
/// first-class part of the presentation rather than a decoration. A timestamp
/// ahead of [now] — a skewed device clock — reads as `now` rather than as a
/// negative duration.
String formatActivityAge(
  AppLocalizations l10n,
  DateTime updatedAt,
  DateTime now,
) {
  final elapsed = now.difference(updatedAt);
  if (elapsed.isNegative || elapsed.inMinutes < 1) return l10n.now_label;
  if (elapsed.inMinutes < 60) return l10n.minutes_ago(elapsed.inMinutes);
  if (elapsed.inHours < 24) return l10n.hours_ago(elapsed.inHours);
  return l10n.days_ago(elapsed.inDays);
}
