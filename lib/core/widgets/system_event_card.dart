import 'package:flutter/material.dart';

import '../l10n/l10n.dart';
import '../utils/system_event.dart';

/// Compact card for messages the server injects as `user` rows.
///
/// The body is collapsed by default because a background process can echo
/// thousands of lines. Tapping the header toggles the details; there is no
/// per-card dismissal or persistence to keep the model simple.
class SystemEventCard extends StatefulWidget {
  final SystemEvent event;

  const SystemEventCard({required this.event, super.key});

  @override
  State<SystemEventCard> createState() => _SystemEventCardState();
}

class _SystemEventCardState extends State<SystemEventCard> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context.l10n;
    final failed = widget.event.failed;
    final color = failed ? theme.colorScheme.error : theme.colorScheme.primary;
    final title = switch (widget.event.kind) {
      SystemEventKind.background =>
        failed
            ? l10n.system_event_background_failed
            : l10n.system_event_background,
      SystemEventKind.async => l10n.system_event_async,
      SystemEventKind.goal => l10n.system_event_goal_set,
    };
    final icon = switch (widget.event.kind) {
      SystemEventKind.background => Icons.terminal_outlined,
      SystemEventKind.async => Icons.call_split_outlined,
      SystemEventKind.goal => Icons.flag_outlined,
    };
    final summary = widget.event.summary.trim().isEmpty
        ? widget.event.details
        : widget.event.summary.trim();

    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      color: theme.colorScheme.surfaceContainerHighest,
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            button: true,
            expanded: _expanded,
            child: InkWell(
              onTap: () => setState(() => _expanded = !_expanded),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(14, 12, 4, 12),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(icon, size: 20, color: color),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            title,
                            style: theme.textTheme.labelLarge?.copyWith(
                              color: color,
                            ),
                          ),
                          const SizedBox(height: 3),
                          Text(
                            summary,
                            maxLines: _expanded ? null : 2,
                            overflow: _expanded
                                ? TextOverflow.visible
                                : TextOverflow.ellipsis,
                            style: theme.textTheme.bodySmall,
                          ),
                        ],
                      ),
                    ),
                    Icon(
                      _expanded ? Icons.expand_less : Icons.expand_more,
                      size: 20,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                    const SizedBox(width: 10),
                  ],
                ),
              ),
            ),
          ),
          if (_expanded) ...[
            const Divider(height: 1),
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 320),
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(14),
                child: SelectionArea(
                  child: Text(
                    widget.event.details,
                    style: theme.textTheme.bodySmall?.copyWith(
                      fontFamily: 'monospace',
                    ),
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
