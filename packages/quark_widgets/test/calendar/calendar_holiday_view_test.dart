import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

void main() {
  final holiday = CalendarHolidayItem(
    date: DateTime(2026, 11, 26),
    title: 'Thanksgiving Day',
    source: 'United States',
    lunarNote: 'Dates may shift by a day based on local moon sighting.',
  );

  testBothViewports('CalendarHolidayView shows read-only details and actions', (
    tester,
    viewport,
  ) async {
    await pumpAt(
      tester,
      CalendarHolidayView(holiday: holiday, onAddEvent: () {}, onClose: () {}),
      size: viewport,
    );
    expect(find.text('Thanksgiving Day'), findsOneWidget);
    expect(find.text('United States · Public holiday'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('calendar_holiday_view_note')),
      findsOneWidget,
    );
    expect(find.text('Add an event on this day'), findsOneWidget);
    expect(find.text('Close'), findsOneWidget);
    // Holidays are never editable, deletable, or copied as duplicates.
    expect(find.text('Edit'), findsNothing);
    expect(find.text('Delete'), findsNothing);
    expect(find.text('Copy to my calendar'), findsNothing);
  });

  testWidgets('CalendarHolidayView invokes callbacks', (tester) async {
    var added = false;
    var closed = false;
    await pumpAt(
      tester,
      CalendarHolidayView(
        holiday: holiday,
        onAddEvent: () => added = true,
        onClose: () => closed = true,
      ),
      size: wideViewport,
    );
    await tester.tap(
      find.byKey(const ValueKey('calendar_holiday_view_add_event')),
    );
    expect(added, isTrue);
    await tester.tap(find.byKey(const ValueKey('calendar_holiday_view_close')));
    expect(closed, isTrue);
  });
}
