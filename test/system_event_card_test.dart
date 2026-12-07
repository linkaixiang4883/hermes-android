import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/l10n/l10n.dart';
import 'package:hermes_android/core/utils/system_event.dart';
import 'package:hermes_android/core/widgets/system_event_card.dart';

void main() {
  testWidgets('collapses details until the header is tapped', (tester) async {
    final event = SystemEvent.parse(
      content:
          '[IMPORTANT: Background process proc_abc completed normally '
          '(exit code 0).\nOutput:\nall good',
      identity: '7',
    )!;

    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(body: SystemEventCard(event: event)),
      ),
    );

    expect(find.text('Background task'), findsOneWidget);
    expect(find.textContaining('all good'), findsNothing);

    await tester.tap(find.byIcon(Icons.expand_more));
    await tester.pump();
    expect(find.textContaining('all good'), findsOneWidget);
  });
}
