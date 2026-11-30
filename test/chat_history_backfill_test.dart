import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/l10n/l10n.dart';
import 'package:hermes_android/core/screens/chat_screen.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fake_voice_composer_adapter.dart';

/// A tool-heavy newest page (100 rows, no user prompt) followed by an older
/// page that holds the prompt and the reply before it. The screen must page
/// back instead of rendering one orphaned assistant bubble.
class _ToolHeavyBackfillHttpClient extends http.BaseClient {
  final List<Uri> requests = [];

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (request.method != 'GET' || !request.url.path.endsWith('/messages')) {
      return http.StreamedResponse(
        Stream.value(utf8.encode(jsonEncode({'error': 'unexpected request'}))),
        404,
        headers: {'content-type': 'application/json'},
      );
    }
    requests.add(request.url);
    final offset =
        int.tryParse(request.url.queryParameters['offset'] ?? '0') ?? 0;
    if (offset == 0) {
      return _jsonResponse([
        for (var i = 0; i < 99; i++)
          {
            'id': 1000 + i,
            'role': 'tool',
            'tool_name': 'terminal',
            'content': '{"output":"step $i"}',
          },
        {'id': 1099, 'role': 'assistant', 'content': 'tail reply'},
      ]);
    }
    return _jsonResponse([
      {'id': 800, 'role': 'user', 'content': 'older prompt'},
      {'id': 801, 'role': 'assistant', 'content': 'older answer'},
      {'id': 802, 'role': 'tool', 'tool_name': 'terminal', 'content': '{}'},
    ]);
  }

  http.StreamedResponse _jsonResponse(List<Map<String, dynamic>> messages) =>
      http.StreamedResponse(
        Stream.value(utf8.encode(jsonEncode({'data': messages}))),
        200,
        headers: {'content-type': 'application/json'},
      );
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({'verbose_mode': false});
  });

  testWidgets('a tool-heavy tail pages back to the prompt and its reply', (
    tester,
  ) async {
    final client = _ToolHeavyBackfillHttpClient();
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: preferredSupportedLocales(),
        localeListResolutionCallback: resolvePreferredLocale,
        home: ChatScreen(
          connection: SavedConnection(
            id: 'backfill-fixture',
            label: 'Backfill fixture',
            host: 'backfill.fixture',
            port: 8642,
            apiKey: 'fixture-key',
          ),
          session: const Session(
            id: 'backfill-session',
            title: 'Backfill chat',
            model: 'fixture-model',
            source: 'api_server',
            messageCount: 203,
            isActive: true,
            preview: '',
            startedAt: 1,
          ),
          testApiClient: ApiClient(
            baseUrl: 'http://backfill.fixture',
            apiKey: 'fixture-key',
            httpClient: client,
          ),
          testVoiceComposerAdapter: FakeVoiceComposerAdapter(),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pumpAndSettle();

    expect(client.requests, hasLength(2));
    expect(client.requests[0].queryParameters['limit'], '100');
    expect(client.requests[0].queryParameters['order'], 'latest');
    expect(client.requests[0].queryParameters['include_compacted'], 'true');
    expect(client.requests[0].queryParameters['offset'], isNull);
    expect(client.requests[1].queryParameters['offset'], '100');
    expect(find.text('older prompt'), findsOneWidget);
    expect(find.text('older answer'), findsOneWidget);
    expect(find.text('tail reply'), findsOneWidget);
  });
}
