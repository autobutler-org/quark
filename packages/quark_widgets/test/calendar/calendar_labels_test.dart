import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The words and times every calendar surface shows.
void main() {
  final morning = DateTime(2026, 9, 29, 9);
  final afternoon = DateTime(2026, 9, 29, 16, 45);

  test('titles', () {
    expect(CalendarLabels.monthTitle(morning), 'September 2026');
    expect(CalendarLabels.monthTitleShort(morning), 'Sep 2026');
    expect(CalendarLabels.dayTitle(morning), 'Tuesday, September 29');
    expect(CalendarLabels.dayTitleShort(morning), 'Tue, Sep 29');
    expect(CalendarLabels.date(morning), 'Tue, Sep 29, 2026');
    expect(
      CalendarLabels.range(DateTime(2026, 9, 27), DateTime(2026, 10, 3)),
      'Sep 27 – Oct 3, 2026',
    );
    expect(
      CalendarLabels.range(
        DateTime(2026, 9, 6),
        DateTime(2026, 9, 12),
        short: true,
      ),
      'Sep 6 – 12',
    );
  });

  test('how far off a date is (#4860)', () {
    final today = DateTime(2026, 9, 29);
    String away(int days) =>
        CalendarLabels.distance(CalendarDates.addDays(today, days), today);
    expect(CalendarLabels.dayShort(morning), 'Tue Sep 29');
    expect(away(-2), 'today');
    expect(away(0), 'today');
    expect(away(1), 'tomorrow');
    expect(away(9), 'in 9 days');
    expect(away(21), 'in 3 weeks');
    expect(away(70), 'in 2 months');
    expect(away(365), 'in 1 year');
  });

  test('times in 12- and 24-hour form', () {
    expect(CalendarLabels.time(morning), '9:00 AM');
    expect(CalendarLabels.time(morning, compact: true), '9am');
    expect(CalendarLabels.time(afternoon, compact: true), '4:45pm');
    expect(CalendarLabels.time(DateTime(2026, 1, 1, 0, 5)), '12:05 AM');
    expect(CalendarLabels.time(afternoon, use24Hour: true), '16:45');
    expect(CalendarLabels.time(morning, use24Hour: true), '09:00');
    expect(CalendarLabels.hour(12), '12 PM');
    expect(CalendarLabels.hour(0), '12 AM');
    expect(CalendarLabels.hour(7, use24Hour: true), '07:00');
    expect(CalendarLabels.hour(12, compact: true), '12p');
    expect(CalendarLabels.hour(9, compact: true), '9a');
    expect(CalendarLabels.hour(7, use24Hour: true, compact: true), '07');
  });

  test('time ranges name AM or PM once when they share it', () {
    expect(
      CalendarLabels.timeRange(DateTime(2026, 9, 29, 16), afternoon),
      '4:00 – 4:45 PM',
    );
    expect(CalendarLabels.timeRange(morning, afternoon), '9:00 AM – 4:45 PM');
    expect(
      CalendarLabels.timeRange(
        DateTime(2026, 9, 29, 23),
        DateTime(2026, 9, 30, 1),
      ),
      '11:00 PM – Wed, Sep 30, 1:00 AM',
    );
  });

  test('repeat rules in plain words', () {
    expect(
      CalendarLabels.repeat(CalendarRepeat.none, morning),
      'Does not repeat',
    );
    expect(CalendarLabels.repeat(CalendarRepeat.daily, morning), 'Every day');
    expect(
      CalendarLabels.repeat(CalendarRepeat.daily, morning, interval: 3),
      'Every 3 days',
    );
    expect(
      CalendarLabels.repeat(CalendarRepeat.weekly, morning),
      'Every week on Tuesday',
    );
    expect(
      CalendarLabels.repeat(
        CalendarRepeat.weekly,
        morning,
        interval: 2,
        weekdays: const [DateTime.thursday, DateTime.tuesday],
      ),
      'Every 2 weeks on Tuesday and Thursday',
    );
    expect(
      CalendarLabels.repeat(
        CalendarRepeat.weekly,
        morning,
        weekdays: const [DateTime.monday, DateTime.wednesday, DateTime.friday],
      ),
      'Every week on Monday, Wednesday and Friday',
    );
    expect(
      CalendarLabels.repeat(CalendarRepeat.monthly, morning),
      'Every month on the 29th, skipping months without one',
    );
    expect(
      CalendarLabels.repeat(CalendarRepeat.monthly, DateTime(2026, 9, 2)),
      'Every month on the 2nd',
    );
    expect(
      CalendarLabels.repeat(
        CalendarRepeat.monthly,
        DateTime(2026, 9, 7),
        monthlyBy: CalendarMonthlyBy.weekday,
      ),
      'Every month on the first Monday',
    );
    expect(
      CalendarLabels.repeat(
        CalendarRepeat.monthly,
        DateTime(2026, 10, 30),
        monthlyBy: CalendarMonthlyBy.weekday,
      ),
      'Every month on the fifth Friday, skipping months without one',
    );
    expect(
      CalendarLabels.repeat(
        CalendarRepeat.monthly,
        DateTime(2026, 11, 27),
        interval: 2,
        monthlyBy: CalendarMonthlyBy.lastWeekday,
      ),
      'Every 2 months on the last Friday',
    );
    expect(
      CalendarLabels.repeat(CalendarRepeat.yearly, DateTime(2026, 3, 4)),
      'Every year on March 4',
    );
    expect(
      CalendarLabels.repeat(
        CalendarRepeat.yearly,
        DateTime(2024, 2, 29),
        interval: 2,
      ),
      'Every 2 years on February 29, or February 28 in non-leap years',
    );
    expect(
      CalendarLabels.repeat(CalendarRepeat.unknown, morning),
      "Repeats in a way this version can't show",
    );
    expect(
      CalendarLabels.repeatSummary(
        CalendarRepeat.weekly,
        morning,
        interval: 2,
        weekdays: const [DateTime.tuesday, DateTime.thursday],
        until: DateTime(2026, 10, 31),
      ),
      'Every 2 weeks on Tuesday and Thursday until Oct 31, 2026',
    );
    expect(CalendarLabels.repeatShort(CalendarRepeat.none), 'Does not repeat');
    expect(CalendarLabels.repeatShort(CalendarRepeat.yearly), 'Every year');
    expect(CalendarLabels.repeatUnit(CalendarRepeat.daily, 1), 'day');
    expect(CalendarLabels.repeatUnit(CalendarRepeat.daily, 3), 'days');
    expect(CalendarLabels.repeatUnit(CalendarRepeat.yearly, 2), 'years');
    expect(
      CalendarLabels.repeatMonthlyChoice(
        CalendarMonthlyBy.date,
        DateTime(2026, 9, 15),
      ),
      'on day 15',
    );
    expect(
      CalendarLabels.repeatMonthlyChoice(
        CalendarMonthlyBy.weekday,
        DateTime(2026, 9, 8),
      ),
      'on the second Tuesday',
    );
    expect(
      CalendarLabels.repeatMonthlyChoice(
        CalendarMonthlyBy.lastWeekday,
        DateTime(2026, 11, 27),
      ),
      'on the last Friday',
    );
    expect(
      CalendarLabels.repeatUntil(DateTime(2026, 10, 31)),
      'until Oct 31, 2026',
    );
    expect(
      CalendarLabels.repeatSentence(CalendarRepeat.none, morning),
      isEmpty,
    );
    expect(
      CalendarLabels.repeatSentence(CalendarRepeat.weekly, morning),
      'Every week on Tuesday.',
    );
    expect(
      CalendarLabels.repeatSentence(
        CalendarRepeat.weekly,
        morning,
        until: DateTime(2026, 10, 31),
      ),
      'Every week on Tuesday until Oct 31, 2026.',
    );
  });

  test('eventWhen words single-day, relative, all-day and multi-day spans '
      '(#4823)', () {
    final today = DateTime(2026, 12, 15);
    expect(
      CalendarLabels.eventWhen(
        DateTime(2026, 12, 16, 15),
        DateTime(2026, 12, 16, 16),
        allDay: false,
        today: today,
      ),
      'Tomorrow, Wed Dec 16 · 3:00 – 4:00 PM',
    );
    expect(
      CalendarLabels.eventWhen(
        DateTime(2026, 12, 16, 15),
        DateTime(2026, 12, 16, 16),
        allDay: false,
        today: today,
        use24Hour: true,
      ),
      'Tomorrow, Wed Dec 16 · 15:00 – 16:00',
    );
    expect(
      CalendarLabels.eventWhen(
        DateTime(2026, 12, 15, 9),
        DateTime(2026, 12, 15, 10, 30),
        allDay: false,
        today: today,
      ),
      'Today, Tue Dec 15 · 9:00 – 10:30 AM',
    );
    expect(
      CalendarLabels.eventWhen(
        DateTime(2026, 12, 14, 18),
        DateTime(2026, 12, 14, 19),
        allDay: false,
        today: today,
      ),
      'Yesterday, Mon Dec 14 · 6:00 – 7:00 PM',
    );
    expect(
      CalendarLabels.eventWhen(
        DateTime(2026, 12, 23, 14),
        DateTime(2026, 12, 23, 15),
        allDay: false,
        today: today,
      ),
      'Wednesday, December 23 · 2:00 – 3:00 PM',
    );
    expect(
      CalendarLabels.eventWhen(
        DateTime(2027, 1, 5, 10),
        DateTime(2027, 1, 5, 11),
        allDay: false,
        today: today,
      ),
      'Tue, Jan 5, 2027 · 10:00 – 11:00 AM',
    );
    expect(
      CalendarLabels.eventWhen(
        DateTime(2026, 12, 16),
        DateTime(2026, 12, 17),
        allDay: true,
        today: today,
      ),
      'Tomorrow, Wed Dec 16 · All day',
    );
    expect(
      CalendarLabels.eventWhen(
        DateTime(2026, 12, 20),
        DateTime(2026, 12, 24),
        allDay: true,
        today: today,
      ),
      'Dec 20 – 23 · All day',
    );
    expect(
      CalendarLabels.eventWhen(
        DateTime(2026, 12, 28),
        DateTime(2027, 1, 3),
        allDay: true,
        today: today,
      ),
      'Dec 28, 2026 – Jan 2, 2027 · All day',
    );
  });

  test('reminders', () {
    expect(CalendarLabels.reminder(0), 'At start');
    expect(CalendarLabels.reminder(15), '15 min before');
    expect(CalendarLabels.reminder(60), '1 hour before');
    expect(CalendarLabels.reminder(120), '2 hours before');
    expect(CalendarLabels.reminder(1440), '1 day before');
    expect(CalendarLabels.reminder(2880), '2 days before');
    expect(CalendarLabels.reminder(10080), '1 week before');
    expect(CalendarLabels.reminderChoice(30), '30 min');
    expect(CalendarLabels.reminderChoice(2880), '2 days');
    expect(CalendarLabels.reminderChoice(10080), '1 week');
  });

  test('all-day reminders fall at a clock time on a date', () {
    expect(CalendarLabels.reminder(900, allDay: true), 'Day before, 9 AM');
    expect(CalendarLabels.reminder(-540, allDay: true), 'On the day, 9 AM');
    expect(
      CalendarLabels.reminder(900, allDay: true, use24Hour: true),
      'Day before, 09:00',
    );
  });

  test('time until a start', () {
    expect(
      CalendarLabels.startsIn(const Duration(seconds: 20)),
      'Starting now',
    );
    expect(
      CalendarLabels.startsIn(const Duration(minutes: 20)),
      'Starts in 20 min',
    );
    expect(
      CalendarLabels.startsIn(const Duration(minutes: 65)),
      'Starts in 1 h 5 min',
    );
    expect(CalendarLabels.startsIn(const Duration(hours: 2)), 'Starts in 2 h');
  });

  test('when a followed calendar was last updated', () {
    final now = DateTime(2026, 10, 8, 15);
    expect(
      CalendarLabels.updated(now.subtract(const Duration(seconds: 30)), now),
      'Updated just now',
    );
    expect(
      CalendarLabels.updated(now.subtract(const Duration(minutes: 5)), now),
      'Updated 5 minutes ago',
    );
    expect(
      CalendarLabels.updated(now.subtract(const Duration(hours: 2)), now),
      'Updated 2 hours ago',
    );
    expect(
      CalendarLabels.updated(DateTime(2026, 10, 7, 9), now),
      'Updated yesterday',
    );
    expect(
      CalendarLabels.updated(DateTime(2026, 10, 5, 9), now),
      'Updated 3 days ago',
    );
    expect(
      CalendarLabels.updated(DateTime(2026, 9, 29, 9), now),
      'Updated Sep 29',
    );
  });

  test('since when a followed calendar has been failing', () {
    final now = DateTime(2026, 10, 8, 15); // a Thursday
    expect(
      CalendarLabels.unreachableSince(DateTime(2026, 10, 8, 14, 30), now),
      "Couldn't be reached since 2:30 PM",
    );
    expect(
      CalendarLabels.unreachableSince(DateTime(2026, 10, 7, 9), now),
      "Couldn't be reached since yesterday",
    );
    expect(
      CalendarLabels.unreachableSince(DateTime(2026, 10, 6, 9), now),
      "Couldn't be reached since Tuesday",
    );
    expect(
      CalendarLabels.unreachableSince(DateTime(2026, 9, 29, 9), now),
      "Couldn't be reached since Sep 29",
    );
    expect(CalendarLabels.unreachableSince(null, now), "Couldn't be reached");
  });

  test('birthday and anniversary titles and occurrence ages (#4820)', () {
    expect(
      CalendarLabels.occasionTitle(CalendarEventKind.birthday, '  Ada '),
      "Ada's birthday",
    );
    expect(
      CalendarLabels.occasionTitle(
        CalendarEventKind.anniversary,
        'Sam and Lee',
      ),
      "Sam and Lee's anniversary",
    );
    expect(CalendarLabels.occasionTitle(CalendarEventKind.birthday, '  '), '');
    expect(
      CalendarLabels.occasionName(CalendarEventKind.birthday, "Ada's birthday"),
      'Ada',
    );
    expect(
      CalendarLabels.occasionName(
        CalendarEventKind.anniversary,
        "Sam and Lee's anniversary",
      ),
      'Sam and Lee',
    );
    expect(
      CalendarLabels.occurrenceTitle(
        kind: CalendarEventKind.birthday,
        title: "Ada's birthday",
        seriesStartYear: 2018,
        occurrenceYear: 2026,
      ),
      'Ada turns 8',
    );
    expect(
      CalendarLabels.occurrenceTitle(
        kind: CalendarEventKind.anniversary,
        title: "Sam and Lee's anniversary",
        seriesStartYear: 1986,
        occurrenceYear: 2026,
      ),
      'Sam and Lee, 40 years',
    );
    expect(
      CalendarLabels.occurrenceTitle(
        kind: CalendarEventKind.anniversary,
        title: "Sam and Lee's anniversary",
        seriesStartYear: 2025,
        occurrenceYear: 2026,
      ),
      'Sam and Lee, 1 year',
    );
    // Omitted year (1604), starting year itself, and ordinary events keep the title.
    expect(
      CalendarLabels.occurrenceTitle(
        kind: CalendarEventKind.birthday,
        title: "Ada's birthday",
        seriesStartYear: CalendarEventKind.noYear,
        occurrenceYear: 2026,
      ),
      "Ada's birthday",
    );
    expect(
      CalendarLabels.occurrenceTitle(
        kind: CalendarEventKind.birthday,
        title: "Ada's birthday",
        seriesStartYear: 2026,
        occurrenceYear: 2026,
      ),
      "Ada's birthday",
    );
    expect(
      CalendarLabels.occurrenceTitle(
        kind: CalendarEventKind.event,
        title: "Ada's birthday",
        seriesStartYear: 2018,
        occurrenceYear: 2026,
      ),
      "Ada's birthday",
    );
  });

  test('eventSpan formats all-day, same-day timed, and multi-day events', () {
    expect(
      CalendarLabels.eventSpan(
        DateTime(2026, 9, 29),
        DateTime(2026, 9, 30),
        allDay: true,
      ),
      'Tue, Sep 29, 2026',
    );
    expect(
      CalendarLabels.eventSpan(
        DateTime(2026, 9, 29),
        DateTime(2026, 10, 2),
        allDay: true,
      ),
      'Tue, Sep 29, 2026 – Thu, Oct 1, 2026',
    );
    expect(
      CalendarLabels.eventSpan(
        DateTime(2026, 9, 29, 16),
        DateTime(2026, 9, 29, 16, 45),
      ),
      'Tue, Sep 29, 2026 · 4:00 – 4:45 PM',
    );
    expect(
      CalendarLabels.eventSpan(
        DateTime(2026, 9, 29, 16),
        DateTime(2026, 9, 29, 16, 45),
        use24Hour: true,
      ),
      'Tue, Sep 29, 2026 · 16:00 – 16:45',
    );
    expect(
      CalendarLabels.eventSpan(
        DateTime(2026, 9, 29, 22),
        DateTime(2026, 9, 30, 1),
      ),
      'Tue, Sep 29, 2026, 10:00 PM – Wed, Sep 30, 2026, 1:00 AM',
    );
  });

  test('deletedByWhen formats who deleted an event and when', () {
    final now = DateTime(2026, 10, 8, 15);
    expect(
      CalendarLabels.deletedByWhen(
        'sam',
        now.subtract(const Duration(seconds: 20)),
        now,
      ),
      'Deleted by sam · just now',
    );
    expect(
      CalendarLabels.deletedByWhen(
        'ada',
        now.subtract(const Duration(hours: 3)),
        now,
      ),
      'Deleted by ada · 3 hours ago',
    );
    expect(
      CalendarLabels.deletedByWhen('', DateTime(2026, 10, 7, 9), now),
      'Deleted yesterday',
    );
  });
}
