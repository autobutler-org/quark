import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// How to print the calendar on show (#4867).
void main() {
  CalendarPrintDialog dialog(
    List<String> events, {
    bool canPrintMonth = true,
    bool canIncludeHolidays = false,
    bool includeHolidays = true,
    bool isPrinting = false,
    String? error,
  }) => CalendarPrintDialog(
    subject: "Sam's calendar, February 2026",
    layout: CalendarPrintLayout.month,
    largePrint: false,
    canPrintMonth: canPrintMonth,
    canIncludeHolidays: canIncludeHolidays,
    includeHolidays: includeHolidays,
    isPrinting: isPrinting,
    error: error,
    onLayoutChanged: (value) => events.add('layout ${value.name}'),
    onLargePrintChanged: (value) => events.add('large $value'),
    onIncludeHolidaysChanged: canIncludeHolidays
        ? (value) => events.add('holidays $value')
        : null,
    onPrint: () => events.add('print'),
    onCancel: () => events.add('cancel'),
  );

  testBothViewports('offers both layouts and large print', (
    tester,
    size,
  ) async {
    final events = <String>[];
    await pumpAt(tester, dialog(events), size: size);
    expect(find.text("Sam's calendar, February 2026"), findsOneWidget);
    expect(find.text('Month'), findsOneWidget);
    expect(find.text('List'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('calendar_print_layout_list')));
    await tester.tap(find.byKey(const ValueKey('calendar_print_large')));
    await tester.tap(find.byKey(const ValueKey('calendar_print_go')));
    await tester.tap(find.byKey(const ValueKey('calendar_print_cancel')));
    await tester.pump();
    expect(events, ['layout list', 'large true', 'print', 'cancel']);
    expect(tester.takeException(), isNull);
  });

  testBothViewports('without the whole month on show offers only the list', (
    tester,
    size,
  ) async {
    await pumpAt(tester, dialog([], canPrintMonth: false), size: size);
    expect(
      find.byKey(const ValueKey('calendar_print_layout_month')),
      findsNothing,
    );
    expect(find.byKey(const ValueKey('calendar_print_large')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('while printing the buttons are off and an error shows', (
    tester,
  ) async {
    final events = <String>[];
    await pumpAt(
      tester,
      dialog(events, isPrinting: true, error: "Couldn't print the calendar."),
      size: wideViewport,
    );
    expect(find.text("Couldn't print the calendar."), findsOneWidget);
    expect(find.byType(QuarkLoader), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('calendar_print_go')));
    await tester.tap(find.byKey(const ValueKey('calendar_print_cancel')));
    await tester.tap(find.byKey(const ValueKey('calendar_print_large')));
    await tester.pump();
    expect(events, isEmpty);
  });

  testBothViewports(
    'offers Include holidays switch only when holidays are visible',
    (tester, size) async {
      await pumpAt(tester, dialog([]), size: size);
      expect(
        find.byKey(const ValueKey('calendar_print_holidays')),
        findsNothing,
      );

      final events = <String>[];
      await pumpAt(
        tester,
        dialog(events, canIncludeHolidays: true, includeHolidays: true),
        size: size,
      );
      expect(find.text('Include holidays'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('calendar_print_holidays')));
      await tester.pump();
      expect(events, ['holidays false']);
      expect(tester.takeException(), isNull);
    },
  );
}
