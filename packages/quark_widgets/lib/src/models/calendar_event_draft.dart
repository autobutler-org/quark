import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../calendar/calendar_dates.dart';
import '../calendar/calendar_labels.dart';
import '../calendar/calendar_reminders.dart';
import 'calendar_event_kind.dart';
import 'calendar_repeat.dart';

/// An event as `CalendarEventEditor` edits it: every field a person sets,
/// before it is saved.
///
/// Times are local. An all-day draft starts at midnight on its first date and
/// [end] is the midnight after its last, the same shape `CalendarEventItem`
/// has; [lastDate] is the inclusive date an editor shows. The `with…` methods
/// are the edits a form makes, each keeping the draft coherent: moving the
/// start keeps the length, and switching all day on or off rebuilds the times.
@immutable
class CalendarEventDraft {
  /// The maximum count for "Every N" repeats (#4814).
  static const int maxRepeatInterval = 99;

  /// Creates a draft from its fields.
  const CalendarEventDraft({
    required this.start,
    required this.end,
    this.title = '',
    this.allDay = false,
    this.repeat = CalendarRepeat.none,
    this.repeatInterval = 1,
    this.repeatWeekdays = const [],
    this.repeatMonthlyBy = CalendarMonthlyBy.date,
    this.repeatUntil,
    this.reminderMinutes,
    this.colorIndex,
    this.location = '',
    this.notes = '',
    this.people = const [],
    this.household = false,
    this.kind = CalendarEventKind.event,
    this.occasionYear = '',
    this.isPrivate = false,
  });

  /// A blank timed event from [start], an hour long, reminded
  /// [reminderMinutes] before it starts (none when null).
  factory CalendarEventDraft.at(DateTime start, {int? reminderMinutes}) =>
      CalendarEventDraft(
        start: start,
        end: start.add(const Duration(hours: 1)),
        reminderMinutes: reminderMinutes,
      );

  /// A blank all-day event on [day], reminded [reminderMinutes] before its
  /// midnight (none when null).
  factory CalendarEventDraft.allDayOn(DateTime day, {int? reminderMinutes}) {
    final date = CalendarDates.dateOnly(day);
    return CalendarEventDraft(
      start: date,
      end: CalendarDates.addDays(date, 1),
      allDay: true,
      reminderMinutes: reminderMinutes,
    );
  }

  /// When the event starts.
  final DateTime start;

  /// When it ends, exclusive.
  final DateTime end;

  /// What it is called; blank until typed.
  final String title;

  /// Whether it takes whole dates.
  final bool allDay;

  /// How it repeats.
  final CalendarRepeat repeat;

  /// How many periods (days, weeks, months or years) pass between repeats,
  /// 1 to [maxRepeatInterval] (#4814, #4815).
  final int repeatInterval;

  /// Chosen weekdays (`DateTime.monday`..`DateTime.sunday`) for a weekly
  /// repeat; empty repeats on [start]'s weekday.
  final List<int> repeatWeekdays;

  /// How a monthly repeat picks its day in each month.
  final CalendarMonthlyBy repeatMonthlyBy;

  /// The last date it repeats on, inclusive, or null to repeat forever. Read
  /// only while [repeat] is not none, so switching repeat off and on again
  /// keeps it.
  final DateTime? repeatUntil;

  /// Minutes before [start] its reminder is due, or null for none.
  final int? reminderMinutes;

  /// Which of `QuarkTokens.eventColors` someone gave it, or null for
  /// Automatic: the color of the people it is for (#4838). A new draft is
  /// Automatic.
  final int? colorIndex;

  /// Where it happens.
  final String location;

  /// Free text.
  final String notes;

  /// The usernames of the people it is for (#4835), in the order they were
  /// picked. Empty while [household] is set, and for an event that names
  /// nobody, which counts as its creator's.
  final List<String> people;

  /// Whether it is for the whole household, people who join later
  /// included, in place of any names.
  final bool household;

  /// Whether this is an ordinary event, a birthday or an anniversary (#4820).
  final CalendarEventKind kind;

  /// The text in the short form's "Year (optional)" field for a birthday or
  /// anniversary (#4820); empty when the year is omitted.
  final String occasionYear;

  /// Whether only the event's owner can see or change it (#4840).
  final bool isPrivate;

  /// Whether the draft is for the whole household or names anyone other than
  /// [me] (#4840). A private event cannot be for other people.
  bool namesOtherPeople(String? me) =>
      household || people.any((name) => me == null || me.isEmpty || name != me);

  /// The title stored on the Quark: `"[Name]'s birthday"` or
  /// `"[Name]'s anniversary"` for those kinds, or the trimmed title otherwise.
  String get savedTitle =>
      kind.isSpecial ? CalendarLabels.occasionTitle(kind, title) : title.trim();

  /// The four-digit starting year parsed from [occasionYear], or null when
  /// blank, ordinary, or outside
  /// `[CalendarEventKind.minYear, CalendarEventKind.maxYear]`.
  int? get parsedOccasionYear {
    if (!kind.isSpecial) return null;
    final trimmed = occasionYear.trim();
    if (trimmed.length != 4) return null;
    final year = int.tryParse(trimmed);
    if (year == null ||
        year < CalendarEventKind.minYear ||
        year > CalendarEventKind.maxYear) {
      return null;
    }
    return year;
  }

  /// Why [occasionYear] cannot be saved, or null when it is blank or valid.
  CalendarYearIssue? get yearIssue {
    if (!kind.isSpecial) return null;
    final trimmed = occasionYear.trim();
    if (trimmed.isEmpty) return null;
    final year = parsedOccasionYear;
    if (year == null) return CalendarYearIssue.invalid;
    if (start.month == DateTime.february &&
        start.day == 29 &&
        !CalendarDates.isLeapYear(year)) {
      return CalendarYearIssue.notLeapYear;
    }
    return null;
  }

  /// Whether [occasionYear] is blank or a valid year for [start]'s month and
  /// day. Always true for ordinary events.
  bool get hasValidYear => yearIssue == null;

  /// The local start stored on the Quark: for a birthday or anniversary, its
  /// month and day in the entered year or [CalendarEventKind.noYear] when left
  /// blank; for an ordinary event, [start].
  DateTime get savedStart {
    if (!kind.isSpecial) return start;
    final year = yearIssue == null
        ? (parsedOccasionYear ?? CalendarEventKind.noYear)
        : CalendarEventKind.noYear;
    return DateTime(year, start.month, start.day);
  }

  /// The local exclusive end stored on the Quark.
  DateTime get savedEnd =>
      kind.isSpecial ? CalendarDates.addDays(savedStart, 1) : end;

  /// The last date an all-day draft covers, or [end] for a timed one.
  DateTime get lastDate => allDay ? CalendarDates.addDays(end, -1) : end;

  /// Whether [end] falls after [start], the one rule a form checks before
  /// saving.
  bool get endsAfterStart => end.isAfter(start);

  /// Whether this event repeats in a way this build does not understand and
  /// therefore cannot edit safely.
  bool get hasUnknownRepeat => repeat == CalendarRepeat.unknown;

  /// Whether a repeating draft stops repeating on or after its first date,
  /// the other rule a form checks. True for a draft that does not repeat or
  /// repeats forever.
  bool get repeatEndsInTime =>
      repeat == CalendarRepeat.none ||
      repeat == CalendarRepeat.unknown ||
      repeatUntil == null ||
      !CalendarDates.dateOnly(
        repeatUntil!,
      ).isBefore(CalendarDates.dateOnly(start));

  /// [repeatUntil] while the draft repeats, else null: what is saved.
  DateTime? get savedRepeatUntil =>
      repeat == CalendarRepeat.none || repeat == CalendarRepeat.unknown
      ? null
      : repeatUntil;

  /// [repeatInterval] clamped to `1..maxRepeatInterval` while repeating,
  /// else 1: what is saved.
  int get savedRepeatInterval =>
      repeat == CalendarRepeat.none || repeat == CalendarRepeat.unknown
      ? 1
      : repeatInterval.clamp(1, maxRepeatInterval);

  /// Canonical Monday..Sunday weekdays for a weekly repeat, else empty:
  /// what is saved.
  List<int> get savedRepeatWeekdays => repeat == CalendarRepeat.weekly
      ? canonicalWeekdays(repeatWeekdays)
      : const [];

  /// [repeatMonthlyBy] for a monthly repeat, else [CalendarMonthlyBy.date]:
  /// what is saved.
  CalendarMonthlyBy get savedRepeatMonthlyBy => repeat == CalendarRepeat.monthly
      ? repeatMonthlyBy
      : CalendarMonthlyBy.date;

  /// Whether the repeat rule goes beyond the six quick choices (Does not
  /// repeat, Every day, Every week, Every 2 weeks, Every month, Every year).
  bool get isCustomRepeat {
    final n = savedRepeatInterval;
    switch (repeat) {
      case CalendarRepeat.none:
      case CalendarRepeat.unknown:
        return false;
      case CalendarRepeat.daily:
      case CalendarRepeat.yearly:
        return n != 1;
      case CalendarRepeat.weekly:
        final days = canonicalWeekdays(repeatWeekdays);
        final singleStart =
            days.isEmpty || (days.length == 1 && days.first == start.weekday);
        return (n != 1 && n != 2) || !singleStart;
      case CalendarRepeat.monthly:
        return n != 1 || repeatMonthlyBy != CalendarMonthlyBy.date;
    }
  }

  /// A copy with the given fields replaced. Pass [clearReminder] to turn the
  /// reminder off, [clearRepeatUntil] to repeat forever and [automaticColor]
  /// to leave the color to the event's people, since a null
  /// [reminderMinutes], [repeatUntil] or [colorIndex] means "keep".
  CalendarEventDraft copyWith({
    DateTime? start,
    DateTime? end,
    String? title,
    bool? allDay,
    CalendarRepeat? repeat,
    int? repeatInterval,
    List<int>? repeatWeekdays,
    CalendarMonthlyBy? repeatMonthlyBy,
    DateTime? repeatUntil,
    bool clearRepeatUntil = false,
    int? reminderMinutes,
    bool clearReminder = false,
    int? colorIndex,
    bool automaticColor = false,
    String? location,
    String? notes,
    List<String>? people,
    bool? household,
    CalendarEventKind? kind,
    String? occasionYear,
    bool? isPrivate,
  }) => CalendarEventDraft(
    start: start ?? this.start,
    end: end ?? this.end,
    title: title ?? this.title,
    allDay: allDay ?? this.allDay,
    repeat: repeat ?? this.repeat,
    repeatInterval: repeatInterval ?? this.repeatInterval,
    repeatWeekdays: repeatWeekdays ?? this.repeatWeekdays,
    repeatMonthlyBy: repeatMonthlyBy ?? this.repeatMonthlyBy,
    repeatUntil: clearRepeatUntil ? null : repeatUntil ?? this.repeatUntil,
    reminderMinutes: clearReminder
        ? null
        : reminderMinutes ?? this.reminderMinutes,
    colorIndex: automaticColor ? null : colorIndex ?? this.colorIndex,
    location: location ?? this.location,
    notes: notes ?? this.notes,
    people: people ?? this.people,
    household: household ?? this.household,
    kind: kind ?? this.kind,
    occasionYear: occasionYear ?? this.occasionYear,
    isPrivate: isPrivate ?? this.isPrivate,
  );

  /// Switches the draft between ordinary event, birthday and anniversary
  /// (#4820). Switching into a birthday or anniversary makes it an all-day
  /// yearly event with a 9 AM on-the-day reminder and an optional blank year.
  /// Switching back to an ordinary event uses [fallbackYear] (or the current
  /// year) so the sentinel year never leaks into an ordinary event.
  CalendarEventDraft withKind(CalendarEventKind next, {int? fallbackYear}) {
    if (next == kind) return this;
    if (next.isSpecial) {
      if (kind.isSpecial) return copyWith(kind: next);
      final date = DateTime(CalendarEventKind.noYear, start.month, start.day);
      return copyWith(
        kind: next,
        start: date,
        end: CalendarDates.addDays(date, 1),
        allDay: true,
        repeat: CalendarRepeat.yearly,
        repeatInterval: 1,
        repeatWeekdays: const [],
        repeatMonthlyBy: CalendarMonthlyBy.date,
        clearRepeatUntil: true,
        reminderMinutes: CalendarReminders.defaultOccasionMinutes,
        location: '',
        notes: '',
        occasionYear: '',
      );
    }
    final year = fallbackYear ?? DateTime.now().year;
    final day = math.min(
      start.day,
      CalendarDates.daysInMonth(year, start.month),
    );
    final moved = DateTime(year, start.month, day, 9);
    return copyWith(
      kind: CalendarEventKind.event,
      start: moved,
      end: moved.add(const Duration(hours: 1)),
      allDay: false,
      repeat: CalendarRepeat.none,
      repeatInterval: 1,
      repeatWeekdays: const [],
      repeatMonthlyBy: CalendarMonthlyBy.date,
      clearRepeatUntil: true,
      clearReminder: true,
      occasionYear: '',
    );
  }

  /// Sets the month and day of a birthday or anniversary draft (#4820),
  /// clamping [day] to the month's maximum (29 for February so leap birthdays
  /// are always selectable).
  CalendarEventDraft withOccasionMonthDay(int month, int day) {
    final maxDay = CalendarDates.daysInMonth(CalendarEventKind.noYear, month);
    final clampedDay = day.clamp(1, maxDay);
    final parsed = parsedOccasionYear;
    final year =
        parsed != null &&
            (month != DateTime.february ||
                clampedDay != 29 ||
                CalendarDates.isLeapYear(parsed))
        ? parsed
        : CalendarEventKind.noYear;
    final nextStart = DateTime(year, month, clampedDay);
    return copyWith(start: nextStart, end: CalendarDates.addDays(nextStart, 1));
  }

  /// Updates the raw text of the optional year field on a birthday or
  /// anniversary draft (#4820), keeping [start] on [CalendarEventKind.noYear]
  /// while blank or invalid so February 29 is never lost.
  CalendarEventDraft withOccasionYear(String text) {
    final next = copyWith(occasionYear: text);
    final targetYear = next.yearIssue == null
        ? (next.parsedOccasionYear ?? CalendarEventKind.noYear)
        : CalendarEventKind.noYear;
    final nextStart = DateTime(targetYear, start.month, start.day);
    return next.copyWith(
      start: nextStart,
      end: CalendarDates.addDays(nextStart, 1),
    );
  }

  /// Sets one of the quick repeat choices (clearing custom weekdays and
  /// positional monthly choices).
  CalendarEventDraft withRepeatPreset(
    CalendarRepeat repeat, {
    int interval = 1,
  }) => copyWith(
    repeat: repeat,
    repeatInterval: repeat == CalendarRepeat.none
        ? 1
        : interval.clamp(1, maxRepeatInterval),
    repeatWeekdays: const [],
    repeatMonthlyBy: CalendarMonthlyBy.date,
  );

  /// Switches the unit in a custom repeat (days, weeks, months, or years),
  /// keeping the count and clearing options that belong only to another unit.
  CalendarEventDraft withRepeatUnit(CalendarRepeat unit) => copyWith(
    repeat: unit,
    repeatInterval: repeatInterval.clamp(1, maxRepeatInterval),
    repeatWeekdays: unit == CalendarRepeat.weekly ? repeatWeekdays : const [],
    repeatMonthlyBy: unit == CalendarRepeat.monthly
        ? repeatMonthlyBy
        : CalendarMonthlyBy.date,
  );

  /// Sets how many periods pass between repeats, clamped to
  /// `1..maxRepeatInterval`.
  CalendarEventDraft withRepeatInterval(int interval) =>
      copyWith(repeatInterval: interval.clamp(1, maxRepeatInterval));

  /// Adds [weekday] to a weekly repeat's chosen days, or takes it off when
  /// already selected. The last selected day stays.
  CalendarEventDraft withRepeatWeekdayToggled(int weekday) {
    final current = canonicalWeekdays(repeatWeekdays);
    final active = current.isEmpty ? [start.weekday] : current;
    final next = active.contains(weekday)
        ? (active.length == 1
              ? active
              : [
                  for (final d in active)
                    if (d != weekday) d,
                ])
        : canonicalWeekdays([...active, weekday]);
    return copyWith(repeat: CalendarRepeat.weekly, repeatWeekdays: next);
  }

  /// Sets how a monthly repeat chooses its day in each month.
  CalendarEventDraft withRepeatMonthlyBy(CalendarMonthlyBy by) =>
      copyWith(repeat: CalendarRepeat.monthly, repeatMonthlyBy: by);

  /// Deduplicates and sorts [weekdays] in canonical Monday..Sunday order.
  static List<int> canonicalWeekdays(List<int> weekdays) {
    final seen = <int>{};
    for (final wd in weekdays) {
      if (wd >= DateTime.monday && wd <= DateTime.sunday) seen.add(wd);
    }
    return seen.toList()..sort();
  }

  /// Makes it the whole household's, in place of any names.
  CalendarEventDraft forEveryone() =>
      copyWith(household: true, people: const []);

  /// Adds [name] to the people it is for, or takes them off when already
  /// there. From the whole household it becomes [name]'s alone. The last
  /// name stays, so the event always says whose it is.
  CalendarEventDraft withPersonToggled(String name) {
    if (household) return copyWith(household: false, people: [name]);
    if (!people.contains(name)) return copyWith(people: [...people, name]);
    if (people.length == 1) return this;
    return copyWith(
      people: [
        for (final p in people)
          if (p != name) p,
      ],
    );
  }

  /// Switches all day on or off. On, the draft covers the dates its times
  /// touched; off, it becomes 9 to 10 AM on its first date. A reminder is
  /// cleared, since the two kinds count from different starts.
  CalendarEventDraft withAllDay(bool on) {
    if (on == allDay) return this;
    final first = CalendarDates.dateOnly(start);
    if (on) {
      final last = CalendarDates.dateOnly(
        end.isAfter(start)
            ? end.subtract(const Duration(microseconds: 1))
            : start,
      );
      return copyWith(
        allDay: true,
        start: first,
        end: CalendarDates.addDays(last, 1),
        clearReminder: true,
      );
    }
    final nine = DateTime(first.year, first.month, first.day, 9);
    return copyWith(
      allDay: false,
      start: nine,
      end: nine.add(const Duration(hours: 1)),
      clearReminder: true,
    );
  }

  /// Moves the start to [date], keeping its time of day and the event's
  /// length. If a monthly "last weekday" rule moves off the last occurrence of
  /// its weekday in the month, it becomes the matching ordinal weekday so the
  /// start stays part of the series.
  CalendarEventDraft withStartDate(DateTime date) {
    final moved = DateTime(
      date.year,
      date.month,
      date.day,
      start.hour,
      start.minute,
    );
    final monthlyBy =
        repeat == CalendarRepeat.monthly &&
            repeatMonthlyBy == CalendarMonthlyBy.lastWeekday &&
            !CalendarDates.isLastWeekdayOfMonth(moved)
        ? CalendarMonthlyBy.weekday
        : repeatMonthlyBy;
    if (allDay) {
      final days = _datesBetween(start, end);
      return copyWith(
        start: moved,
        end: CalendarDates.addDays(moved, days),
        repeatMonthlyBy: monthlyBy,
      );
    }
    return copyWith(
      start: moved,
      end: moved.add(end.difference(start)),
      repeatMonthlyBy: monthlyBy,
    );
  }

  /// Moves the start to [hour]:[minute] on its date, keeping the length.
  CalendarEventDraft withStartTime(int hour, int minute) {
    final moved = DateTime(start.year, start.month, start.day, hour, minute);
    return copyWith(start: moved, end: moved.add(end.difference(start)));
  }

  /// Moves the end to [date]: the inclusive last date of an all-day draft, or
  /// the date a timed draft ends on at its current time.
  CalendarEventDraft withEndDate(DateTime date) {
    if (allDay) {
      return copyWith(
        end: CalendarDates.addDays(CalendarDates.dateOnly(date), 1),
      );
    }
    return copyWith(
      end: DateTime(date.year, date.month, date.day, end.hour, end.minute),
    );
  }

  /// Moves the end to [hour]:[minute] on its date.
  CalendarEventDraft withEndTime(int hour, int minute) =>
      copyWith(end: DateTime(end.year, end.month, end.day, hour, minute));

  static int _datesBetween(DateTime a, DateTime b) {
    var days = 0;
    for (
      var d = CalendarDates.dateOnly(a);
      d.isBefore(CalendarDates.dateOnly(b));
      d = CalendarDates.addDays(d, 1)
    ) {
      days++;
    }
    return days;
  }

  @override
  bool operator ==(Object other) =>
      other is CalendarEventDraft &&
      other.start == start &&
      other.end == end &&
      other.title == title &&
      other.allDay == allDay &&
      other.repeat == repeat &&
      other.repeatInterval == repeatInterval &&
      listEquals(other.repeatWeekdays, repeatWeekdays) &&
      other.repeatMonthlyBy == repeatMonthlyBy &&
      other.repeatUntil == repeatUntil &&
      other.reminderMinutes == reminderMinutes &&
      other.colorIndex == colorIndex &&
      other.location == location &&
      other.notes == notes &&
      listEquals(other.people, people) &&
      other.household == household &&
      other.kind == kind &&
      other.occasionYear == occasionYear &&
      other.isPrivate == isPrivate;

  @override
  int get hashCode => Object.hash(
    start,
    end,
    title,
    allDay,
    repeat,
    repeatInterval,
    Object.hashAll(repeatWeekdays),
    repeatMonthlyBy,
    repeatUntil,
    reminderMinutes,
    colorIndex,
    location,
    notes,
    Object.hashAll(people),
    household,
    kind,
    occasionYear,
    isPrivate,
  );
}
