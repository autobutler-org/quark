import 'package:flutter/foundation.dart';

import '../calendar/calendar_dates.dart';
import 'calendar_event_kind.dart';
import 'calendar_repeat.dart';

/// One occurrence of a calendar event, as the calendar widgets draw it.
///
/// A repeating event reaches the widgets as one item per occurrence, already
/// expanded by the caller, all sharing [eventId]. Times are local wall-clock
/// times. An all-day item starts at midnight on its first date and [end] is
/// the midnight after its last, so a one-day event spans exactly one date.
@immutable
class CalendarEventItem {
  /// Creates an occurrence of event [eventId].
  const CalendarEventItem({
    required this.eventId,
    required this.title,
    required this.start,
    required this.end,
    this.allDay = false,
    this.colorIndex = 0,
    this.location = '',
    this.repeat = CalendarRepeat.none,
    this.repeatInterval = 1,
    this.repeatWeekdays = const [],
    this.repeatMonthlyBy = CalendarMonthlyBy.date,
    this.repeatUntil,
    this.reminderMinutes,
    this.readOnly = false,
    this.people = const [],
    this.household = false,
    this.kind = CalendarEventKind.event,
    this.isPrivate = false,
  });

  /// The stored event this is an occurrence of.
  final int eventId;

  /// What the event is called.
  final String title;

  /// When this occurrence starts.
  final DateTime start;

  /// When it ends, exclusive.
  final DateTime end;

  /// Whether it takes whole dates rather than a time of day.
  final bool allDay;

  /// Which of `QuarkTokens.eventColors` it is drawn in, or null for the
  /// household's `QuarkTokens.householdEventColor` (#4838).
  final int? colorIndex;

  /// Where it happens; empty when not given.
  final String location;

  /// How the event repeats.
  final CalendarRepeat repeat;

  /// How many periods pass between repeats, 1 to 99 (#4814, #4815).
  final int repeatInterval;

  /// Chosen weekdays (`DateTime.monday`..`DateTime.sunday`) for a weekly
  /// repeat; empty means the start date's weekday.
  final List<int> repeatWeekdays;

  /// How a monthly repeat picks its day in each month.
  final CalendarMonthlyBy repeatMonthlyBy;

  /// The last date the event repeats on, inclusive, or null when it repeats
  /// forever or not at all.
  final DateTime? repeatUntil;

  /// How many minutes before [start] its reminder is due, or null for none.
  /// Negative for an all-day event whose reminder falls on its own day.
  final int? reminderMinutes;

  /// Whether it belongs to a calendar someone else keeps, a followed one
  /// (#4885): the timeline neither drags it nor moves it from the keyboard.
  final bool readOnly;

  /// The usernames of the people it is for (#4835), which the calendar
  /// shows as avatars. The caller puts the creator here for an event that
  /// names nobody, and leaves it empty while [household] is set or when there
  /// is nobody to tell apart.
  final List<String> people;

  /// Whether it is for the whole household. Its rows show no avatars, and
  /// their spoken label says it is for everyone.
  final bool household;

  /// Whether this occurrence belongs to an ordinary event, a birthday or an
  /// anniversary (#4820).
  final CalendarEventKind kind;

  /// Whether only its owner can see this event (#4840). Every calendar view
  /// marks a private event with a lock icon.
  final bool isPrivate;

  /// Unique for this occurrence: the event id and the date it starts on, for
  /// example `7_2026-09-29`. Every calendar widget builds its keys from it.
  String get key => '${eventId}_${CalendarDates.key(start)}';

  /// A copy running from [start] to [end], everything else kept: where a drag
  /// on the timeline would put this occurrence.
  CalendarEventItem rescheduled(DateTime start, DateTime end) =>
      CalendarEventItem(
        eventId: eventId,
        title: title,
        start: start,
        end: end,
        allDay: allDay,
        colorIndex: colorIndex,
        location: location,
        repeat: repeat,
        repeatInterval: repeatInterval,
        repeatWeekdays: repeatWeekdays,
        repeatMonthlyBy: repeatMonthlyBy,
        repeatUntil: repeatUntil,
        reminderMinutes: reminderMinutes,
        readOnly: readOnly,
        people: people,
        household: household,
        kind: kind,
        isPrivate: isPrivate,
      );

  /// When this occurrence's reminder is due, or null without one.
  DateTime? get reminderAt => reminderMinutes == null
      ? null
      : start.subtract(Duration(minutes: reminderMinutes!));

  /// Every local date this occurrence covers, in order.
  List<DateTime> get dates {
    final first = CalendarDates.dateOnly(start);
    // The last instant it covers is just before its exclusive end.
    final last = CalendarDates.dateOnly(
      end.isAfter(start) ? end.subtract(const Duration(microseconds: 1)) : end,
    );
    return [
      for (
        var day = first;
        !day.isAfter(last);
        day = CalendarDates.addDays(day, 1)
      )
        day,
    ];
  }

  @override
  bool operator ==(Object other) =>
      other is CalendarEventItem &&
      other.eventId == eventId &&
      other.title == title &&
      other.start == start &&
      other.end == end &&
      other.allDay == allDay &&
      other.colorIndex == colorIndex &&
      other.location == location &&
      other.repeat == repeat &&
      other.repeatInterval == repeatInterval &&
      listEquals(other.repeatWeekdays, repeatWeekdays) &&
      other.repeatMonthlyBy == repeatMonthlyBy &&
      other.repeatUntil == repeatUntil &&
      other.reminderMinutes == reminderMinutes &&
      other.readOnly == readOnly &&
      listEquals(other.people, people) &&
      other.household == household &&
      other.kind == kind &&
      other.isPrivate == isPrivate;

  @override
  int get hashCode => Object.hash(
    eventId,
    title,
    start,
    end,
    allDay,
    colorIndex,
    location,
    repeat,
    repeatInterval,
    Object.hashAll(repeatWeekdays),
    repeatMonthlyBy,
    repeatUntil,
    reminderMinutes,
    readOnly,
    Object.hashAll(people),
    household,
    kind,
    isPrivate,
  );
}
