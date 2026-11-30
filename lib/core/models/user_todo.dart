/// User-todo plugin models. The server is the source of truth; unknown enum
/// values degrade to a display-safe value instead of throwing.
enum UserTodoStatus { open, done, archived, unknown }

enum UserTodoPriority { low, normal, high, unknown }

enum UserTodoKind { action, decision, unknown }

class UserTodoCounts {
  final int open;
  final int done;
  final int archived;
  final int total;

  const UserTodoCounts({
    this.open = 0,
    this.done = 0,
    this.archived = 0,
    this.total = 0,
  });

  factory UserTodoCounts.fromJson(Map<String, dynamic> json) {
    return UserTodoCounts(
      open: _int(json['open']),
      done: _int(json['done']),
      archived: _int(json['archived']),
      total: _int(json['total']),
    );
  }
}

class UserTodoItem {
  final int id;
  final String title;
  final String detail;
  final UserTodoStatus status;
  final UserTodoPriority priority;
  final UserTodoKind kind;
  final DateTime? dueAt;
  final String source;
  final String sessionId;
  final String project;
  final String sessionTitle;
  final DateTime? createdAt;
  final DateTime? updatedAt;
  final DateTime? doneAt;
  final DateTime? archivedAt;

  const UserTodoItem({
    required this.id,
    required this.title,
    this.detail = '',
    this.status = UserTodoStatus.unknown,
    this.priority = UserTodoPriority.unknown,
    this.kind = UserTodoKind.unknown,
    this.dueAt,
    this.source = '',
    this.sessionId = '',
    this.project = '',
    this.sessionTitle = '',
    this.createdAt,
    this.updatedAt,
    this.doneAt,
    this.archivedAt,
  });

  bool get isOpen => status == UserTodoStatus.open;
  bool get isDone => status == UserTodoStatus.done;
  bool get isArchived => status == UserTodoStatus.archived;

  factory UserTodoItem.fromJson(Map<String, dynamic> json) {
    return UserTodoItem(
      id: _int(json['id']),
      title: _text(json['title']) ?? '',
      detail: _text(json['detail']) ?? '',
      status: _enum(
        UserTodoStatus.values,
        json['status'],
        UserTodoStatus.unknown,
      ),
      priority: _enum(
        UserTodoPriority.values,
        json['priority'],
        UserTodoPriority.unknown,
      ),
      kind: _enum(UserTodoKind.values, json['kind'], UserTodoKind.unknown),
      dueAt: _date(json['due_at']),
      source: _text(json['source']) ?? '',
      sessionId: _text(json['session_id']) ?? '',
      project: _text(json['project']) ?? '',
      sessionTitle: _text(json['session_title']) ?? '',
      createdAt: _date(json['created_at']),
      updatedAt: _date(json['updated_at']),
      doneAt: _date(json['done_at']),
      archivedAt: _date(json['archived_at']),
    );
  }
}

class UserTodoPage {
  final List<UserTodoItem> items;
  final UserTodoCounts counts;
  final int total;
  final List<String> projects;

  const UserTodoPage({
    required this.items,
    required this.counts,
    required this.total,
    this.projects = const [],
  });

  factory UserTodoPage.fromJson(Map<String, dynamic> json) {
    final rawItems = json['items'];
    final rawProjects = json['projects'];
    return UserTodoPage(
      items: rawItems is List
          ? rawItems
                .whereType<Map<String, dynamic>>()
                .map(UserTodoItem.fromJson)
                .toList(growable: false)
          : const [],
      counts: json['counts'] is Map<String, dynamic>
          ? UserTodoCounts.fromJson(json['counts'] as Map<String, dynamic>)
          : const UserTodoCounts(),
      total: _int(json['total']),
      projects: rawProjects is List
          ? rawProjects.map((value) => value.toString()).toList(growable: false)
          : const [],
    );
  }
}

T _enum<T extends Enum>(List<T> values, dynamic raw, T fallback) {
  final name = _text(raw)?.toLowerCase();
  if (name == null) return fallback;
  for (final value in values) {
    if (value.name.toLowerCase() == name) return value;
  }
  return fallback;
}

String? _text(dynamic value) {
  if (value == null) return null;
  final text = value.toString().trim();
  return text.isEmpty ? null : text;
}

int _int(dynamic value) {
  if (value is num) return value.toInt();
  return int.tryParse(value?.toString() ?? '') ?? 0;
}

DateTime? _date(dynamic value) {
  if (value == null) return null;
  if (value is num) {
    final number = value.toInt();
    return DateTime.fromMillisecondsSinceEpoch(number * 1000, isUtc: true);
  }
  final text = value.toString().trim();
  if (text.isEmpty) return null;
  final number = int.tryParse(text);
  if (number != null) {
    return DateTime.fromMillisecondsSinceEpoch(number * 1000, isUtc: true);
  }
  return DateTime.tryParse(text);
}
