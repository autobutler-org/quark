import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/models/ical_import_result.dart';
import 'package:quark/widgets/calendar/calendar_import_summary.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The summary the Sync dialog shows after an .ics import (#4880): the
/// counts, a sentence per reason events were left out, and the named ones
/// under their reason.
void main() {
  Future<void> pump(WidgetTester tester, ICalImportResult result) =>
      tester.pumpWidget(
        MaterialApp(
          theme: QuarkTheme.from(QuarkTokens.dark, Brightness.dark),
          home: Scaffold(
            body: SingleChildScrollView(
              child: CalendarImportSummary(result: result),
            ),
          ),
        ),
      );

  testWidgets('says what came in, what was left out, and names some', (
    tester,
  ) async {
    await pump(
      tester,
      ICalImportResult(
        imported: 214,
        unchanged: 3,
        skippedBy: const {
          ICalSkipReason.repeat: 22,
          ICalSkipReason.cancelled: 2,
          ICalSkipReason.unreadable: 1,
        },
        leftOut: [
          for (var i = 0; i < 20; i++)
            ICalLeftOutEvent(
              reason: ICalSkipReason.repeat,
              title: 'Yearly $i',
              start: DateTime.utc(2026, 10, 1 + i),
              allDay: true,
            ),
          const ICalLeftOutEvent(
            reason: ICalSkipReason.unreadable,
            title: 'No start',
          ),
        ],
      ),
    );
    expect(find.text('214 added, 3 already here.'), findsOneWidget);
    expect(
      find.text("22 repeat in a way Quark can't show yet."),
      findsOneWidget,
    );
    expect(find.text('2 were cancelled in the file.'), findsOneWidget);
    expect(find.text("1 couldn't be read."), findsOneWidget);
    expect(find.text("Repeats Quark can't show yet"), findsOneWidget);
    expect(find.text('Yearly 0 · Oct 1, 2026'), findsOneWidget);
    expect(find.text('…and 2 more'), findsOneWidget);
    expect(find.text("Couldn't be read"), findsOneWidget);
    expect(
      tester
          .widget<Text>(
            find.byKey(const ValueKey('calendar_import_left_out_20')),
          )
          .data,
      'No start · no date',
    );
  });

  testWidgets('an import that left nothing out says only the counts', (
    tester,
  ) async {
    await pump(tester, const ICalImportResult(imported: 4));
    expect(find.text('4 added.'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('calendar_import_left_out_0')),
      findsNothing,
    );
  });
}
