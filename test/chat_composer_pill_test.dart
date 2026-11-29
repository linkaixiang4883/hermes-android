import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/screens/chat_screen.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

/// Answers the chat screen's initial reads with empty payloads.
class _EmptyChatHttpClient extends http.BaseClient {
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    return http.StreamedResponse(
      Stream.value(utf8.encode('{"messages": []}')),
      200,
    );
  }
}

final _fixtureConnection = SavedConnection(
  id: 'pill-fixture',
  label: 'Pill fixture',
  host: 'pill.fixture',
  port: 8642,
  apiKey: '',
);

const _fixtureSession = Session(
  id: 'pill-session',
  title: 'Pill chat',
  model: 'fixture-model',
  source: 'test',
  messageCount: 0,
  isActive: true,
  preview: '',
  startedAt: 1,
);

Future<void> _pumpChat(WidgetTester tester) async {
  await tester.pumpWidget(
    MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: ChatScreen(
        connection: _fixtureConnection,
        session: _fixtureSession,
        testApiClient: ApiClient(
          baseUrl: 'http://pill.fixture',
          apiKey: '',
          httpClient: _EmptyChatHttpClient(),
        ),
      ),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 100));
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({'verbose_mode': false});
  });

  testWidgets('the format row stays hidden until there is a draft', (
    tester,
  ) async {
    await _pumpChat(tester);

    expect(find.byIcon(Icons.format_bold), findsNothing);
    expect(find.byIcon(Icons.code), findsNothing);
    expect(find.byIcon(Icons.format_italic), findsNothing);

    await tester.enterText(
      find.byKey(const Key('chat-message-composer')),
      'draft',
    );
    await tester.pump();

    expect(find.byIcon(Icons.format_bold), findsOneWidget);
    expect(find.byIcon(Icons.code), findsOneWidget);
    expect(find.byIcon(Icons.format_italic), findsOneWidget);
  });

  testWidgets('bold wraps a draft whose selection is invalid', (tester) async {
    await _pumpChat(tester);

    final controller = tester
        .widget<TextField>(find.byKey(const Key('chat-message-composer')))
        .controller!;
    // A controller set in code leaves the selection invalid; the formatter
    // must fall back to the end of the text instead of throwing.
    controller.text = 'draft';
    expect(controller.selection.isValid, isFalse);
    await tester.pump();

    await tester.tap(find.byIcon(Icons.format_bold));
    await tester.pump();

    expect(controller.text, 'draft****');
  });
}
