// cspell:ignore webcal

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// Asks for the link of a calendar to follow (#4885).
void main() {
  testBothViewports('asks for a link and a name in plain words', (
    tester,
    size,
  ) async {
    await pumpAt(tester, CalendarFollowForm(onSubmit: (_, _) {}), size: size);
    expect(find.text(CalendarFollowForm.help), findsOneWidget);
    for (final word in const ['iCal', 'ICS', 'feed', 'webcal', 'subscribe']) {
      expect(find.textContaining(word, findRichText: true), findsNothing);
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('sends the trimmed link and name once there is a link', (
    tester,
  ) async {
    final sent = <(String, String)>[];
    await pumpAt(
      tester,
      CalendarFollowForm(onSubmit: (link, name) => sent.add((link, name))),
    );
    final submit = find.byKey(const ValueKey('calendar_follow_submit'));
    expect(tester.widget<FilledButton>(submit).onPressed, isNull);

    await tester.enterText(
      find.byKey(const ValueKey('calendar_follow_link')),
      '  https://school.example/terms  ',
    );
    await tester.enterText(
      find.byKey(const ValueKey('calendar_follow_name')),
      ' School ',
    );
    await tester.pump();
    await tester.tap(submit);
    expect(sent, [('https://school.example/terms', 'School')]);
  });

  testBothViewports('shows a loader while the link is checked', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      CalendarFollowForm(isSubmitting: true, onSubmit: (_, _) {}),
      size: size,
    );
    expect(find.byType(QuarkLoader), findsOneWidget);
    expect(
      tester
          .widget<FilledButton>(
            find.byKey(const ValueKey('calendar_follow_submit')),
          )
          .onPressed,
      isNull,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('shows the refusal it is given', (tester) async {
    await pumpAt(
      tester,
      CalendarFollowForm(
        error: "That link isn't a calendar.",
        onSubmit: (_, _) {},
      ),
    );
    expect(find.byKey(const ValueKey('calendar_follow_error')), findsOneWidget);
  });
}
