import 'dart:math' as math;

import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:quark/models/calendar_view.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The printed calendar (#4867): a pure function from the events the page
/// shows and the options the print dialog chose to a PDF document, so it is
/// tested without a printer.
///
/// [CalendarPrintLayout.month] is a landscape grid of [anchor]'s month, one
/// box per day with each event's time and title, weeks starting on
/// [firstWeekday]. A day with more events than its box holds lists the rest
/// beneath the grid rather than shrinking them. [CalendarPrintLayout.list]
/// is a portrait list by day of [days] in large type, with times, titles and
/// places. [largePrint] raises the type of both.
///
/// [days] is what the page has on show, already narrowed to the person
/// filter: the same list the List view draws, so nothing the app does not
/// show can print. Notes are never part of it. [owner] heads the page
/// ("Sam's calendar", from [calendarPrintOwner]). Times follow [use24Hour].
///
/// Black on white: each event is marked by a thin bar in its color, one of
/// [eventColors] (ARGB), or [householdEventColor] for an event for several
/// people or everyone (#4838), so the page reads from a black-and-white
/// printer. Read-only [holidays] (#4887) print quietly in smaller italic muted
/// type with a hairline rule and no solid color bar; passing an empty list
/// strips them completely, and holiday-only days never prevent "Nothing
/// planned." from showing when the household has no events.
/// [theme] carries the fonts; without one the PDF's built-in Helvetica draws
/// it, which tests use.
pw.Document buildCalendarPrintDocument({
  required CalendarPrintLayout layout,
  required DateTime anchor,
  required List<CalendarDayEvents> days,
  required String owner,
  required PdfPageFormat format,
  List<CalendarHolidayItem> holidays = const [],
  int firstWeekday = CalendarDates.defaultFirstWeekday,
  bool largePrint = false,
  bool use24Hour = false,
  List<int> eventColors = const [],
  int householdEventColor = 0xFF000000,
  pw.ThemeData? theme,
}) {
  final doc = pw.Document(
    title: '$owner, ${CalendarLabels.monthTitle(anchor)}',
    theme: theme,
  );
  final sizes = _Sizes(
    largePrint: largePrint,
    list: layout == CalendarPrintLayout.list,
  );
  final byHolidayDay = holidaysByDay(holidays);
  PdfColor color(int? index) => PdfColor.fromInt(
    index == null
        ? householdEventColor
        : index >= 0 && index < eventColors.length
        ? eventColors[index]
        : (eventColors.isEmpty ? 0xFF000000 : eventColors.first),
  );
  switch (layout) {
    case CalendarPrintLayout.month:
      final weeks =
          CalendarDates.monthGrid(anchor, firstWeekday: firstWeekday).length ~/
          7;
      final (:rowHeight, :perDay) = calendarPrintMonthRoom(
        format,
        weeks,
        largePrint: largePrint,
      );
      final plan = planCalendarPrintMonth(
        anchor: anchor,
        days: days,
        holidays: holidays,
        firstWeekday: firstWeekday,
        perDay: perDay,
      );
      doc.addPage(
        pw.MultiPage(
          pageFormat: _margined(format.landscape),
          build: (context) => [
            _heading(CalendarLabels.monthTitle(anchor), owner, sizes),
            _monthGrid(plan, rowHeight, sizes, use24Hour, color),
            if (plan.spill.isNotEmpty) ...[
              pw.SizedBox(height: sizes.gap * 2),
              pw.Text(
                'More events',
                style: pw.TextStyle(
                  fontSize: sizes.dayTitle,
                  fontWeight: pw.FontWeight.bold,
                ),
              ),
              for (final day in plan.spill)
                ..._listDay(day, const [], sizes, use24Hour, color),
            ],
          ],
        ),
      );
    case CalendarPrintLayout.list:
      final listed = days.length <= 7
          ? days
          : [
              for (final day in days)
                if (day.events.isNotEmpty) day,
            ];
      final listedKeys = {for (final day in listed) CalendarDates.key(day.day)};
      final extraHolidays = [
        for (final day in days)
          if (!listedKeys.contains(CalendarDates.key(day.day)))
            ...?byHolidayDay[CalendarDates.key(day.day)],
      ];
      final span = calendarPrintSpan(anchor, days);
      doc.addPage(
        pw.MultiPage(
          pageFormat: _margined(format.portrait),
          build: (context) => [
            _heading(span, owner, sizes),
            if (listed.isEmpty)
              pw.Text(
                'Nothing planned.',
                style: pw.TextStyle(fontSize: sizes.event),
              ),
            for (final day in listed)
              ..._listDay(
                day,
                byHolidayDay[CalendarDates.key(day.day)] ?? const [],
                sizes,
                use24Hour,
                color,
              ),
            if (extraHolidays.isNotEmpty) ...[
              pw.SizedBox(height: sizes.gap * 3),
              pw.Text(
                'Holidays',
                style: pw.TextStyle(
                  fontSize: sizes.dayTitle,
                  fontWeight: pw.FontWeight.bold,
                  color: PdfColors.grey700,
                ),
              ),
              pw.SizedBox(height: sizes.gap),
              for (final holiday in extraHolidays)
                _holidayLine(
                  '${CalendarLabels.dayShort(holiday.date)} · ${holiday.title}',
                  sizes,
                ),
            ],
          ],
        ),
      );
  }
  return doc;
}

/// How tall each of a printed month's [weeks] rows is on [format]'s paper
/// turned landscape, and how many event lines its boxes hold: fewer with
/// [largePrint], whose type is larger.
({double rowHeight, int perDay}) calendarPrintMonthRoom(
  PdfPageFormat format,
  int weeks, {
  bool largePrint = false,
}) {
  final sizes = _Sizes(largePrint: largePrint, list: false);
  final page = _margined(format.landscape);
  final rowHeight =
      ((page.availableHeight - sizes.headingHeight - sizes.weekdayHeight) /
              weeks)
          .floorToDouble() -
      1;
  return (rowHeight: rowHeight, perDay: sizes.linesIn(rowHeight));
}

/// The span a List printout of [days] covers, for its heading: "Tuesday,
/// February 10" for one day, "Feb 9 – 15, 2026" for a week, and [anchor]'s
/// month for anything longer.
String calendarPrintSpan(DateTime anchor, List<CalendarDayEvents> days) =>
    switch (days.length) {
      1 => CalendarLabels.dayTitle(days.first.day),
      > 1 && <= 7 => CalendarLabels.range(days.first.day, days.last.day),
      _ => CalendarLabels.monthTitle(anchor),
    };

/// Who a printed calendar belongs to, for its heading: "My calendar" with
/// [mine], "Sam's calendar" for [person], "Everyone's calendar" otherwise.
String calendarPrintOwner({bool mine = false, String? person}) {
  if (mine) return 'My calendar';
  if (person == null) return "Everyone's calendar";
  return person.endsWith('s') ? "$person' calendar" : "$person's calendar";
}

/// The days a List printout of [view] covers, out of the page's [agenda]:
/// for Month only the dates of [anchor]'s month, not the neighbors' dates
/// that pad its grid; for every other view all of them.
List<CalendarDayEvents> calendarPrintDays(
  CalendarView view,
  DateTime anchor,
  List<CalendarDayEvents> agenda,
) => view == CalendarView.month
    ? [
        for (final day in agenda)
          if (day.day.year == anchor.year && day.day.month == anchor.month) day,
      ]
    : agenda;

/// One box of the printed month grid.
class CalendarPrintCell {
  /// Creates the box for [day].
  const CalendarPrintCell({
    required this.day,
    required this.inMonth,
    required this.shown,
    required this.more,
    this.holidays = const [],
  });

  /// The date, at midnight.
  final DateTime day;

  /// Whether [day] is in the month printed, rather than padding its weeks.
  final bool inMonth;

  /// Read-only holidays drawn quietly at the top of the box (#4887).
  final List<CalendarHolidayItem> holidays;

  /// The events drawn in the box, in order.
  final List<CalendarEventItem> shown;

  /// How many more the day has, listed beneath the grid.
  final int more;
}

/// The printed month grid, worked out before it is drawn.
class CalendarPrintMonth {
  /// Creates the plan.
  const CalendarPrintMonth({required this.weeks, required this.spill});

  /// The grid's rows, seven boxes each.
  final List<List<CalendarPrintCell>> weeks;

  /// The busy days' events that did not fit their box, listed beneath.
  final List<CalendarDayEvents> spill;
}

/// Lays [anchor]'s month out in weeks starting on [firstWeekday], each box
/// holding up to [perDay] lines of [days]' events (plus quiet [holidays] when
/// included). A day with more keeps what fits and a line saying how many more
/// there are, and the rest go in [CalendarPrintMonth.spill]. Dates padding the
/// first and last week are drawn but left empty, as on screen they belong to
/// another month.
CalendarPrintMonth planCalendarPrintMonth({
  required DateTime anchor,
  required List<CalendarDayEvents> days,
  required int perDay,
  List<CalendarHolidayItem> holidays = const [],
  int firstWeekday = CalendarDates.defaultFirstWeekday,
}) {
  final byDay = {for (final d in days) CalendarDates.key(d.day): d.events};
  final byHolidayDay = holidaysByDay(holidays);
  final grid = CalendarDates.monthGrid(anchor, firstWeekday: firstWeekday);
  final room = math.max(perDay, 1);
  final spill = <CalendarDayEvents>[];
  final cells = <CalendarPrintCell>[];
  for (final day in grid) {
    final inMonth = day.month == anchor.month && day.year == anchor.year;
    final key = CalendarDates.key(day);
    final dayHolidays = inMonth
        ? byHolidayDay[key] ?? const <CalendarHolidayItem>[]
        : const <CalendarHolidayItem>[];
    final events = inMonth
        ? byDay[key] ?? const <CalendarEventItem>[]
        : const <CalendarEventItem>[];
    final shownHolidays = dayHolidays.length <= room
        ? dayHolidays
        : dayHolidays.sublist(0, room);
    final eventRoom = math.max(room - shownHolidays.length, 0);
    final fits = events.length <= eventRoom
        ? events.length
        : math.max(eventRoom - 1, 0);
    if (fits < events.length) {
      spill.add(CalendarDayEvents(day: day, events: events.sublist(fits)));
    }
    cells.add(
      CalendarPrintCell(
        day: day,
        inMonth: inMonth,
        holidays: shownHolidays,
        shown: events.sublist(0, fits),
        more: events.length - fits,
      ),
    );
  }
  return CalendarPrintMonth(
    weeks: [for (var i = 0; i < cells.length; i += 7) cells.sublist(i, i + 7)],
    spill: spill,
  );
}

/// When [item] runs on [day], in words: "All day", "9:00 – 10:00 AM",
/// "From 9:00 PM" on the day an overnight event starts, "Until 7:00 AM" on
/// the day it ends. [compact] is the short start a month box has room for.
String calendarPrintTime(
  CalendarEventItem item,
  DateTime day, {
  bool use24Hour = false,
  bool compact = false,
}) {
  final dates = item.dates;
  final starts = CalendarDates.isSameDay(item.start, day);
  final ends = CalendarDates.isSameDay(dates.last, day);
  String at(DateTime t) =>
      CalendarLabels.time(t, use24Hour: use24Hour, compact: compact);
  if (item.allDay || (!starts && !ends)) return compact ? '' : 'All day';
  if (starts && ends) {
    return compact
        ? at(item.start)
        : CalendarLabels.timeRange(item.start, item.end, use24Hour: use24Hour);
  }
  return starts
      ? (compact ? at(item.start) : 'From ${at(item.start)}')
      : 'Until ${at(item.end)}';
}

/// The type sizes and spacing of one printout, in points.
class _Sizes {
  _Sizes({required bool largePrint, required bool list})
    : event = list ? (largePrint ? 18 : 14) : (largePrint ? 12 : 8.5),
      dayTitle = list ? (largePrint ? 22 : 17) : (largePrint ? 14 : 10),
      title = largePrint ? 26 : 20,
      subtitle = largePrint ? 16 : 12;

  final double event;
  final double dayTitle;
  final double title;
  final double subtitle;

  double get gap => event * 0.4;
  double get line => event * 1.3;
  double get headingHeight => title * 1.3 + subtitle * 1.3 + gap * 3;
  double get weekdayHeight => dayTitle * 1.6;

  /// How many event lines fit a month box [height] points tall, under its
  /// date and padding.
  int linesIn(double height) =>
      ((height - dayTitle * 1.3 - gap * 2) / line).floor();
}

PdfPageFormat _margined(PdfPageFormat format) =>
    PdfPageFormat(format.width, format.height, marginAll: 36);

pw.Widget _heading(String title, String owner, _Sizes sizes) => pw.Padding(
  padding: pw.EdgeInsets.only(bottom: sizes.gap * 3),
  child: pw.Column(
    crossAxisAlignment: pw.CrossAxisAlignment.start,
    children: [
      pw.Text(
        title,
        style: pw.TextStyle(
          fontSize: sizes.title,
          fontWeight: pw.FontWeight.bold,
        ),
      ),
      pw.Text(owner, style: pw.TextStyle(fontSize: sizes.subtitle)),
    ],
  ),
);

/// A thin bar in the event's color beside [child].
pw.Widget _marked(PdfColor color, pw.Widget child, double gap) => pw.Container(
  padding: pw.EdgeInsets.only(left: gap),
  decoration: pw.BoxDecoration(
    border: pw.Border(left: pw.BorderSide(color: color, width: 2.5)),
  ),
  child: child,
);

/// A quiet muted italic line with a thin hairline rule (never a solid color
/// bar) for a read-only holiday on paper (#4887).
pw.Widget _holidayLine(String text, _Sizes sizes, {bool compact = false}) =>
    pw.Container(
      margin: pw.EdgeInsets.only(
        top: compact ? 1 : 0,
        bottom: compact ? 1 : sizes.gap,
      ),
      padding: pw.EdgeInsets.only(left: compact ? sizes.gap * 0.8 : sizes.gap),
      decoration: const pw.BoxDecoration(
        border: pw.Border(
          left: pw.BorderSide(color: PdfColors.grey500, width: 0.75),
        ),
      ),
      child: pw.Text(
        text,
        maxLines: 1,
        overflow: pw.TextOverflow.clip,
        style: pw.TextStyle(
          fontSize: sizes.event * 0.9,
          fontStyle: pw.FontStyle.italic,
          color: PdfColors.grey700,
        ),
      ),
    );

pw.Widget _monthGrid(
  CalendarPrintMonth plan,
  double rowHeight,
  _Sizes sizes,
  bool use24Hour,
  PdfColor Function(int?) color,
) {
  final first = plan.weeks.first.first.day;
  return pw.Table(
    border: pw.TableBorder.all(width: 0.5),
    children: [
      pw.TableRow(
        children: [
          for (var i = 0; i < 7; i++)
            pw.Container(
              height: sizes.weekdayHeight,
              alignment: pw.Alignment.center,
              child: pw.Text(
                CalendarLabels.weekday(CalendarDates.addDays(first, i).weekday),
                style: pw.TextStyle(
                  fontSize: sizes.dayTitle,
                  fontWeight: pw.FontWeight.bold,
                ),
              ),
            ),
        ],
      ),
      for (final week in plan.weeks)
        pw.TableRow(
          verticalAlignment: pw.TableCellVerticalAlignment.top,
          children: [
            for (final cell in week)
              pw.Container(
                height: rowHeight,
                padding: pw.EdgeInsets.all(sizes.gap),
                child: pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.start,
                  children: [
                    pw.Text(
                      '${cell.day.day}',
                      style: pw.TextStyle(
                        fontSize: sizes.dayTitle,
                        fontWeight: pw.FontWeight.bold,
                        color: cell.inMonth
                            ? PdfColors.black
                            : PdfColors.grey600,
                      ),
                    ),
                    for (final holiday in cell.holidays)
                      _holidayLine(holiday.title, sizes, compact: true),
                    for (final item in cell.shown)
                      pw.Padding(
                        padding: const pw.EdgeInsets.only(top: 1),
                        child: _marked(
                          color(item.colorIndex),
                          pw.RichText(
                            maxLines: 1,
                            overflow: pw.TextOverflow.clip,
                            text: pw.TextSpan(
                              style: pw.TextStyle(fontSize: sizes.event),
                              children: [
                                if (calendarPrintTime(
                                      item,
                                      cell.day,
                                      use24Hour: use24Hour,
                                      compact: true,
                                    )
                                    case final time when time.isNotEmpty)
                                  pw.TextSpan(
                                    text: '$time ',
                                    style: pw.TextStyle(
                                      fontWeight: pw.FontWeight.bold,
                                    ),
                                  ),
                                pw.TextSpan(text: _title(item)),
                              ],
                            ),
                          ),
                          sizes.gap,
                        ),
                      ),
                    if (cell.more > 0)
                      pw.Text(
                        '+${cell.more} more, listed below',
                        maxLines: 1,
                        style: pw.TextStyle(
                          fontSize: sizes.event,
                          fontStyle: pw.FontStyle.italic,
                        ),
                      ),
                  ],
                ),
              ),
          ],
        ),
    ],
  );
}

List<pw.Widget> _listDay(
  CalendarDayEvents day,
  List<CalendarHolidayItem> holidays,
  _Sizes sizes,
  bool use24Hour,
  PdfColor Function(int?) color,
) => [
  pw.Padding(
    padding: pw.EdgeInsets.only(top: sizes.gap * 3, bottom: sizes.gap),
    child: pw.Text(
      CalendarLabels.dayTitle(day.day),
      style: pw.TextStyle(
        fontSize: sizes.dayTitle,
        fontWeight: pw.FontWeight.bold,
      ),
    ),
  ),
  for (final holiday in holidays) _holidayLine(holiday.title, sizes),
  if (day.events.isEmpty)
    pw.Text(
      'Nothing planned',
      style: pw.TextStyle(fontSize: sizes.event, color: PdfColors.grey700),
    ),
  for (final item in day.events)
    pw.Padding(
      padding: pw.EdgeInsets.only(bottom: sizes.gap),
      child: _marked(
        color(item.colorIndex),
        pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: [
            pw.RichText(
              text: pw.TextSpan(
                style: pw.TextStyle(fontSize: sizes.event),
                children: [
                  pw.TextSpan(
                    text:
                        '${calendarPrintTime(item, day.day, use24Hour: use24Hour)}   ',
                  ),
                  pw.TextSpan(
                    text: _title(item),
                    style: pw.TextStyle(fontWeight: pw.FontWeight.bold),
                  ),
                ],
              ),
            ),
            if (item.location.isNotEmpty)
              pw.Text(
                item.location,
                style: pw.TextStyle(fontSize: sizes.event * 0.85),
              ),
          ],
        ),
        sizes.gap * 2,
      ),
    ),
];

String _title(CalendarEventItem item) =>
    item.title.isEmpty ? '(No title)' : item.title;
