
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/models/session.dart';
import 'package:hermes_android/core/screens/workspace_sessions_screen.dart';
import 'package:hermes_android/core/services/local_chat_pin_store.dart';
import 'package:hermes_android/core/theme/hermes_theme.dart';
import 'package:hermes_android/core/widgets/hermes_components.dart';
import 'package:hermes_android/core/widgets/hermes_shell.dart';
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:shared_preferences/shared_preferences.dart';


const _now = 1750000000.0;

Session _session(String id, String title, {double activity = _now}) => Session(
  id: id,
  title: title,
  model: 'test',
  source: 'gateway',
  messageCount: 1,
  isActive: false,
  preview: '',
  startedAt: activity,
  lastActive: activity,
);

MaterialApp _app(Widget child) => MaterialApp(
  localizationsDelegates: AppLocalizations.localizationsDelegates,
  supportedLocales: AppLocalizations.supportedLocales,
  theme: hermesTheme(Brightness.dark),
  home: child,
);

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets(
    'Workspace pins are device-only, above date groups, and survive reopening',
    (tester) async {
      final prefs = await SharedPreferences.getInstance();
      final store = LocalChatPinStore(prefs, connectionId: 'workspace');
      final now = DateTime.fromMillisecondsSinceEpoch((_now * 1000).toInt());
      final old = _session('old', 'Older chat', activity: _now - 86400 * 20);
      final recent = _session('recent', 'Recent chat');
      final data = WorkspaceSessionsData(sessions: [recent, old]);
      Widget screen() => WorkspaceSessionsScreen(
        title: 'Chats',
        view: WorkspaceSessionView.all,
        embedded: true,
        now: now,
        pinStore: store,
        load: () async => data,
        onOpenSession: (_) {},
      );

      await tester.pumpWidget(_app(screen()));
      await tester.pumpAndSettle();
      final oldRow = find.ancestor(
        of: find.text('Older chat'),
        matching: find.byType(HermesCard),
      );
      await tester.tap(
        find.descendant(
          of: oldRow,
          matching: find.byType(PopupMenuButton<String>),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Pin on this device').last);
      await tester.pumpAndSettle();

      expect(await store.load(), ['old']);
      expect(old.pinned, isFalse);
      expect(find.text('Pinned on this device'), findsOneWidget);
      expect(
        tester.getTopLeft(find.text('Older chat')).dy,
        lessThan(tester.getTopLeft(find.text('Recent chat')).dy),
      );

      await tester.tap(find.widgetWithText(ChoiceChip, 'Recent'));
      await tester.pumpAndSettle();
      expect(
        find.text('Older chat'),
        findsNothing,
        reason: 'local pins must not bypass the active filter',
      );
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(_app(screen()));
      await tester.pumpAndSettle();
      expect(find.text('Pinned on this device'), findsOneWidget);
      expect(
        tester.getTopLeft(find.text('Older chat')).dy,
        lessThan(tester.getTopLeft(find.text('Recent chat')).dy),
      );

      final reopenedRow = find.ancestor(
        of: find.text('Older chat'),
        matching: find.byType(HermesCard),
      );
      await tester.tap(
        find.descendant(
          of: reopenedRow,
          matching: find.byType(PopupMenuButton<String>),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Unpin on this device').last);
      await tester.pumpAndSettle();
      expect(await store.load(), isEmpty);
      expect(find.text('Pinned on this device'), findsNothing);
    },
  );

  testWidgets('a retained Chats pane reloads a pin on a compressed chat', (
    tester,
  ) async {
    final prefs = await SharedPreferences.getInstance();
    final store = LocalChatPinStore(prefs, connectionId: 'shared');
    final tip = Session(
      id: 'tip',
      lineageRootId: 'root',
      title: 'Continued chat',
      model: 'test',
      source: 'gateway',
      messageCount: 1,
      isActive: false,
      preview: '',
      startedAt: _now - 100,
      lastActive: _now - 100,
    );
    Widget pane(bool active) => _app(
      HermesPaneVisibility(
        active: active,
        child: WorkspaceSessionsScreen(
          title: 'Chats',
          view: WorkspaceSessionView.all,
          embedded: true,
          pinStore: store,
          load: () async => WorkspaceSessionsData(
            sessions: [_session('new', 'Newer chat'), tip],
          ),
          onOpenSession: (_) {},
        ),
      ),
    );

    await tester.pumpWidget(pane(true));
    await tester.pumpAndSettle();
    await tester.pumpWidget(pane(false));
    await tester.pumpAndSettle();
    await LocalChatPinStore(
      prefs,
      connectionId: 'shared',
    ).setPinned('root', pinned: true);
    await tester.pumpWidget(pane(true));
    await tester.pumpAndSettle();
    expect(find.text('Pinned on this device'), findsOneWidget);
    expect(
      tester.getTopLeft(find.text('Continued chat')).dy,
      lessThan(tester.getTopLeft(find.text('Newer chat')).dy),
    );

    final tipRow = find.ancestor(
      of: find.text('Continued chat'),
      matching: find.byType(HermesCard),
    );
    await tester.tap(
      find.descendant(
        of: tipRow,
        matching: find.byType(PopupMenuButton<String>),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Unpin on this device'), findsOneWidget);
    await tester.tap(find.text('Unpin on this device'));
    await tester.pumpAndSettle();
    expect(await store.load(), isEmpty);
  });

  testWidgets('server pin calls the callback and keeps device pins empty', (
    tester,
  ) async {
    final prefs = await SharedPreferences.getInstance();
    final store = LocalChatPinStore(prefs, connectionId: 'server-pin');
    final now = DateTime.fromMillisecondsSinceEpoch((_now * 1000).toInt());
    final old = _session('old', 'Older chat', activity: _now - 86400 * 20);
    final recent = _session('recent', 'Recent chat');
    final calls = <String>[];
    final data = WorkspaceSessionsData(sessions: [recent, old]);

    await tester.pumpWidget(
      _app(
        WorkspaceSessionsScreen(
          title: 'Chats',
          view: WorkspaceSessionView.all,
          embedded: true,
          now: now,
          pinStore: store,
          load: () async => data,
          onOpenSession: (_) {},
          onSetPinned: (session, pinned) async {
            calls.add('${session.id}:$pinned');
            return pinned;
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    final oldRow = find.ancestor(
      of: find.text('Older chat'),
      matching: find.byType(HermesCard),
    );
    await tester.tap(
      find.descendant(
        of: oldRow,
        matching: find.byType(PopupMenuButton<String>),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Pin chat').last);
    await tester.pumpAndSettle();

    expect(calls, ['old:true']);
    expect(await store.load(), isEmpty);
    expect(find.text('Pinned'), findsOneWidget);
    expect(
      tester.getTopLeft(find.text('Older chat')).dy,
      lessThan(tester.getTopLeft(find.text('Recent chat')).dy),
    );

    final pinnedRow = find.ancestor(
      of: find.text('Older chat'),
      matching: find.byType(HermesCard),
    );
    await tester.tap(
      find.descendant(
        of: pinnedRow,
        matching: find.byType(PopupMenuButton<String>),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Unpin chat').last);
    await tester.pumpAndSettle();
    expect(calls, ['old:true', 'old:false']);
    expect(find.text('Pinned'), findsNothing);
  });

  testWidgets('archive calls the server callback and removes the row', (
    tester,
  ) async {
    final prefs = await SharedPreferences.getInstance();
    final store = LocalChatPinStore(prefs, connectionId: 'server-archive');
    final now = DateTime.fromMillisecondsSinceEpoch((_now * 1000).toInt());
    final old = _session('old', 'Older chat', activity: _now - 86400 * 20);
    final recent = _session('recent', 'Recent chat');
    final calls = <String>[];
    var archived = false;
    final data = WorkspaceSessionsData(sessions: [recent, old]);

    await tester.pumpWidget(
      _app(
        WorkspaceSessionsScreen(
          title: 'Chats',
          view: WorkspaceSessionView.all,
          embedded: true,
          now: now,
          pinStore: store,
          load: () async => archived
              ? WorkspaceSessionsData(
                  sessions: [recent, old.withArchived(true)],
                )
              : data,
          onOpenSession: (_) {},
          onSetArchived: (session, next) async {
            calls.add('${session.id}:$next');
            archived = next;
            return next;
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    final oldRow = find.ancestor(
      of: find.text('Older chat'),
      matching: find.byType(HermesCard),
    );
    await tester.tap(
      find.descendant(
        of: oldRow,
        matching: find.byType(PopupMenuButton<String>),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Archive chat').last);
    await tester.pumpAndSettle();

    expect(calls, ['old:true']);
    expect(find.text('Older chat'), findsNothing);
    expect(find.text('Recent chat'), findsOneWidget);
  });
}
