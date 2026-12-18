import 'package:quark/models/calendar_event.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Expands stored events into the occurrences that touch [from, to), in local
/// time, sorted by start (#2491, #4815).
///
/// The Quark stores a repeating event once; this is where its repeat schedule
/// turns into dates. Every occurrence keeps the first one's wall-clock time, so
/// a weekly 9 AM event is at 9 AM on both sides of a daylight saving change
/// rather than drifting an hour. Daily, weekly, monthly and yearly step by
/// `repeatInterval` (default 1); weekly uses `repeatWeekdays` (Monday-based
/// weeks) or the start's weekday; monthly keeps the day of the month (skipping
/// months without it) or a weekday position (`repeatMonthlyBy`); yearly repeats
/// on the same month and day with February 29 falling on February 28 in
/// non-leap years; and a series with a last date stops after it, on the
/// viewer's calendar (#2524). An event with [CalendarRepeat.unknown] is shown
/// at its first date alone so it is never silently dropped.
///
/// Each occurrence carries whose the event is (#4835), for the avatars on
/// its row; pass [showPeople] false when there is nobody to tell apart.
List<CalendarEventItem> expandOccurrences(
  Iterable<CalendarEvent> events,
  DateTime from,
  DateTime to, {
  bool showPeople = true,
}) {
  final items = <CalendarEventItem>[];
  for (final event in events) {
    final repeats =
        event.repeat != CalendarRepeat.none &&
        event.repeat != CalendarRepeat.unknown;
    final last = repeats ? event.localRepeatUntil : null;
    final stop = last == null ? to : CalendarDates.addDays(last, 1);
    for (final start in _occurrenceStarts(
      event,
      from,
      stop.isBefore(to) ? stop : to,
    )) {
      if (_excluded(event, start)) continue;
      final end = _endFor(event, start);
      if (!end.isAfter(from) || !start.isBefore(to)) continue;
      items.add(
        CalendarEventItem(
          eventId: event.id,
          title: CalendarLabels.occurrenceTitle(
            kind: event.kind,
            title: event.title,
            seriesStartYear: event.localStart.year,
            occurrenceYear: start.year,
          ),
          start: start,
          end: end,
          allDay: event.allDay,
          colorIndex: event.colorIndex,
          location: event.location,
          repeat: event.repeat,
          repeatInterval: event.repeatInterval,
          repeatWeekdays: event.repeatWeekdays,
          repeatMonthlyBy: event.repeatMonthlyBy,
          repeatUntil: last,
          // A followed calendar's reminders are not the household's.
          reminderMinutes: event.readOnly ? null : event.reminderMinutes,
          readOnly: event.readOnly,
          people: showPeople ? event.whose : const [],
          household: event.household,
          kind: event.kind,
          isPrivate: event.isPrivate,
        ),
      );
    }
  }
  items.sort((a, b) {
    final byStart = a.start.compareTo(b.start);
    return byStart != 0 ? byStart : a.eventId.compareTo(b.eventId);
  });
  return items;
}

/// Whether [start] is one the series was told to skip (#3215).
///
/// A timed start matches an excluded instant to the second. An all-day start
/// matches the calendar date the excluded midnight UTC stands for.
bool _excluded(CalendarEvent event, DateTime start) {
  if (event.excludedStarts.isEmpty) return false;
  if (event.allDay) {
    for (final skipped in event.excludedStarts) {
      if (skipped.year == start.year &&
          skipped.month == start.month &&
          skipped.day == start.day) {
        return true;
      }
    }
    return false;
  }
  final at = _second(start.toUtc());
  for (final skipped in event.excludedStarts) {
    if (_second(skipped.toUtc()) == at) return true;
  }
  return false;
}

/// [time] with anything finer than a second dropped, in UTC.
DateTime _second(DateTime time) => DateTime.utc(
  time.year,
  time.month,
  time.day,
  time.hour,
  time.minute,
  time.second,
);

/// The most occurrences one event yields for one range, a guard against a
/// range far wider than any view asks for.
const int _maxOccurrences = 1000;

/// The occurrence of [event] starting at [start] ends the same length later:
/// the same number of dates for an all-day event, the same duration for a
/// timed one.
DateTime _endFor(CalendarEvent event, DateTime start) {
  final first = event.localStart;
  final last = event.localEnd;
  if (event.allDay) {
    return CalendarDates.addDays(start, _daysBetween(first, last));
  }
  return start.add(last.difference(first));
}

/// Every occurrence start of [event] that could overlap [from, to): starting
/// before [to], and late enough that its length reaches [from].
Iterable<DateTime> _occurrenceStarts(
  CalendarEvent event,
  DateTime from,
  DateTime to,
) sync* {
  final first = event.localStart;
  if (event.repeat == CalendarRepeat.none ||
      event.repeat == CalendarRepeat.unknown) {
    yield first;
    return;
  }

  final interval = event.repeatInterval < 1 ? 1 : event.repeatInterval;
  // Skip whole steps that end before [from]: an occurrence can reach back at
  // most its own length, in dates.
  final spanDays = _daysBetween(first, event.localEnd) + 1;
  final behind = _daysBetween(first, from) - spanDays;

  switch (event.repeat) {
    case CalendarRepeat.none:
    case CalendarRepeat.unknown:
      return;
    case CalendarRepeat.daily:
      var k = behind > 0 ? behind ~/ interval : 0;
      for (var n = 0; n < _maxOccurrences; n++, k++) {
        final start = CalendarDates.addDays(first, k * interval);
        if (!start.isBefore(to)) return;
        yield start;
      }
    case CalendarRepeat.weekly:
      final chosen = CalendarEventDraft.canonicalWeekdays(event.repeatWeekdays);
      final weekdays = chosen.isEmpty ? [first.weekday] : chosen;
      final firstOffset = first.weekday - 1;
      final weekBehind = behind + firstOffset;
      var w = weekBehind > 0 ? weekBehind ~/ (interval * 7) : 0;
      var emitted = 0;
      for (; emitted < _maxOccurrences; w++) {
        for (final wd in weekdays) {
          final delta = w * interval * 7 + ((wd - 1) - firstOffset);
          if (delta < 0) continue;
          final start = CalendarDates.addDays(first, delta);
          if (!start.isBefore(to)) return;
          yield start;
          emitted++;
          if (emitted >= _maxOccurrences) return;
        }
      }
    case CalendarRepeat.monthly:
      final earliest = CalendarDates.addDays(from, -spanDays);
      final months =
          (earliest.year - first.year) * 12 + (earliest.month - first.month);
      var k = months > 1 ? (months - 1) ~/ interval : 0;
      for (var n = 0; n < _maxOccurrences; n++, k++) {
        final targetMonth = DateTime(first.year, first.month + k * interval, 1);
        final ty = targetMonth.year;
        final tm = targetMonth.month;
        final td = _monthlyDay(first, ty, tm, event.repeatMonthlyBy);
        if (td == null) {
          if (!targetMonth.isBefore(to)) return;
          continue;
        }
        final start = DateTime(
          ty,
          tm,
          td,
          first.hour,
          first.minute,
          first.second,
        );
        if (!start.isBefore(to)) return;
        yield start;
      }
    case CalendarRepeat.yearly:
      final earliest = CalendarDates.addDays(from, -spanDays);
      final years = earliest.year - first.year;
      var k = years > 1 ? (years - 1) ~/ interval : 0;
      for (var n = 0; n < _maxOccurrences; n++, k++) {
        final ty = first.year + k * interval;
        final tm = first.month;
        final dim = CalendarDates.daysInMonth(ty, tm);
        final td = first.day < dim ? first.day : dim;
        final start = DateTime(
          ty,
          tm,
          td,
          first.hour,
          first.minute,
          first.second,
        );
        if (!start.isBefore(to)) return;
        yield start;
      }
  }
}

/// The day of month ([year], [month]) for a monthly series starting on [first],
/// or null when that month has no matching day.
int? _monthlyDay(DateTime first, int year, int month, CalendarMonthlyBy by) {
  final dim = CalendarDates.daysInMonth(year, month);
  switch (by) {
    case CalendarMonthlyBy.date:
      return first.day > dim ? null : first.day;
    case CalendarMonthlyBy.weekday:
      final nth = CalendarDates.weekdayOccurrenceInMonth(first);
      final firstWD = DateTime(year, month, 1).weekday;
      final td = 1 + (first.weekday - firstWD + 7) % 7 + (nth - 1) * 7;
      return td > dim ? null : td;
    case CalendarMonthlyBy.lastWeekday:
      final lastWD = DateTime(year, month, dim).weekday;
      return dim - (lastWD - first.weekday + 7) % 7;
  }
}

/// Whole dates from [a]'s date to [b]'s, negative when [b] is earlier.
/// Counted on UTC dates so a daylight saving day is still one date.
int _daysBetween(DateTime a, DateTime b) => DateTime.utc(
  b.year,
  b.month,
  b.day,
).difference(DateTime.utc(a.year, a.month, a.day)).inDays;
