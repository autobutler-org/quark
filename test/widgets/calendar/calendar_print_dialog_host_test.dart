import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:quark/controllers/calendar_controller.dart';
import 'package:quark/controllers/calendar_holidays_controller.dart';
import 'package:quark/models/calendar_event.dart';
import 'package:quark/models/calendar_holiday.dart';
import 'package:quark/models/calendar_view.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/widgets/calendar/calendar_print_dialog_host.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The Calendar page's Print (#4867): the dialog over what is on show, and
/// the page it hands the print dialog.
void main() {
  final feb = DateTime(2026, 2, 10);

  CalendarEvent event(int id, String owner, {required bool mine}) =>
      CalendarEvent.fromJson({
        'id': id,
        'calendarId': 1,
        'title': 'Dentist $id',
        'notes': 'Bring the forms',
        'location': 'Main St',
        'start': DateTime(2026, 2, 10, 9 + id).toUtc().toIso8601String(),
        'end': DateTime(2026, 2, 10, 10 + id).toUtc().toIso8601String(),
        'allDay': false,
        'timeZone': '',
        'repeat': 'none',
        'reminderMinutes': null,
        'colorIndex': 0,
        'owner': owner,
        'mine': mine,
      });

  /// Geist from the package, as the app bundles it.
  Future<pw.ThemeData> geist() async {
    pw.Font font(String cut) => pw.Font.ttf(
      ByteData.sublistView(
        File('packages/quark_widgets/fonts/Geist-$cut.ttf').readAsBytesSync(),
      ),
    );
    return pw.ThemeData.withFont(
      base: font('Regular'),
      bold: font('Bold'),
      italic: font('Italic'),
    );
  }

  Future<CalendarController> pump(
    WidgetTester tester, {
    required CalendarView view,
    required PrintPdfFn printPdf,
    String? person,
    List<CalendarHoliday> viewHolidays = const [],
    bool holidaysEnabled = false,
  }) async {
    final holidaysController = CalendarHolidaysController(
      loadSettings: () async => holidaysEnabled
          ? const CalendarHolidaySettings(
              countries: [CalendarHolidayEntry(code: 'US')],
              firstYear: 2024,
              lastYear: 2034,
            )
          : const CalendarHolidaySettings(),
      loadMySettings: () async => const {},
      updateMySettings: (change) async => change({}),
    );
    await holidaysController.load();
    final calendar = CalendarController(
      listEvents: (_, _) async => [
        event(1, 'me', mine: true),
        event(2, 'sam', mine: false),
      ],
      listHolidays: (_, _) async => viewHolidays,
      canListPeople: () => false,
      clock: () => feb,
      holidays: holidaysController,
    );
    await calendar.show(view, feb, person: person);
    await tester.pumpWidget(
      MaterialApp(
        theme: QuarkTheme.from(QuarkTokens.light, Brightness.light),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showDialog<void>(
                context: context,
                builder: (_) => CalendarPrintDialogHost(
                  calendar: calendar,
                  printPdf: printPdf,
                  loadTheme: geist,
                ),
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    return calendar;
  }

  testWidgets('prints the filtered month and closes', (tester) async {
    final printed = <(String, Uint8List)>[];
    await pump(
      tester,
      view: CalendarView.month,
      person: 'sam',
      printPdf: (build, name) async =>
          printed.add((name, await build(PdfPageFormat.letter))),
    );
    expect(find.text("sam's calendar, February 2026"), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('calendar_print_large')));
    await tester.pump();
    await tester.runAsync(() async {
      await tester.tap(find.byKey(const ValueKey('calendar_print_go')));
      await Future<void>.delayed(const Duration(milliseconds: 500));
    });
    await tester.pumpAndSettle();

    expect(printed, hasLength(1));
    expect(printed.single.$1, "sam's calendar, February 2026");
    expect(String.fromCharCodes(printed.single.$2.take(4)), '%PDF');
    expect(find.byType(CalendarPrintDialogHost), findsNothing);
  });

  testWidgets('a week prints as a list only', (tester) async {
    await pump(tester, view: CalendarView.week, printPdf: (_, _) async {});
    expect(
      find.byKey(const ValueKey('calendar_print_layout_month')),
      findsNothing,
    );
    expect(find.text("Everyone's calendar, Feb 8 – 14, 2026"), findsOneWidget);
  });

  testWidgets('a failure stays open and says so', (tester) async {
    const error = ApiException(500, 'print');
    await pump(
      tester,
      view: CalendarView.list,
      printPdf: (_, _) async => throw error,
    );
    await tester.runAsync(() async {
      await tester.tap(find.byKey(const ValueKey('calendar_print_go')));
      await Future<void>.delayed(const Duration(milliseconds: 200));
    });
    await tester.pumpAndSettle();
    expect(find.byType(CalendarPrintDialogHost), findsOneWidget);
    expect(
      find.text(Errors.message(error, 'print the calendar')),
      findsOneWidget,
    );
  });

  testWidgets(
    'offers Include holidays when visible and omits holidays when switched off',
    (tester) async {
      final holiday = CalendarHoliday(
        date: DateTime(2026, 2, 16),
        title: "Presidents' Day",
        source: 'United States',
      );
      final withHolidays = <Uint8List>[];
      await pump(
        tester,
        view: CalendarView.month,
        holidaysEnabled: true,
        viewHolidays: [holiday],
        printPdf: (build, _) async =>
            withHolidays.add(await build(PdfPageFormat.letter)),
      );
      expect(
        find.byKey(const ValueKey('calendar_print_holidays')),
        findsOneWidget,
      );
      await tester.runAsync(() async {
        await tester.tap(find.byKey(const ValueKey('calendar_print_go')));
        await Future<void>.delayed(const Duration(milliseconds: 500));
      });
      await tester.pumpAndSettle();

      final withoutHolidays = <Uint8List>[];
      await pump(
        tester,
        view: CalendarView.month,
        holidaysEnabled: true,
        viewHolidays: [holiday],
        printPdf: (build, _) async =>
            withoutHolidays.add(await build(PdfPageFormat.letter)),
      );
      await tester.tap(find.byKey(const ValueKey('calendar_print_holidays')));
      await tester.pump();
      await tester.runAsync(() async {
        await tester.tap(find.byKey(const ValueKey('calendar_print_go')));
        await Future<void>.delayed(const Duration(milliseconds: 500));
      });
      await tester.pumpAndSettle();

      expect(withHolidays, hasLength(1));
      expect(withoutHolidays, hasLength(1));
      expect(withHolidays.single, isNot(equals(withoutHolidays.single)));
    },
  );
}
