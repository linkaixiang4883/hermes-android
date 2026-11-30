import '../models/user_todo.dart';
import 'connection_manager.dart';

/// Thin REST adapter for the user-todo dashboard plugin.
///
/// The plugin stores one row per user-facing decision/action; this client
/// deliberately exposes only the operations the Android MVP uses. The server
/// envelopes differ per endpoint, so each parser is explicit.
class UserTodoClient {
  UserTodoClient({required this.dashboard, this.profile});

  final DashboardClient dashboard;
  final String? profile;

  Map<String, String> get _scope {
    final value = profile?.trim();
    return value == null || value.isEmpty ? const {} : {'profile': value};
  }

  Future<UserTodoPage> page({
    UserTodoStatus status = UserTodoStatus.open,
    String? project,
    String? query,
    int limit = 500,
    int offset = 0,
  }) async {
    final json = await dashboard.apiGet(
      'plugins/user-todo/items',
      queryParameters: {
        ..._scope,
        'status': status.name,
        'limit': '$limit',
        'offset': '$offset',
        if (project != null && project.trim().isNotEmpty)
          'project': project.trim(),
        if (query != null && query.trim().isNotEmpty) 'q': query.trim(),
      },
    );
    return UserTodoPage.fromJson(json);
  }

  Future<UserTodoCounts> counts() async {
    final json = await dashboard.apiGet(
      'plugins/user-todo/counts',
      queryParameters: _scope,
    );
    return UserTodoCounts.fromJson(json);
  }

  Future<List<String>> projects() async {
    final json = await dashboard.apiGet(
      'plugins/user-todo/projects',
      queryParameters: _scope,
    );
    final values = json['projects'];
    if (values is! List) return const [];
    return values.map((value) => value.toString()).toList(growable: false);
  }

  Future<UserTodoItem> complete(int id) => _itemAction(id, 'complete');
  Future<UserTodoItem> reopen(int id) => _itemAction(id, 'reopen');
  Future<UserTodoItem> archive(int id) => _itemAction(id, 'archive');

  Future<UserTodoItem> create({
    required String title,
    String? detail,
    UserTodoPriority? priority,
    UserTodoKind? kind,
    DateTime? dueAt,
    String? project,
  }) async {
    final body = <String, dynamic>{'title': title.trim()};
    if (detail != null && detail.trim().isNotEmpty) {
      body['detail'] = detail.trim();
    }
    if (priority != null && priority != UserTodoPriority.unknown) {
      body['priority'] = priority.name;
    }
    if (kind != null && kind != UserTodoKind.unknown) {
      body['kind'] = kind.name;
    }
    if (dueAt != null) body['due_at'] = _isoDate(dueAt);
    if (project != null && project.trim().isNotEmpty) {
      body['project'] = project.trim();
    }
    final json = await dashboard.apiPost(
      'plugins/user-todo/items',
      body: body,
      queryParameters: _scope,
    );
    return _itemFrom(json);
  }

  Future<UserTodoItem> update(
    int id, {
    String? title,
    String? detail,
    UserTodoPriority? priority,
    UserTodoKind? kind,
    DateTime? dueAt,
    bool clearDue = false,
  }) async {
    final body = <String, dynamic>{};
    if (title != null) body['title'] = title.trim();
    if (detail != null) body['detail'] = detail.trim();
    if (priority != null && priority != UserTodoPriority.unknown) {
      body['priority'] = priority.name;
    }
    if (kind != null && kind != UserTodoKind.unknown) {
      body['kind'] = kind.name;
    }
    if (clearDue) {
      body['due_at'] = null;
    } else if (dueAt != null) {
      body['due_at'] = _isoDate(dueAt);
    }
    final json = await dashboard.apiPatch(
      'plugins/user-todo/items/$id',
      body: body,
      queryParameters: _scope,
    );
    return _itemFrom(json);
  }

  Future<void> delete(int id) async {
    await dashboard.apiDelete(
      'plugins/user-todo/items/$id',
      queryParameters: _scope,
    );
  }

  Future<UserTodoItem> _itemAction(int id, String action) async {
    final json = await dashboard.apiPost(
      'plugins/user-todo/items/$id/$action',
      queryParameters: _scope,
    );
    return _itemFrom(json);
  }

  UserTodoItem _itemFrom(Map<String, dynamic> json) {
    final item = json['item'];
    if (item is! Map<String, dynamic>) {
      throw const FormatException('Expected an item response');
    }
    return UserTodoItem.fromJson(item);
  }

  String _isoDate(DateTime value) {
    // The plugin accepts epoch seconds and otherwise interprets a date-only
    // string in the server's timezone. Send the user's local midnight so the
    // calendar day survives a server in another timezone.
    final local = value.toLocal();
    final midnight = DateTime(local.year, local.month, local.day);
    return '${midnight.millisecondsSinceEpoch ~/ 1000}';
  }
}
