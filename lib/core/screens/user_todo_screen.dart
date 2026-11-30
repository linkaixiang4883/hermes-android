import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';

import '../models/user_todo.dart';
import '../services/connection_manager.dart';
import '../services/user_todo_client.dart';
import 'package:hermes_android/core/l10n/l10n.dart';

/// Native list for the user-todo dashboard plugin.
class UserTodoScreen extends StatefulWidget {
  final SavedConnection connection;
  final DashboardClient dashboard;
  final UserTodoClient? client;

  const UserTodoScreen({
    required this.connection,
    required this.dashboard,
    this.client,
    super.key,
  });

  @override
  State<UserTodoScreen> createState() => _UserTodoScreenState();
}

class _UserTodoScreenState extends State<UserTodoScreen> {
  late final UserTodoClient _client;
  final TextEditingController _searchController = TextEditingController();
  UserTodoStatus _status = UserTodoStatus.open;
  List<UserTodoItem> _items = const [];
  List<String> _projects = const [];
  String? _project;
  String _query = '';
  int _total = 0;
  int _nextOffset = 0;
  bool _loading = true;
  bool _loadingMore = false;
  String? _error;
  int _generation = 0;
  final Set<int> _busy = {};
  Timer? _searchDebounce;

  @override
  void initState() {
    super.initState();
    _client =
        widget.client ??
        UserTodoClient(
          dashboard: widget.dashboard,
          profile: widget.connection.gatewayProfile,
        );
    _loadProjects();
    _load(reset: true);
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _loadProjects() async {
    try {
      final projects = await _client.projects();
      if (!mounted) return;
      setState(() => _projects = projects);
    } catch (_) {
      // Project filtering is additive; the list still works without it.
    }
  }

  Future<void> _load({required bool reset}) async {
    if (!reset && (_loading || _loadingMore)) return;
    final generation = reset ? ++_generation : _generation;
    final offset = reset ? 0 : _nextOffset;
    setState(() {
      if (reset) {
        _loading = true;
        _loadingMore = false;
        _error = null;
      } else {
        _loadingMore = true;
      }
    });
    try {
      final page = await _client.page(
        status: _status,
        project: _project,
        query: _query,
        offset: offset,
      );
      if (!mounted || generation != _generation) return;
      final next = reset
          ? page.items
          : [
              ..._items,
              for (final item in page.items)
                if (!_items.any((existing) => existing.id == item.id)) item,
            ];
      setState(() {
        _items = next;
        _total = page.total;
        _nextOffset = offset + page.items.length;
        _loading = false;
        _loadingMore = false;
      });
    } catch (error) {
      if (!mounted || generation != _generation) return;
      if (reset) {
        setState(() {
          _error = _errorText(error, context.l10n);
          _loading = false;
        });
      } else {
        setState(() => _loadingMore = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(_errorText(error, context.l10n))),
        );
      }
    }
  }

  String _errorText(
    Object error,
    AppLocalizations l10n, {
    String action = 'load',
  }) {
    if (error is DashboardHttpException) {
      if (error.statusCode == 404) {
        return action == 'load' || action == 'create'
            ? l10n.user_todo_not_enabled_on_connection
            : l10n.user_todo_item_missing;
      }
      if (error.statusCode == 401 || error.statusCode == 403) {
        return l10n.user_todo_requires_dashboard_login;
      }
      if (error.statusCode == 400 || error.statusCode == 422) {
        final detail = _serverDetail(error.body);
        if (detail != null && detail.isNotEmpty) return detail;
        return action == 'create' || action == 'update'
            ? l10n.user_todo_save_failed
            : action == 'delete'
            ? l10n.user_todo_delete_failed
            : l10n.user_todo_action_failed;
      }
    }
    return action == 'load'
        ? l10n.user_todo_load_failed
        : l10n.user_todo_action_failed;
  }

  String? _serverDetail(String? body) {
    if (body == null || body.isEmpty) return null;
    try {
      final decoded = jsonDecode(body);
      if (decoded is Map) {
        final detail = decoded['detail'];
        if (detail is String) return detail;
        if (detail is List && detail.isNotEmpty) {
          final first = detail.first;
          if (first is Map && first['msg'] is String) {
            return first['msg'] as String;
          }
        }
      }
    } catch (_) {}
    return null;
  }

  void _onSearchChanged(String value) {
    _searchDebounce?.cancel();
    _searchDebounce = Timer(const Duration(milliseconds: 300), () {
      if (!mounted) return;
      _query = value.trim();
      _load(reset: true);
    });
  }

  void _setStatus(UserTodoStatus status) {
    if (_status == status) return;
    setState(() => _status = status);
    _load(reset: true);
  }

  void _setProject(String? project) {
    if (_project == project) return;
    setState(() => _project = project);
    _load(reset: true);
  }

  Future<void> _delete(UserTodoItem item) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        content: Text(context.l10n.user_todo_delete_confirm),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(context.l10n.user_todo_cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(context.l10n.user_todo_delete),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _busy.add(item.id));
    try {
      await _client.delete(item.id);
      if (!mounted) return;
      await _load(reset: true);
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(_errorText(error, context.l10n, action: 'delete')),
        ),
      );
    } finally {
      if (mounted) setState(() => _busy.remove(item.id));
    }
  }

  Future<void> _openEditor({UserTodoItem? item}) async {
    final l10n = context.l10n;
    final saved = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _TodoEditorDialog(
        item: item,
        projects: _projects,
        initialProject: item == null ? _project : null,
        onSave: (draft) async {
          try {
            if (item == null) {
              await _client.create(
                title: draft.title,
                detail: draft.detail,
                priority: draft.priority,
                kind: draft.kind,
                dueAt: draft.dueAt,
                project: draft.project,
              );
            } else {
              await _client.update(
                item.id,
                title: draft.titleChanged ? draft.title : null,
                detail: draft.detailChanged ? draft.detail : null,
                priority: draft.priorityChanged ? draft.priority : null,
                kind: draft.kindChanged ? draft.kind : null,
                dueAt: draft.dueChanged ? draft.dueAt : null,
                clearDue:
                    draft.dueChanged &&
                    draft.dueAt == null &&
                    item.dueAt != null,
              );
            }
            return null;
          } catch (error) {
            return _errorText(
              error,
              l10n,
              action: item == null ? 'create' : 'update',
            );
          }
        },
      ),
    );
    if (saved != true || !mounted) return;
    await _load(reset: true);
    if (!mounted) return;
    final showView =
        item == null && (_status != UserTodoStatus.open || _project != null);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          item == null ? l10n.user_todo_created : l10n.user_todo_saved,
        ),
        action: showView
            ? SnackBarAction(
                label: l10n.user_todo_view,
                onPressed: () {
                  setState(() {
                    _status = UserTodoStatus.open;
                    _project = null;
                  });
                  _load(reset: true);
                },
              )
            : null,
      ),
    );
  }

  Future<void> _toggle(UserTodoItem item) async {
    if (_busy.contains(item.id)) return;
    setState(() => _busy.add(item.id));
    try {
      if (item.isOpen) {
        await _client.complete(item.id);
      } else {
        await _client.reopen(item.id);
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            item.isOpen
                ? context.l10n.user_todo_completed
                : context.l10n.user_todo_reopened,
          ),
        ),
      );
      await _load(reset: true);
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(_errorText(error, context.l10n, action: 'action')),
        ),
      );
    } finally {
      if (mounted) setState(() => _busy.remove(item.id));
    }
  }

  Future<void> _archive(UserTodoItem item) async {
    if (_busy.contains(item.id) || item.isArchived) return;
    setState(() => _busy.add(item.id));
    try {
      await _client.archive(item.id);
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(context.l10n.user_todo_archived)));
      await _load(reset: true);
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(_errorText(error, context.l10n, action: 'archive')),
        ),
      );
    } finally {
      if (mounted) setState(() => _busy.remove(item.id));
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.user_todo),
        actions: [
          IconButton(
            tooltip: l10n.refresh,
            onPressed: _loading ? null : () => _load(reset: true),
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton(
        key: const Key('user-todo-create'),
        tooltip: l10n.user_todo_create,
        onPressed: () => _openEditor(),
        child: const Icon(Icons.add),
      ),
      body: _buildBody(context, l10n),
    );
  }

  Widget _buildBody(BuildContext context, AppLocalizations l10n) {
    if (_loading && _items.isEmpty && _error == null) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(_error!, textAlign: TextAlign.center),
              const SizedBox(height: 12),
              OutlinedButton(
                onPressed: () => _load(reset: true),
                child: Text(l10n.retry),
              ),
            ],
          ),
        ),
      );
    }
    final projectValue = _project != null && _projects.contains(_project)
        ? _project!
        : '';
    final hasMore = _items.length < _total;
    return CustomScrollView(
      slivers: [
        SliverToBoxAdapter(
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
                child: TextField(
                  key: const Key('user-todo-search'),
                  controller: _searchController,
                  onChanged: _onSearchChanged,
                  decoration: InputDecoration(
                    hintText: l10n.user_todo_search,
                    prefixIcon: const Icon(Icons.search),
                    isDense: true,
                    border: const OutlineInputBorder(),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
                child: DropdownButton<String>(
                  isExpanded: true,
                  value: projectValue,
                  onChanged: (value) => _setProject(
                    value == null || value.isEmpty ? null : value,
                  ),
                  items: [
                    DropdownMenuItem(
                      value: '',
                      child: Text(l10n.user_todo_all_projects),
                    ),
                    for (final project in _projects)
                      DropdownMenuItem(value: project, child: Text(project)),
                  ],
                ),
              ),
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 8,
                ),
                child: Row(
                  children: [
                    for (final status in const [
                      UserTodoStatus.open,
                      UserTodoStatus.done,
                      UserTodoStatus.archived,
                    ])
                      Padding(
                        padding: const EdgeInsets.only(right: 8),
                        child: ChoiceChip(
                          label: Text(_statusLabel(status, l10n)),
                          selected: _status == status,
                          onSelected: (_) => _setStatus(status),
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
        if (_items.isEmpty)
          SliverFillRemaining(
            hasScrollBody: false,
            child: Center(child: Text(l10n.user_todo_empty)),
          )
        else
          SliverPadding(
            padding: EdgeInsets.fromLTRB(
              12,
              4,
              12,
              MediaQuery.paddingOf(context).bottom + 88,
            ),
            sliver: SliverList(
              delegate: SliverChildBuilderDelegate((context, index) {
                final item = _items[index];
                return Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: _TodoRow(
                    item: item,
                    busy: _busy.contains(item.id),
                    onToggle: () => _toggle(item),
                    onEdit: () => _openEditor(item: item),
                    onArchive: () => _archive(item),
                    onDelete: () => _delete(item),
                    l10n: l10n,
                  ),
                );
              }, childCount: _items.length),
            ),
          ),
        if (hasMore)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
              child: _loadingMore
                  ? const SizedBox(
                      height: 24,
                      width: 24,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : OutlinedButton(
                      onPressed: () => _load(reset: false),
                      child: Text(l10n.user_todo_load_more),
                    ),
            ),
          ),
      ],
    );
  }

  String _statusLabel(UserTodoStatus status, AppLocalizations l10n) {
    switch (status) {
      case UserTodoStatus.open:
        return l10n.user_todo_status_open;
      case UserTodoStatus.done:
        return l10n.user_todo_status_done;
      case UserTodoStatus.archived:
        return l10n.user_todo_status_archived;
      case UserTodoStatus.unknown:
        return l10n.user_todo_status_open;
    }
  }
}

class _TodoRow extends StatelessWidget {
  final UserTodoItem item;
  final bool busy;
  final VoidCallback onToggle;
  final VoidCallback onEdit;
  final VoidCallback onArchive;
  final VoidCallback onDelete;
  final AppLocalizations l10n;

  const _TodoRow({
    required this.item,
    required this.busy,
    required this.onToggle,
    required this.onEdit,
    required this.onArchive,
    required this.onDelete,
    required this.l10n,
  });

  @override
  Widget build(BuildContext context) {
    final dueAt = item.dueAt?.toLocal();
    final due = dueAt == null
        ? null
        : MaterialLocalizations.of(context).formatMediumDate(dueAt);
    final subtitleParts = <String>[
      _priorityLabel(item.priority),
      _kindLabel(item.kind),
    ];
    if (item.project.isNotEmpty) subtitleParts.add(item.project);
    if (item.sessionTitle.isNotEmpty) subtitleParts.add(item.sessionTitle);
    if (due != null) subtitleParts.add(due);
    return Card(
      margin: EdgeInsets.zero,
      child: Semantics(
        checked: item.isDone,
        child: ListTile(
          key: ValueKey('user-todo-${item.id}'),
          onTap: busy ? null : onEdit,
          leading: item.isArchived
              ? const Icon(Icons.archive_outlined)
              : IconButton(
                  key: ValueKey('user-todo-toggle-${item.id}'),
                  onPressed: busy ? null : onToggle,
                  tooltip: item.isOpen
                      ? l10n.user_todo_mark_complete
                      : l10n.user_todo_reopen_action,
                  icon: Icon(
                    item.isOpen
                        ? Icons.radio_button_unchecked
                        : Icons.check_circle_outline,
                  ),
                ),
          title: Text(item.title),
          subtitle: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                subtitleParts.join(' · '),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              if (item.detail.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Text(
                    item.detail,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
            ],
          ),
          trailing: PopupMenuButton<String>(
            enabled: !busy,
            onSelected: (value) {
              switch (value) {
                case 'edit':
                  onEdit();
                case 'reopen':
                  onToggle();
                case 'archive':
                  onArchive();
                case 'delete':
                  onDelete();
              }
            },
            itemBuilder: (context) => [
              PopupMenuItem(value: 'edit', child: Text(l10n.user_todo_edit)),
              if (item.isArchived)
                PopupMenuItem(
                  value: 'reopen',
                  child: Text(l10n.user_todo_reopen_action),
                )
              else
                PopupMenuItem(
                  value: 'archive',
                  child: Text(l10n.user_todo_archive_action),
                ),
              PopupMenuItem(
                value: 'delete',
                child: Text(l10n.user_todo_delete),
              ),
            ],
          ),
        ),
      ),
    );
  }

  String _priorityLabel(UserTodoPriority priority) {
    switch (priority) {
      case UserTodoPriority.low:
        return l10n.user_todo_priority_low;
      case UserTodoPriority.normal:
        return l10n.user_todo_priority_normal;
      case UserTodoPriority.high:
        return l10n.user_todo_priority_high;
      case UserTodoPriority.unknown:
        return l10n.user_todo_priority_normal;
    }
  }

  String _kindLabel(UserTodoKind kind) {
    switch (kind) {
      case UserTodoKind.action:
        return l10n.user_todo_kind_action;
      case UserTodoKind.decision:
        return l10n.user_todo_kind_decision;
      case UserTodoKind.unknown:
        return l10n.user_todo_kind_action;
    }
  }
}

class _TodoDraft {
  final String title;
  final String detail;
  final UserTodoPriority priority;
  final UserTodoKind kind;
  final DateTime? dueAt;
  final String project;
  final bool priorityChanged;
  final bool kindChanged;
  final bool dueChanged;
  final bool titleChanged;
  final bool detailChanged;

  const _TodoDraft({
    required this.title,
    required this.detail,
    required this.priority,
    required this.kind,
    required this.dueAt,
    required this.project,
    this.priorityChanged = false,
    this.kindChanged = false,
    this.dueChanged = false,
    this.titleChanged = false,
    this.detailChanged = false,
  });
}

typedef _TodoSaveCallback = Future<String?> Function(_TodoDraft draft);

class _TodoEditorDialog extends StatefulWidget {
  final UserTodoItem? item;
  final List<String> projects;
  final String? initialProject;
  final _TodoSaveCallback onSave;

  const _TodoEditorDialog({
    required this.item,
    required this.projects,
    required this.onSave,
    this.initialProject,
  });

  @override
  State<_TodoEditorDialog> createState() => _TodoEditorDialogState();
}

class _TodoEditorDialogState extends State<_TodoEditorDialog> {
  late final TextEditingController _title;
  late final TextEditingController _detail;
  late UserTodoPriority _priority;
  late UserTodoKind _kind;
  DateTime? _dueAt;
  String _project = '';
  bool _priorityChanged = false;
  bool _kindChanged = false;
  bool _dueChanged = false;
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    final item = widget.item;
    _title = TextEditingController(text: item?.title ?? '');
    _detail = TextEditingController(text: item?.detail ?? '');
    _priority =
        item?.priority == UserTodoPriority.low ||
            item?.priority == UserTodoPriority.high
        ? item!.priority
        : UserTodoPriority.normal;
    _kind = item?.kind == UserTodoKind.decision
        ? UserTodoKind.decision
        : UserTodoKind.action;
    _dueAt = item?.dueAt?.toLocal();
    _project = widget.initialProject ?? item?.project ?? '';
  }

  @override
  void dispose() {
    _title.dispose();
    _detail.dispose();
    super.dispose();
  }

  Future<void> _pickDue() async {
    final now = DateTime.now();
    final firstDate = DateTime(2000);
    final lastDate = DateTime(now.year + 10);
    var initialDate = _dueAt ?? now;
    if (initialDate.isBefore(firstDate)) initialDate = firstDate;
    if (initialDate.isAfter(lastDate)) initialDate = lastDate;
    final picked = await showDatePicker(
      context: context,
      initialDate: initialDate,
      firstDate: firstDate,
      lastDate: lastDate,
    );
    if (picked != null) {
      setState(() {
        _dueAt = picked;
        _dueChanged = true;
      });
    }
  }

  Future<void> _save() async {
    if (_saving) return;
    final title = _title.text.trim();
    if (title.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(context.l10n.user_todo_required_title)),
      );
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    final error = await widget.onSave(
      _TodoDraft(
        title: title,
        detail: _detail.text.trim(),
        priority: _priority,
        kind: _kind,
        dueAt: _dueAt,
        project: _project,
        priorityChanged: _priorityChanged,
        kindChanged: _kindChanged,
        dueChanged: _dueChanged,
        titleChanged: widget.item == null || title != widget.item!.title.trim(),
        detailChanged:
            widget.item == null ||
            _detail.text.trim() != widget.item!.detail.trim(),
      ),
    );
    if (!mounted) return;
    if (error != null) {
      setState(() {
        _saving = false;
        _error = error;
      });
      return;
    }
    Navigator.pop(context, true);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final editing = widget.item != null;
    final due = _dueAt == null
        ? null
        : MaterialLocalizations.of(context).formatMediumDate(_dueAt!);
    final projectItems = <String>[
      '',
      if (_project.isNotEmpty && !widget.projects.contains(_project)) _project,
      ...widget.projects,
    ];
    return AlertDialog(
      title: Text(editing ? l10n.user_todo_edit : l10n.user_todo_create),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              key: const Key('user-todo-title-field'),
              controller: _title,
              autofocus: true,
              maxLength: 200,
              decoration: InputDecoration(labelText: l10n.user_todo_title),
            ),
            const SizedBox(height: 8),
            TextField(
              key: const Key('user-todo-detail-field'),
              controller: _detail,
              maxLines: 3,
              maxLength: 2000,
              decoration: InputDecoration(labelText: l10n.user_todo_detail),
            ),
            const SizedBox(height: 8),
            DropdownButtonFormField<UserTodoPriority>(
              initialValue: _priority,
              isExpanded: true,
              decoration: InputDecoration(labelText: l10n.user_todo_priority),
              items: [
                for (final priority in const [
                  UserTodoPriority.low,
                  UserTodoPriority.normal,
                  UserTodoPriority.high,
                ])
                  DropdownMenuItem(
                    value: priority,
                    child: Text(_priorityLabel(priority, l10n)),
                  ),
              ],
              onChanged: (value) {
                if (value != null && value != _priority) {
                  setState(() {
                    _priority = value;
                    _priorityChanged = true;
                  });
                }
              },
            ),
            const SizedBox(height: 8),
            DropdownButtonFormField<UserTodoKind>(
              initialValue: _kind,
              isExpanded: true,
              decoration: InputDecoration(labelText: l10n.user_todo_kind),
              items: [
                for (final kind in const [
                  UserTodoKind.action,
                  UserTodoKind.decision,
                ])
                  DropdownMenuItem(
                    value: kind,
                    child: Text(_kindLabel(kind, l10n)),
                  ),
              ],
              onChanged: (value) {
                if (value != null && value != _kind) {
                  setState(() {
                    _kind = value;
                    _kindChanged = true;
                  });
                }
              },
            ),
            if (!editing) ...[
              const SizedBox(height: 8),
              DropdownButtonFormField<String>(
                initialValue: _project,
                isExpanded: true,
                decoration: InputDecoration(labelText: l10n.user_todo_project),
                items: [
                  for (final project in projectItems)
                    DropdownMenuItem(
                      value: project,
                      child: Text(
                        project.isEmpty ? l10n.user_todo_no_project : project,
                      ),
                    ),
                ],
                onChanged: (value) => setState(() => _project = value ?? ''),
              ),
            ],
            const SizedBox(height: 8),
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  due == null
                      ? l10n.user_todo_due
                      : '${l10n.user_todo_due}: $due',
                ),
                Wrap(
                  spacing: 8,
                  children: [
                    TextButton(
                      onPressed: _saving ? null : _pickDue,
                      child: Text(l10n.user_todo_due),
                    ),
                    if (_dueAt != null)
                      TextButton(
                        onPressed: _saving
                            ? null
                            : () => setState(() {
                                _dueAt = null;
                                _dueChanged = true;
                              }),
                        child: Text(l10n.user_todo_clear_due),
                      ),
                  ],
                ),
              ],
            ),
            if (_error != null) ...[
              const SizedBox(height: 8),
              Text(
                _error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.pop(context),
          child: Text(l10n.user_todo_cancel),
        ),
        FilledButton(
          key: const Key('user-todo-save'),
          onPressed: _saving ? null : _save,
          child: _saving
              ? const SizedBox(
                  height: 18,
                  width: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : Text(l10n.user_todo_save),
        ),
      ],
    );
  }

  String _priorityLabel(UserTodoPriority priority, AppLocalizations l10n) {
    switch (priority) {
      case UserTodoPriority.low:
        return l10n.user_todo_priority_low;
      case UserTodoPriority.normal:
        return l10n.user_todo_priority_normal;
      case UserTodoPriority.high:
        return l10n.user_todo_priority_high;
      case UserTodoPriority.unknown:
        return l10n.user_todo_priority_normal;
    }
  }

  String _kindLabel(UserTodoKind kind, AppLocalizations l10n) {
    switch (kind) {
      case UserTodoKind.action:
        return l10n.user_todo_kind_action;
      case UserTodoKind.decision:
        return l10n.user_todo_kind_decision;
      case UserTodoKind.unknown:
        return l10n.user_todo_kind_action;
    }
  }
}
