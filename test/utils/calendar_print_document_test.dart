import 'package:flutter_test/flutter_test.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:quark/models/calendar_view.dart';
import 'package:quark/utils/calendar_print_document.dart';
import 'package:quark_widgets/quark_widgets.dart';

CalendarEventItem _event(
  int id,
  DateTime start,
  DateTime end, {
  bool allDay = false,
  String title = 'Event',
  String location = '',
}) => CalendarEventItem(
  eventId: id,
  title: title,
  start: start,
  end: end,
  allDay: allDay,
  colorIndex: id % 3,
  location: location,
);

/// [items] under each date they cover, as the page's agenda groups them.
List<CalendarDayEvents> _agenda(
  List<DateTime> dates,
  List<CalendarEventItem> items,
) => [
  for (final day in dates)
    CalendarDayEvents(
      day: day,
      events: [
        for (final item in items)
          if (item.dates.any((d) => CalendarDates.isSameDay(d, day))) item,
      ],
    ),
];

/// Saves [doc] and returns how many pages it came to.
Future<int> _pages(pw.Document doc) async {
  final bytes = await doc.save();
  expect(String.fromCharCodes(bytes.take(4)), '%PDF');
  return doc.document.pdfPageList.pages.length;
}

/// The printed calendar (#4867), laid out without a printer.
void main() {
  group('planCalendarPrintMonth', () {
    test('a February that starts on the first weekday is four weeks', () {
      // February 2026 starts on a Sunday and has 28 days.
      final feb = DateTime(2026, 2);
      final plan = planCalendarPrintMonth(
        anchor: feb,
        days: const [],
        perDay: 5,
      );
      expect(plan.weeks, hasLength(4));
      expect(plan.weeks.first.first.day, DateTime(2026, 2));
      expect(plan.weeks.last.last.day, DateTime(2026, 2, 28));
      expect(plan.weeks.expand((w) => w).every((c) => c.inMonth), isTrue);
    });

    test('a month across six weeks gets six rows, padding dates empty', () {
      // August 2026 starts on a Saturday and ends on a Monday.
      final aug = DateTime(2026, 8);
      final grid = CalendarDates.monthGrid(aug);
      final spill = _event(
        1,
        DateTime(2026, 7, 31, 9),
        DateTime(2026, 7, 31, 10),
      );
      final plan = planCalendarPrintMonth(
        anchor: aug,
        days: _agenda(grid, [spill]),
        perDay: 5,
      );
      expect(plan.weeks, hasLength(6));
      expect(plan.weeks.every((w) => w.length == 7), isTrue);
      final july31 = plan.weeks.first.firstWhere(
        (c) => c.day == DateTime(2026, 7, 31),
      );
      expect(july31.inMonth, isFalse);
      expect(july31.shown, isEmpty);
    });

    test('weeks start on the weekday the screen starts them', () {
      final plan = planCalendarPrintMonth(
        anchor: DateTime(2026, 2),
        days: const [],
        perDay: 5,
        firstWeekday: DateTime.monday,
      );
      expect(plan.weeks.first.first.day.weekday, DateTime.monday);
      // A Monday start pushes February 1st, a Sunday, into a fifth row.
      expect(plan.weeks, hasLength(5));
    });

    test('a day with twelve events spills what its box cannot hold', () {
      final day = DateTime(2026, 2, 10);
      final events = [
        for (var i = 0; i < 12; i++)
          _event(i, DateTime(2026, 2, 10, 8 + i), DateTime(2026, 2, 10, 9 + i)),
      ];
      final plan = planCalendarPrintMonth(
        anchor: day,
        days: _agenda([day], events),
        perDay: 5,
      );
      final cell = plan.weeks.expand((w) => w).firstWhere((c) => c.day == day);
      expect(cell.shown, events.sublist(0, 4));
      expect(cell.more, 8);
      expect(plan.spill, hasLength(1));
      expect(plan.spill.single.day, day);
      expect(plan.spill.single.events, events.sublist(4));
    });

    test('an all-day event across a week boundary shows in both rows', () {
      // Saturday the 14th to Monday the 16th: the row breaks on Sunday.
      final trip = _event(
        1,
        DateTime(2026, 2, 14),
        DateTime(2026, 2, 17),
        allDay: true,
        title: 'Trip',
      );
      final grid = CalendarDates.monthGrid(DateTime(2026, 2));
      final plan = planCalendarPrintMonth(
        anchor: DateTime(2026, 2),
        days: _agenda(grid, [trip]),
        perDay: 5,
      );
      final rows = [
        for (final (i, week) in plan.weeks.indexed)
          for (final cell in week)
            if (cell.shown.contains(trip)) (i, cell.day.day),
      ];
      expect(rows, [(1, 14), (2, 15), (2, 16)]);
      expect(calendarPrintTime(trip, DateTime(2026, 2, 15)), 'All day');
    });
  });

  test('large print holds fewer events per box, never smaller type', () {
    final normal = calendarPrintMonthRoom(PdfPageFormat.letter, 6);
    final large = calendarPrintMonthRoom(
      PdfPageFormat.letter,
      6,
      largePrint: true,
    );
    expect(normal.perDay, greaterThan(large.perDay));
    expect(large.perDay, greaterThanOrEqualTo(1));
    // A four-week February has taller boxes than a six-week month.
    expect(
      calendarPrintMonthRoom(PdfPageFormat.letter, 4).perDay,
      greaterThan(normal.perDay),
    );
  });

  test('calendarPrintTime follows the 12 or 24 hour setting', () {
    final dinner = _event(
      1,
      DateTime(2026, 2, 10, 18),
      DateTime(2026, 2, 10, 19, 30),
    );
    final day = DateTime(2026, 2, 10);
    expect(calendarPrintTime(dinner, day), '6:00 – 7:30 PM');
    expect(calendarPrintTime(dinner, day, use24Hour: true), '18:00 – 19:30');
    expect(calendarPrintTime(dinner, day, compact: true), '6pm');
    final overnight = _event(
      2,
      DateTime(2026, 2, 10, 22),
      DateTime(2026, 2, 11, 6),
    );
    expect(calendarPrintTime(overnight, day), 'From 10:00 PM');
    expect(
      calendarPrintTime(overnight, DateTime(2026, 2, 11)),
      'Until 6:00 AM',
    );
  });

  test('calendarPrintOwner names whose events print', () {
    expect(calendarPrintOwner(), "Everyone's calendar");
    expect(calendarPrintOwner(mine: true), 'My calendar');
    expect(calendarPrintOwner(person: 'Sam'), "Sam's calendar");
    expect(calendarPrintOwner(person: 'Chris'), "Chris' calendar");
  });

  test('a List printout of Month covers only the month, not its padding', () {
    final aug = DateTime(2026, 8);
    final agenda = _agenda(CalendarDates.monthGrid(aug), const []);
    final days = calendarPrintDays(CalendarView.month, aug, agenda);
    expect(days, hasLength(31));
    expect(days.first.day, DateTime(2026, 8));
    final week = _agenda(CalendarDates.weekOf(aug), const []);
    expect(calendarPrintDays(CalendarView.week, aug, week), week);
  });

  group('buildCalendarPrintDocument', () {
    final feb = DateTime(2026, 2);
    final busy = [
      for (var i = 0; i < 12; i++)
        _event(
          i,
          DateTime(2026, 2, 10, 8 + i),
          DateTime(2026, 2, 10, 9 + i),
          title: 'Errand $i',
          location: 'Main St',
        ),
    ];
    final agenda = _agenda(CalendarDates.monthGrid(feb), busy);

    test('draws the month grid as a PDF', () async {
      final doc = buildCalendarPrintDocument(
        layout: CalendarPrintLayout.month,
        anchor: feb,
        days: agenda,
        owner: "Sam's calendar",
        format: PdfPageFormat.letter,
        eventColors: const [0xFF1E88E5, 0xFFE53935, 0xFF43A047],
      );
      expect(await _pages(doc), greaterThanOrEqualTo(1));
    });

    test('large print spills the busy day onto the page after', () async {
      Future<int> pages({required bool large}) => _pages(
        buildCalendarPrintDocument(
          layout: CalendarPrintLayout.month,
          anchor: feb,
          days: agenda,
          owner: "Everyone's calendar",
          format: PdfPageFormat.letter,
          largePrint: large,
        ),
      );
      expect(await pages(large: true), greaterThan(1));
      expect(
        await pages(large: true),
        greaterThanOrEqualTo(await pages(large: false)),
      );
    });

    test('draws a week as a list, empty days included', () async {
      final week = _agenda(CalendarDates.weekOf(DateTime(2026, 2, 10)), busy);
      final doc = buildCalendarPrintDocument(
        layout: CalendarPrintLayout.list,
        anchor: DateTime(2026, 2, 10),
        days: week,
        owner: 'My calendar',
        format: PdfPageFormat.a4,
        use24Hour: true,
      );
      expect(await _pages(doc), greaterThanOrEqualTo(1));
    });

    test('an empty month still prints a page', () async {
      final doc = buildCalendarPrintDocument(
        layout: CalendarPrintLayout.list,
        anchor: feb,
        days: calendarPrintDays(
          CalendarView.month,
          feb,
          _agenda(CalendarDates.monthGrid(feb), const []),
        ),
        owner: "Everyone's calendar",
        format: PdfPageFormat.letter,
      );
      expect(await _pages(doc), 1);
    });

    test(
      'includes holidays quietly in Month and List and omits them when empty',
      () async {
        final holiday = CalendarHolidayItem(
          date: DateTime(2026, 2, 16),
          title: "Presidents' Day",
          source: 'United States',
        );
        final planWithHoliday = planCalendarPrintMonth(
          anchor: feb,
          days: agenda,
          holidays: [holiday],
          perDay: 5,
        );
        final feb16 = planWithHoliday.weeks
            .expand((w) => w)
            .firstWhere((c) => c.day == DateTime(2026, 2, 16));
        expect(feb16.holidays, [holiday]);

        final monthWithBytes = await buildCalendarPrintDocument(
          layout: CalendarPrintLayout.month,
          anchor: feb,
          days: agenda,
          holidays: [holiday],
          owner: "Everyone's calendar",
          format: PdfPageFormat.letter,
        ).save();
        final monthWithoutBytes = await buildCalendarPrintDocument(
          layout: CalendarPrintLayout.month,
          anchor: feb,
          days: agenda,
          owner: "Everyone's calendar",
          format: PdfPageFormat.letter,
        ).save();
        expect(String.fromCharCodes(monthWithBytes.take(4)), '%PDF');
        expect(monthWithBytes, isNot(equals(monthWithoutBytes)));

        // Empty month List printout with holidays still renders cleanly and
        // differs from printing without holidays.
        final emptyMonthDays = calendarPrintDays(
          CalendarView.month,
          feb,
          _agenda(CalendarDates.monthGrid(feb), const []),
        );
        final listWithBytes = await buildCalendarPrintDocument(
          layout: CalendarPrintLayout.list,
          anchor: feb,
          days: emptyMonthDays,
          holidays: [holiday],
          owner: "Everyone's calendar",
          format: PdfPageFormat.letter,
        ).save();
        final listWithoutBytes = await buildCalendarPrintDocument(
          layout: CalendarPrintLayout.list,
          anchor: feb,
          days: emptyMonthDays,
          owner: "Everyone's calendar",
          format: PdfPageFormat.letter,
        ).save();
        expect(String.fromCharCodes(listWithBytes.take(4)), '%PDF');
        expect(listWithBytes, isNot(equals(listWithoutBytes)));
      },
    );
  });
}
