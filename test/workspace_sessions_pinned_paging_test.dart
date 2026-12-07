// Review blocker #1: the stock gateway back-fills pinned sessions PAST the
// requested `limit` (api_server.py: list_sessions_rich include_pinned=True)
// and repeats those pins on later pages. A client that advances its offset
// by the RETURNED row count skips the window rows between the window and
// the back-fill, and a client that doesn't dedupe by id shows every pin
// once per page. This test drives the WorkspaceScreen session loader
// against a fake that reproduces the stock paging semantics.
import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/models/connection.dart';
import 'package:hermes_android/core/screens/workspace_screen.dart';
import 'package:hermes_android/core/screens/workspace_sessions_screen.dart';
import 'package:hermes_android/core/services/projects_gateway_client.dart';
import 'package:hermes_android/core/services/projects_repository.dart';
import 'package:hermes_android/core/theme/hermes_theme.dart';
import 'package:hermes_android/core/widgets/hermes_shell.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'support/l10n_test_utils.dart';
import 'package:hermes_android/l10n/app_localizations.dart';


const _now = 1750000000.0;

Map<String, dynamic> _windowRow(int index) => {
  'id': 'w$index',
  'title': 'Window chat $index',
  'model': 'gpt-oss-20b',
  'source': 'gateway',
  'message_count': 2,
  'preview': 'hello',
  'started_at': _now - index,
  'last_active': _now - index,
};

/// A pinned row: newest activity so it sorts to the top of every rendered
/// list, and `pinned: true` so the stock back-fill semantics apply.
Map<String, dynamic> _pinnedRow(String id) => {
  'id': id,
  'title': 'Pinned chat',
  'model': 'gpt-oss-20b',
  'source': 'gateway',
  'message_count': 2,
  'preview': 'pinned preview',
  'started_at': _now + 1000,
  'last_active': _now + 1000,
  'pinned': true,
};

/// Fake of the stock `GET /api/sessions` paging contract:
/// - serves `limit` window rows for the requested offset,
/// - APPENDS the pinned rows beyond `limit` (back-fill),
/// - repeats the pins on EVERY page,
/// - `has_more` is decided by the window rows only (pins don't count):
///   `has_more = (non-pinned rows in the combined response) >= limit`.
///
/// Records every paged offset so the test can assert the client advanced
/// by the REQUESTED window rather than the returned row count.
class _PinnedBackfillClient extends http.BaseClient {
  _PinnedBackfillClient({
    required this.totalWindow,
    required this.pinnedIds,
    this.pinnedWindowIndexes = const {},
  });

  final int totalWindow;
  final List<String> pinnedIds;

  /// Window indices that are THEMSELVES pinned — the case the reviewer
  /// flagged: a pin that already sits inside the base window makes the
  /// non-pinned count fall below `limit`, so the server reports
  /// has_more=false even while rows exist past the offset.
  final Set<int> pinnedWindowIndexes;

  /// Inclusive [start, end] window-index ranges that are THEMSELVES
  /// pinned — the full reviewer reproduction: a later base window made
  /// ENTIRELY of pins contributes zero unseen ids while unseen non-pinned
  /// rows still sit at a further offset.
  final List<String> requestedOffsets = [];

  bool _isPinnedWindowIndex(int i) =>
      pinnedWindowIndexes.contains(i);

  http.StreamedResponse _json(Map<String, dynamic> body, {int status = 200}) =>
      http.StreamedResponse(
        Stream.value(utf8.encode(jsonEncode(body))),
        status,
        headers: {'content-type': 'application/json'},
      );

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final uri = request.url;
    if (uri.path.endsWith('/health')) {
      return _json({'status': 'ok'});
    }
    if (uri.path.endsWith('/api/sessions')) {
      final offsetParam = uri.queryParameters['offset'];
      if (offsetParam == null) {
        // Health-check auth confirmation: no paging params, answer empty.
        return _json({'object': 'list', 'data': [], 'has_more': false});
      }
      final offset = int.parse(offsetParam);
      requestedOffsets.add(offsetParam);
      final limit = int.tryParse(uri.queryParameters['limit'] ?? '') ?? 50;
      final windowRows = [
        for (var i = offset; i < offset + limit && i < totalWindow; i++)
          if (_isPinnedWindowIndex(i)) _pinnedRow('w$i') else _windowRow(i),
      ];
      // Back-fill: stock appends EVERY pinned row the window missed
      // (external pins AND pinned window rows outside the current
      // window), deduped against the window.
      final windowIds = windowRows.map((r) => r['id']).toSet();
      final allPinned = [
        ...pinnedIds.map(_pinnedRow),
        for (var i = 0; i < totalWindow; i++)
          if (_isPinnedWindowIndex(i)) _pinnedRow('w$i'),
      ];
      final seenBackfill = <String>{};
      final backfill = allPinned
          .where(
            (r) => !windowIds.contains(r['id']) && seenBackfill.add(r['id']!),
          )
          .toList();
      // Pins lead the payload so they always render in the viewport; the
      // stock gateway repeats them on every page.
      final rows = [...backfill, ...windowRows];
      // The stock computation: only non-pinned rows decide has_more
      // (api_server.py: windowed = sum(not pinned); has_more = windowed
      // >= limit). A pinned-in-window row drops the count below limit.
      final windowed = rows.where((r) => r['pinned'] != true).length;
      return _json({
        'object': 'list',
        'data': rows,
        'limit': limit,
        'offset': offset,
        'has_more': windowed >= limit,
      });
    }
    return _json({'error': 'unexpected request ${uri.path}'}, status: 404);
  }
}

SavedConnection _connection(String id) => SavedConnection(
  id: id,
  label: 'Paging fixture',
  host: 'paging.fixture',
  port: 8642,
  apiKey: 'fixture-key',
);

void main() {
  late AppLocalizations l10n;

  setUpAll(() async {
    l10n = await loadTestL10n();
  });
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('WorkspaceScreen Home loader paging vs pinned back-fill', () {
    testWidgets('advances by the requested window and never duplicates pins', (
      tester,
    ) async {
      // Home pages at 100; 120 window rows forces a second page.
      final fake = _PinnedBackfillClient(
        totalWindow: 120,
        pinnedIds: const ['pin-a'],
      );
      tester.view.physicalSize = const Size(500, 1200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final repository = ProjectsRepository(
        client: ProjectsGatewayClient((method, params) async {
          if (method == 'projects.list') {
            return {
              'jsonrpc': '2.0',
              'id': 1,
              'result': {'projects': const [], 'active_id': null},
            };
          }
          if (method == 'projects.tree') {
            return {
              'jsonrpc': '2.0',
              'id': 1,
              'result': {
                'projects': const [],
                'active_id': null,
                'scoped_session_ids': const [],
              },
            };
          }
          return {'jsonrpc': '2.0', 'id': 1, 'result': const {}};
        }),
        preferences: await SharedPreferences.getInstance(),
        connectionId: 'paging-2',
      );

      await tester.pumpWidget(
        MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
          theme: hermesTheme(Brightness.dark),
          home: WorkspaceScreen(
            connection: _connection('paging-2'),
            repositoryFactory: (_) => repository,
            testSessionsHttpClient: fake,
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Open the Chats browser over the same paged list.
      await tester.tap(find.text(HermesDestination.chats.label(l10n)).last);
      await tester.pumpAndSettle();
      expect(find.byType(WorkspaceSessionsScreen), findsOneWidget);

      // First paint is one page (Desktop parity). Older rows arrive only
      // when the list is scrolled to its end, and then at the requested
      // window offset (100), never at 101 or by the returned row count.
      expect(
        fake.requestedOffsets.toSet(),
        {'0'},
        reason: 'opening the list must not page the whole history',
      );

      final chatsScope = find.byType(WorkspaceSessionsScreen);
      // The Chats browser's ListView CLIPS: rows outside the viewport are
      // not in the widget tree at all, so every row assertion must scroll
      // the row into view first (scrollUntilVisible only succeeds for
      // rows actually built). scrollUntilVisible wants the Scrollable
      // ancestor, not the ListView child.
      // The pane also holds a horizontal chip SingleChildScrollView —
      // target only the vertical list Scrollable.
      final chatsScrollable = find.descendant(
        of: chatsScope,
        matching: find.byWidgetPredicate(
          (w) => w is Scrollable && w.axis == Axis.vertical,
        ),
      );

      // The pin repeated on page two appears exactly once (dedupe).
      await tester.scrollUntilVisible(
        find.descendant(of: chatsScope, matching: find.text('Pinned chat')),
        400,
        scrollable: chatsScrollable,
        maxScrolls: 40,
      );
      await tester.pumpAndSettle();
      expect(
        find.descendant(of: chatsScope, matching: find.text('Pinned chat')),
        findsOneWidget,
      );

      // Rows past the first-page window boundary — the ones the old
      // offset-by-returned-count bug skipped — are present.
      await tester.scrollUntilVisible(
        find.descendant(of: chatsScope, matching: find.text('Window chat 100')),
        400,
        scrollable: chatsScrollable,
        maxScrolls: 80,
      );
      await tester.pumpAndSettle();
      expect(
        find.descendant(of: chatsScope, matching: find.text('Window chat 100')),
        findsOneWidget,
      );
      expect(
        fake.requestedOffsets,
        contains('100'),
        reason: 'scrolling to the end must request the next window',
      );
      expect(
        fake.requestedOffsets.every((o) => int.parse(o) % 100 == 0),
        isTrue,
        reason: 'offsets must advance by the requested window',
      );
      await tester.scrollUntilVisible(
        find.descendant(of: chatsScope, matching: find.text('Window chat 119')),
        400,
        scrollable: chatsScrollable,
        maxScrolls: 80,
      );
      await tester.pumpAndSettle();
      expect(
        find.descendant(of: chatsScope, matching: find.text('Window chat 119')),
        findsOneWidget,
      );
    });

    testWidgets(
      'a pin INSIDE the base window (has_more=false too early) does not '
      'stop the Home loader',
      (tester) async {
        // Home pages at 100; 120 window rows. Window row 5 is itself
        // pinned: page 0's combined response carries 99 non-pinned rows,
        // so the stock has_more (windowed >= limit) reports FALSE even
        // though rows 100-119 exist. The loader must keep paging on the
        // new-id signal instead.
        final fake = _PinnedBackfillClient(
          totalWindow: 120,
          pinnedIds: const ['pin-a'],
          pinnedWindowIndexes: const {5},
        );
        tester.view.physicalSize = const Size(500, 1200);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final repository = ProjectsRepository(
          client: ProjectsGatewayClient((method, params) async {
            if (method == 'projects.list') {
              return {
                'jsonrpc': '2.0',
                'id': 1,
                'result': {'projects': const [], 'active_id': null},
              };
            }
            if (method == 'projects.tree') {
              return {
                'jsonrpc': '2.0',
                'id': 1,
                'result': {
                  'projects': const [],
                  'active_id': null,
                  'scoped_session_ids': const [],
                },
              };
            }
            return {'jsonrpc': '2.0', 'id': 1, 'result': const {}};
          }),
          preferences: await SharedPreferences.getInstance(),
          connectionId: 'paging-inwin-home',
        );

        await tester.pumpWidget(
          MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
            theme: hermesTheme(Brightness.dark),
            home: WorkspaceScreen(
              connection: _connection('paging-inwin-home'),
              repositoryFactory: (_) => repository,
              testSessionsHttpClient: fake,
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text(HermesDestination.chats.label(l10n)).last);
        await tester.pumpAndSettle();
        expect(find.byType(WorkspaceSessionsScreen), findsOneWidget);

        expect(
          fake.requestedOffsets.toSet(),
          {'0'},
          reason: 'the first paint is one page; later pages are lazy',
        );

        final chatsScope = find.byType(WorkspaceSessionsScreen);
        final chatsScrollable = find.descendant(
          of: chatsScope,
          matching: find.byWidgetPredicate(
            (w) => w is Scrollable && w.axis == Axis.vertical,
          ),
        );
        await tester.scrollUntilVisible(
          find.descendant(
            of: chatsScope,
            matching: find.text('Window chat 119'),
          ),
          400,
          scrollable: chatsScrollable,
          maxScrolls: 80,
        );
        await tester.pumpAndSettle();
        expect(
          find.descendant(
            of: chatsScope,
            matching: find.text('Window chat 119'),
          ),
          findsOneWidget,
        );
        // The lazy page still arrives even though the stock has_more said
        // false on page 0 (a pinned-in-window row made its count short).
        expect(fake.requestedOffsets, contains('100'));
      },
    );
  });
}
