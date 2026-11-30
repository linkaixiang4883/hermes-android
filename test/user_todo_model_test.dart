import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/models/user_todo.dart';

void main() {
  test('parses a complete user-todo row and epoch timestamps', () {
    final item = UserTodoItem.fromJson({
      'id': 7,
      'title': '确认发布',
      'detail': '发布前检查',
      'status': 'open',
      'priority': 'high',
      'kind': 'decision',
      'due_at': 1795000000,
      'source': 'agent',
      'session_id': '20261130_120000_abcd',
      'project': 'hermes-android',
      'session_title': '发布计划',
      'created_at': 1794900000,
      'updated_at': 1794950000,
      'done_at': null,
      'archived_at': null,
    });

    expect(item.id, 7);
    expect(item.title, '确认发布');
    expect(item.status, UserTodoStatus.open);
    expect(item.priority, UserTodoPriority.high);
    expect(item.kind, UserTodoKind.decision);
    expect(item.dueAt, isNotNull);
    expect(item.sessionTitle, '发布计划');
    expect(item.doneAt, isNull);
  });

  test('missing optional fields and unknown enums do not throw', () {
    final item = UserTodoItem.fromJson({
      'id': '9',
      'title': 'legacy row',
      'status': 'future-status',
      'priority': 'urgent',
      'kind': 'future-kind',
    });

    expect(item.id, 9);
    expect(item.status, UserTodoStatus.unknown);
    expect(item.priority, UserTodoPriority.unknown);
    expect(item.kind, UserTodoKind.unknown);
    expect(item.dueAt, isNull);
    expect(item.sessionTitle, isEmpty);
  });

  test('parses page counts and projects', () {
    final page = UserTodoPage.fromJson({
      'items': [
        {'id': 1, 'title': 'a'},
      ],
      'counts': {'open': 1, 'done': 2, 'archived': 3, 'total': 6},
      'total': 6,
      'projects': ['hermes-android'],
    });

    expect(page.items, hasLength(1));
    expect(page.counts.open, 1);
    expect(page.counts.total, 6);
    expect(page.total, 6);
    expect(page.projects, ['hermes-android']);
  });
}
