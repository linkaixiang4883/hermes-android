import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/models/user_todo.dart';
import 'package:hermes_android/core/screens/user_todo_screen.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/services/user_todo_client.dart';

import 'support/l10n_test_utils.dart';

class _FakeClient extends UserTodoClient {
  _FakeClient({this.result, this.error})
    : super(dashboard: DashboardClient(host: 'test', port: 9119));

  final UserTodoPage? result;
  final Object? error;
  int completeCalls = 0;
  int createCalls = 0;
  int updateCalls = 0;
  int deleteCalls = 0;
  String? createdTitle;
  Object? createError;
  String? lastUpdateTitle;
  String? lastUpdateDetail;
  String? lastQuery;
  String? lastProject;
  int? lastOffset;
  List<String> projectsResult = const [];
  Map<int, UserTodoPage> pagesByOffset = const {};

  @override
  Future<List<String>> projects() async => projectsResult;

  @override
  Future<UserTodoPage> page({
    UserTodoStatus status = UserTodoStatus.open,
    String? project,
    String? query,
    int limit = 500,
    int offset = 0,
  }) async {
    lastQuery = query;
    lastProject = project;
    lastOffset = offset;
    if (error != null) throw error!;
    final paged = pagesByOffset[offset];
    if (paged != null) return paged;
    return result ??
        const UserTodoPage(items: [], counts: UserTodoCounts(), total: 0);
  }

  @override
  Future<UserTodoItem> create({
    required String title,
    String? detail,
    UserTodoPriority? priority,
    UserTodoKind? kind,
    DateTime? dueAt,
    String? project,
  }) async {
    createCalls++;
    if (createError != null) throw createError!;
    createdTitle = title;
    return UserTodoItem(id: 99, title: title, status: UserTodoStatus.open);
  }

  @override
  Future<UserTodoItem> complete(int id) async {
    completeCalls++;
    return UserTodoItem(id: id, title: 'ship it', status: UserTodoStatus.done);
  }

  @override
  Future<UserTodoItem> update(
    int id, {
    String? title,
    String? detail,
    UserTodoPriority? priority,
    UserTodoKind? kind,
    DateTime? dueAt,
    bool clearDue = false,
  }) async {
    updateCalls++;
    lastUpdateTitle = title;
    lastUpdateDetail = detail;
    return UserTodoItem(
      id: id,
      title: title ?? 'ship it',
      status: UserTodoStatus.open,
    );
  }

  @override
  Future<void> delete(int id) async {
    deleteCalls++;
  }
}

void main() {
  final connection = SavedConnection(
    id: 'c1',
    label: 'test',
    host: 'test',
    port: 8642,
    apiKey: '',
  );

  testWidgets('loads rows and completes an open item', (tester) async {
    final fake = _FakeClient(
      result: const UserTodoPage(
        items: [
          UserTodoItem(
            id: 1,
            title: 'ship it',
            status: UserTodoStatus.open,
            project: 'hermes-android',
            priority: UserTodoPriority.high,
            kind: UserTodoKind.action,
          ),
        ],
        counts: UserTodoCounts(open: 1, total: 1),
        total: 1,
      ),
    );
    await tester.pumpWidget(
      testAppWithL10n(
        UserTodoScreen(
          connection: connection,
          dashboard: DashboardClient(host: 'test', port: 9119),
          client: fake,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('ship it'), findsOneWidget);
    expect(find.textContaining('hermes-android'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('user-todo-toggle-1')));
    await tester.pumpAndSettle();

    expect(fake.completeCalls, 1);
  });

  testWidgets('shows the not-enabled message for a 404', (tester) async {
    final fake = _FakeClient(error: const DashboardHttpException(404));
    await tester.pumpWidget(
      testAppWithL10n(
        UserTodoScreen(
          connection: connection,
          dashboard: DashboardClient(host: 'test', port: 9119),
          client: fake,
        ),
      ),
    );
    await tester.pumpAndSettle();

    final l10n = await loadTestL10n();
    expect(find.text(l10n.user_todo_not_enabled_on_connection), findsOneWidget);
  });

  testWidgets('maps a create 404 to plugin unavailable, not item missing', (
    tester,
  ) async {
    final fake = _FakeClient(
      result: const UserTodoPage(items: [], counts: UserTodoCounts(), total: 0),
    )..createError = const DashboardHttpException(404);
    await tester.pumpWidget(
      testAppWithL10n(
        UserTodoScreen(
          connection: connection,
          dashboard: DashboardClient(host: 'test', port: 9119),
          client: fake,
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('user-todo-create')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const Key('user-todo-title-field')),
      'new item',
    );
    await tester.tap(find.byKey(const Key('user-todo-save')));
    await tester.pumpAndSettle();

    final l10n = await loadTestL10n();
    expect(find.text(l10n.user_todo_not_enabled_on_connection), findsOneWidget);
    expect(find.text(l10n.user_todo_item_missing), findsNothing);
  });

  testWidgets('shows an empty state without throwing', (tester) async {
    final fake = _FakeClient(
      result: const UserTodoPage(items: [], counts: UserTodoCounts(), total: 0),
    );
    await tester.pumpWidget(
      testAppWithL10n(
        UserTodoScreen(
          connection: connection,
          dashboard: DashboardClient(host: 'test', port: 9119),
          client: fake,
        ),
      ),
    );
    await tester.pumpAndSettle();

    final l10n = await loadTestL10n();
    expect(find.text(l10n.user_todo_empty), findsOneWidget);
  });

  testWidgets('creates a todo from the editor dialog', (tester) async {
    final fake = _FakeClient(
      result: const UserTodoPage(items: [], counts: UserTodoCounts(), total: 0),
    )..projectsResult = const ['hermes-android'];
    await tester.pumpWidget(
      testAppWithL10n(
        UserTodoScreen(
          connection: connection,
          dashboard: DashboardClient(host: 'test', port: 9119),
          client: fake,
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('user-todo-create')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const Key('user-todo-title-field')),
      'new item',
    );
    await tester.tap(find.byKey(const Key('user-todo-save')));
    await tester.pumpAndSettle();

    expect(fake.createCalls, 1);
    expect(fake.createdTitle, 'new item');
  });

  testWidgets('debounces search into the page query', (tester) async {
    final fake = _FakeClient(
      result: const UserTodoPage(items: [], counts: UserTodoCounts(), total: 0),
    );
    await tester.pumpWidget(
      testAppWithL10n(
        UserTodoScreen(
          connection: connection,
          dashboard: DashboardClient(host: 'test', port: 9119),
          client: fake,
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.enterText(find.byKey(const Key('user-todo-search')), 'ship');
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();

    expect(fake.lastQuery, 'ship');
  });

  testWidgets('keeps the editor open when saving fails', (tester) async {
    final fake = _FakeClient(
      result: const UserTodoPage(items: [], counts: UserTodoCounts(), total: 0),
    )..createError = const DashboardHttpException(400, '{"detail":"标题不能为空"}');
    await tester.pumpWidget(
      testAppWithL10n(
        UserTodoScreen(
          connection: connection,
          dashboard: DashboardClient(host: 'test', port: 9119),
          client: fake,
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('user-todo-create')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const Key('user-todo-title-field')),
      'new item',
    );
    await tester.tap(find.byKey(const Key('user-todo-save')));
    await tester.pumpAndSettle();

    expect(fake.createCalls, 1);
    expect(find.byKey(const Key('user-todo-title-field')), findsOneWidget);
    expect(find.text('标题不能为空'), findsOneWidget);
  });

  testWidgets('opens the editor prefilled and saves an update', (tester) async {
    final fake = _FakeClient(
      result: const UserTodoPage(
        items: [
          UserTodoItem(
            id: 7,
            title: 'edit me',
            status: UserTodoStatus.open,
            priority: UserTodoPriority.high,
            kind: UserTodoKind.decision,
          ),
        ],
        counts: UserTodoCounts(open: 1, total: 1),
        total: 1,
      ),
    );
    await tester.pumpWidget(
      testAppWithL10n(
        UserTodoScreen(
          connection: connection,
          dashboard: DashboardClient(host: 'test', port: 9119),
          client: fake,
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('user-todo-7')));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<TextField>(find.byKey(const Key('user-todo-title-field')))
          .controller
          ?.text,
      'edit me',
    );
    await tester.tap(find.byKey(const Key('user-todo-save')));
    await tester.pumpAndSettle();

    expect(fake.updateCalls, 1);
    expect(fake.lastUpdateTitle, isNull);
    expect(fake.lastUpdateDetail, isNull);
  });

  testWidgets('project filter sends the selected project', (tester) async {
    final fake = _FakeClient(
      result: const UserTodoPage(
        items: [
          UserTodoItem(id: 1, title: 'in project', status: UserTodoStatus.open),
        ],
        counts: UserTodoCounts(open: 1, total: 1),
        total: 1,
      ),
    )..projectsResult = const ['hermes-android'];
    await tester.pumpWidget(
      testAppWithL10n(
        UserTodoScreen(
          connection: connection,
          dashboard: DashboardClient(host: 'test', port: 9119),
          client: fake,
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byType(DropdownButton<String>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('hermes-android').last);
    await tester.pumpAndSettle();

    expect(fake.lastProject, 'hermes-android');
  });

  testWidgets('load more requests the next offset and appends', (tester) async {
    final fake = _FakeClient()
      ..pagesByOffset = const {
        0: UserTodoPage(
          items: [
            UserTodoItem(id: 1, title: 'first', status: UserTodoStatus.open),
          ],
          counts: UserTodoCounts(open: 2, total: 2),
          total: 2,
        ),
        1: UserTodoPage(
          items: [
            UserTodoItem(id: 2, title: 'second', status: UserTodoStatus.open),
          ],
          counts: UserTodoCounts(open: 2, total: 2),
          total: 2,
        ),
      };
    await tester.pumpWidget(
      testAppWithL10n(
        UserTodoScreen(
          connection: connection,
          dashboard: DashboardClient(host: 'test', port: 9119),
          client: fake,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('first'), findsOneWidget);
    await tester.tap(find.text('Load more'));
    await tester.pumpAndSettle();

    expect(fake.lastOffset, 1);
    expect(find.text('second'), findsOneWidget);
  });

  testWidgets('delete asks for confirmation and cancel does not delete', (
    tester,
  ) async {
    final fake = _FakeClient(
      result: const UserTodoPage(
        items: [
          UserTodoItem(id: 3, title: 'delete me', status: UserTodoStatus.open),
        ],
        counts: UserTodoCounts(open: 1, total: 1),
        total: 1,
      ),
    );
    await tester.pumpWidget(
      testAppWithL10n(
        UserTodoScreen(
          connection: connection,
          dashboard: DashboardClient(host: 'test', port: 9119),
          client: fake,
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byType(PopupMenuButton<String>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(fake.deleteCalls, 0);

    await tester.tap(find.byType(PopupMenuButton<String>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete').last);
    await tester.pumpAndSettle();

    expect(fake.deleteCalls, 1);
  });

  testWidgets('the editor survives a large text scale', (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final fake = _FakeClient(
      result: const UserTodoPage(items: [], counts: UserTodoCounts(), total: 0),
    )..projectsResult = const ['hermes-android'];
    await tester.pumpWidget(
      testAppWithL10n(
        MediaQuery(
          data: const MediaQueryData(textScaler: TextScaler.linear(2.0)),
          child: UserTodoScreen(
            connection: connection,
            dashboard: DashboardClient(host: 'test', port: 9119),
            client: fake,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('user-todo-create')));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
  });

  testWidgets('row exposes action tooltips instead of state labels', (
    tester,
  ) async {
    final fake = _FakeClient(
      result: const UserTodoPage(
        items: [
          UserTodoItem(id: 4, title: 'open item', status: UserTodoStatus.open),
        ],
        counts: UserTodoCounts(open: 1, total: 1),
        total: 1,
      ),
    );
    await tester.pumpWidget(
      testAppWithL10n(
        UserTodoScreen(
          connection: connection,
          dashboard: DashboardClient(host: 'test', port: 9119),
          client: fake,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byTooltip('Mark complete'), findsOneWidget);
  });
}
