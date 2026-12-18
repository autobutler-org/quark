import '../models/calendar_event_kind.dart';
import '../models/calendar_repeat.dart';
import 'calendar_dates.dart';
import 'calendar_reminders.dart';

/// The English words and times the calendar widgets and their pages show.
///
/// One place for them so a title, a chip and a reminder all spell a time the
/// same way, and so localizing the calendar later means changing this file.
/// Times follow [use24Hour], which a widget reads from
/// `MediaQuery.alwaysUse24HourFormatOf`.
abstract final class CalendarLabels {
  static const List<String> _months = [
    'January',
    'February',
    'March',
    'April',
    'May',
    'June',
    'July',
    'August',
    'September',
    'October',
    'November',
    'December',
  ];

  static const List<String> _weekdays = [
    'Monday',
    'Tuesday',
    'Wednesday',
    'Thursday',
    'Friday',
    'Saturday',
    'Sunday',
  ];

  /// The month's full name, January for 1.
  static String month(int month) => _months[month - 1];

  /// The month's three-letter name, Jan for 1.
  static String monthShort(int month) => _months[month - 1].substring(0, 3);

  /// The weekday's full name, Monday for `DateTime.monday`.
  static String weekday(int weekday) => _weekdays[weekday - 1];

  /// The weekday's three-letter name, Mon for `DateTime.monday`.
  static String weekdayShort(int weekday) =>
      _weekdays[weekday - 1].substring(0, 3);

  /// The weekday's initial, M for `DateTime.monday`.
  static String weekdayNarrow(int weekday) =>
      _weekdays[weekday - 1].substring(0, 1);

  /// "September 2026".
  static String monthTitle(DateTime d) => '${month(d.month)} ${d.year}';

  /// "Sep 2026".
  static String monthTitleShort(DateTime d) =>
      '${monthShort(d.month)} ${d.year}';

  /// "Tuesday, September 29".
  static String dayTitle(DateTime d) =>
      '${weekday(d.weekday)}, ${month(d.month)} ${d.day}';

  /// "Tue, Sep 29".
  static String dayTitleShort(DateTime d) =>
      '${weekdayShort(d.weekday)}, ${monthShort(d.month)} ${d.day}';

  /// "Tue Sep 29", for a date inside a sentence.
  static String dayShort(DateTime d) =>
      '${weekdayShort(d.weekday)} ${monthShort(d.month)} ${d.day}';

  /// How far [day] is from [today], in the largest unit that reads well:
  /// "today", "tomorrow", "in 5 days", "in 3 weeks", "in 4 months",
  /// "in 1 year". A date before [today] is "today".
  static String distance(DateTime day, DateTime today) {
    final days = DateTime.utc(
      day.year,
      day.month,
      day.day,
    ).difference(DateTime.utc(today.year, today.month, today.day)).inDays;
    String count(int n, String unit) => 'in $n $unit${n == 1 ? '' : 's'}';
    if (days <= 0) return 'today';
    if (days == 1) return 'tomorrow';
    if (days < 14) return count(days, 'day');
    if (days < 60) return count((days / 7).round(), 'week');
    if (days < 365) return count((days / 30.44).round(), 'month');
    return count(days ~/ 365, 'year');
  }

  /// "Tue, Sep 29, 2026", for a date field.
  static String date(DateTime d) => '${dayTitleShort(d)}, ${d.year}';

  /// The span of a week or any run of dates: "Sep 27 – Oct 3, 2026", or with
  /// [short] "Sep 27 – Oct 3". A run within one month reads "Sep 6 – 12".
  static String range(DateTime first, DateTime last, {bool short = false}) {
    final start = '${monthShort(first.month)} ${first.day}';
    final end = first.month == last.month && first.year == last.year
        ? '${last.day}'
        : '${monthShort(last.month)} ${last.day}';
    return short ? '$start – $end' : '$start – $end, ${last.year}';
  }

  /// A time of day: "9:00 AM", "21:00" with [use24Hour], or with [compact]
  /// "9am" and "12:30pm", the form a month chip has room for.
  static String time(
    DateTime t, {
    bool use24Hour = false,
    bool compact = false,
  }) {
    final minutes = t.minute.toString().padLeft(2, '0');
    if (use24Hour) {
      return compact
          ? '${t.hour}:$minutes'
          : '${t.hour.toString().padLeft(2, '0')}:$minutes';
    }
    final hour = t.hour % 12 == 0 ? 12 : t.hour % 12;
    final meridiem = t.hour < 12 ? 'AM' : 'PM';
    if (compact) {
      final clock = t.minute == 0 ? '$hour' : '$hour:$minutes';
      return '$clock${meridiem.toLowerCase()}';
    }
    return '$hour:$minutes $meridiem';
  }

  /// An hour line's label: "9 AM", "12 PM", or "09:00" with [use24Hour].
  /// [compact] is the three characters a phone week's gutter has room for:
  /// "9a", "12p", or "09".
  static String hour(int hour, {bool use24Hour = false, bool compact = false}) {
    if (use24Hour) {
      final padded = hour.toString().padLeft(2, '0');
      return compact ? padded : '$padded:00';
    }
    final h = hour % 12 == 0 ? 12 : hour % 12;
    return compact
        ? '$h${hour < 12 ? 'a' : 'p'}'
        : '$h ${hour < 12 ? 'AM' : 'PM'}';
  }

  /// "4:00 – 4:45 PM", naming AM or PM once when both ends share it, and the
  /// end's date too when it falls on a later day.
  static String timeRange(
    DateTime start,
    DateTime end, {
    bool use24Hour = false,
  }) {
    final endText = time(end, use24Hour: use24Hour);
    final endLabel = CalendarDates.isSameDay(start, end)
        ? endText
        : '${dayTitleShort(end)}, $endText';
    if (!use24Hour &&
        CalendarDates.isSameDay(start, end) &&
        (start.hour < 12) == (end.hour < 12)) {
      final startText = time(start);
      return '${startText.substring(0, startText.length - 3)} – $endLabel';
    }
    return '${time(start, use24Hour: use24Hour)} – $endLabel';
  }

  /// A repeat rule in plain words, from the first occurrence [start]:
  /// "Every week on Tuesday", "Every 2 weeks on Tuesday and Thursday",
  /// "Every month on the first Monday", "Every year on March 4".
  static String repeat(
    CalendarRepeat repeat,
    DateTime start, {
    int interval = 1,
    List<int> weekdays = const [],
    CalendarMonthlyBy monthlyBy = CalendarMonthlyBy.date,
  }) {
    final n = interval < 1 ? 1 : interval;
    switch (repeat) {
      case CalendarRepeat.none:
        return 'Does not repeat';
      case CalendarRepeat.unknown:
        return "Repeats in a way this version can't show";
      case CalendarRepeat.daily:
        return n == 1 ? 'Every day' : 'Every $n days';
      case CalendarRepeat.weekly:
        final days = _canonicalWeekdays(weekdays);
        final names = [
          for (final wd in days.isEmpty ? [start.weekday] : days) weekday(wd),
        ];
        final prefix = n == 1 ? 'Every week' : 'Every $n weeks';
        return '$prefix on ${_joinWithAnd(names)}';
      case CalendarRepeat.monthly:
        final prefix = n == 1 ? 'Every month' : 'Every $n months';
        return switch (monthlyBy) {
          CalendarMonthlyBy.date =>
            '$prefix on the ${_ordinal(start.day)}'
                '${start.day > 28 ? ', skipping months without one' : ''}',
          CalendarMonthlyBy.weekday => _monthlyWeekdaySentence(prefix, start),
          CalendarMonthlyBy.lastWeekday =>
            '$prefix on the last ${weekday(start.weekday)}',
        };
      case CalendarRepeat.yearly:
        final prefix = n == 1 ? 'Every year' : 'Every $n years';
        final leap = start.month == DateTime.february && start.day == 29
            ? ', or February 28 in non-leap years'
            : '';
        return '$prefix on ${month(start.month)} ${start.day}$leap';
    }
  }

  /// The full repeat rule in plain words, with its last date when it has one:
  /// "Every 2 weeks on Tuesday and Thursday until Oct 31, 2026".
  static String repeatSummary(
    CalendarRepeat repeat,
    DateTime start, {
    int interval = 1,
    List<int> weekdays = const [],
    CalendarMonthlyBy monthlyBy = CalendarMonthlyBy.date,
    DateTime? until,
  }) {
    final base = CalendarLabels.repeat(
      repeat,
      start,
      interval: interval,
      weekdays: weekdays,
      monthlyBy: monthlyBy,
    );
    if (repeat == CalendarRepeat.none ||
        repeat == CalendarRepeat.unknown ||
        until == null) {
      return base;
    }
    return '$base ${repeatUntil(until)}';
  }

  /// A repeat preset and its optional end date as a sentence, as the event
  /// form and details view write it: "Every week on Thursday." or "Every week
  /// on Thursday until Oct 31, 2026.", or empty when [repeat] is none.
  static String repeatSentence(
    CalendarRepeat repeat,
    DateTime start, {
    int interval = 1,
    List<int> weekdays = const [],
    CalendarMonthlyBy monthlyBy = CalendarMonthlyBy.date,
    DateTime? until,
  }) => repeat == CalendarRepeat.none
      ? ''
      : '${repeatSummary(repeat, start, interval: interval, weekdays: weekdays, monthlyBy: monthlyBy, until: until)}.';

  /// When an event takes place, in plain words relative to [today] (#4823):
  /// "Tomorrow, Tue Dec 16 · 3:00 – 4:00 PM" for a timed event,
  /// "Today, Mon Dec 15 · All day" for a single-day all-day event, and
  /// "Dec 20 – 23 · All day" for a multi-day all-day event.
  static String eventWhen(
    DateTime start,
    DateTime end, {
    required bool allDay,
    required DateTime today,
    bool use24Hour = false,
  }) {
    if (allDay) {
      final first = CalendarDates.dateOnly(start);
      final last = CalendarDates.dateOnly(
        end.isAfter(start)
            ? end.subtract(const Duration(microseconds: 1))
            : start,
      );
      if (CalendarDates.isSameDay(first, last)) {
        return '${_relativeDay(first, today)} · All day';
      }
      if (first.year == last.year) {
        final span = range(first, last, short: first.year == today.year);
        return '$span · All day';
      }
      return '${monthShort(first.month)} ${first.day}, ${first.year} – '
          '${monthShort(last.month)} ${last.day}, ${last.year} · All day';
    }
    return '${_relativeDay(start, today)} · '
        '${timeRange(start, end, use24Hour: use24Hour)}';
  }

  static String _relativeDay(DateTime day, DateTime today) {
    final delta = _daysBetween(today, day);
    if (delta == 0) return 'Today, ${dayShort(day)}';
    if (delta == 1) return 'Tomorrow, ${dayShort(day)}';
    if (delta == -1) return 'Yesterday, ${dayShort(day)}';
    if (day.year == today.year) return dayTitle(day);
    return date(day);
  }

  /// The last date a series repeats on: "until Oct 31, 2026".
  static String repeatUntil(DateTime last) =>
      'until ${monthShort(last.month)} ${last.day}, ${last.year}';

  /// A repeat cadence's plain-English choice label: "Does not repeat",
  /// "Every day", "Every week", "Every month", "Every year".
  static String repeatShort(CalendarRepeat repeat) => switch (repeat) {
    CalendarRepeat.none => 'Does not repeat',
    CalendarRepeat.daily => 'Every day',
    CalendarRepeat.weekly => 'Every week',
    CalendarRepeat.monthly => 'Every month',
    CalendarRepeat.yearly => 'Every year',
    CalendarRepeat.unknown => 'Repeats',
  };

  /// The unit noun for "Every [n] [unit]": "day"/"days", "week"/"weeks",
  /// "month"/"months", "year"/"years".
  static String repeatUnit(CalendarRepeat repeat, int count) {
    final singular = count == 1;
    return switch (repeat) {
      CalendarRepeat.daily => singular ? 'day' : 'days',
      CalendarRepeat.weekly => singular ? 'week' : 'weeks',
      CalendarRepeat.monthly => singular ? 'month' : 'months',
      CalendarRepeat.yearly => singular ? 'year' : 'years',
      CalendarRepeat.none || CalendarRepeat.unknown => '',
    };
  }

  /// The monthly repeat choice label for [by] on [start]: "on day 15",
  /// "on the second Tuesday", or "on the last Friday".
  static String repeatMonthlyChoice(
    CalendarMonthlyBy by,
    DateTime start,
  ) => switch (by) {
    CalendarMonthlyBy.date => 'on day ${start.day}',
    CalendarMonthlyBy.weekday =>
      'on the ${_ordinalWord(CalendarDates.weekdayOccurrenceInMonth(start))} '
          '${weekday(start.weekday)}',
    CalendarMonthlyBy.lastWeekday => 'on the last ${weekday(start.weekday)}',
  };

  /// When a reminder fires, relative to its event: "15 min before",
  /// "1 hour before", "1 day before", "1 week before", "At start". An all-day
  /// event counts back from its midnight, so it reads as a day and a clock
  /// time: "Day before, 9 AM".
  static String reminder(
    int minutes, {
    bool allDay = false,
    bool use24Hour = false,
  }) {
    if (allDay) {
      final daysBefore = CalendarReminders.allDayDaysBefore(minutes);
      final clock = CalendarReminders.allDayMinuteOfDay(minutes);
      final fires = DateTime(2000, 1, 1, clock ~/ 60, clock % 60);
      final at = !use24Hour && fires.minute == 0
          ? hour(fires.hour)
          : time(fires, use24Hour: use24Hour);
      return switch (daysBefore) {
        <= 0 => 'On the day, $at',
        1 => 'Day before, $at',
        _ => '$daysBefore days before, $at',
      };
    }
    if (minutes == 0) return 'At start';
    return '${reminderChoice(minutes)} before';
  }

  /// A timed reminder as a chip reads it, without "before": "At start",
  /// "15 min", "1 hour", "1 day", "1 week", "2 days".
  static String reminderChoice(int minutes) {
    if (minutes == 0) return 'At start';
    if (minutes % (7 * 24 * 60) == 0) {
      final weeks = minutes ~/ (7 * 24 * 60);
      return weeks == 1 ? '1 week' : '$weeks weeks';
    }
    if (minutes % (24 * 60) == 0) {
      final days = minutes ~/ (24 * 60);
      return days == 1 ? '1 day' : '$days days';
    }
    if (minutes % 60 == 0) {
      final hours = minutes ~/ 60;
      return hours == 1 ? '1 hour' : '$hours hours';
    }
    return '$minutes min';
  }

  /// How long until an event starts, for a due reminder: "Starts in 20 min",
  /// "Starts in 1 h 5 min", or "Starting now" once it is under a minute.
  static String startsIn(Duration d) {
    final minutes = d.inMinutes;
    if (minutes < 1) return 'Starting now';
    if (minutes < 60) return 'Starts in $minutes min';
    final hours = minutes ~/ 60;
    final rest = minutes % 60;
    return rest == 0 ? 'Starts in $hours h' : 'Starts in $hours h $rest min';
  }

  /// When an event was, in plain words (#4828): "Tue, Sep 29, 2026" for a
  /// single all-day date, "Tue, Sep 29, 2026 – Thu, Oct 1, 2026" for a
  /// multi-day all-day event, "Tue, Sep 29, 2026 · 4:00 – 4:45 PM" for a
  /// same-day timed event, or both dates and times across days.
  static String eventSpan(
    DateTime start,
    DateTime end, {
    bool allDay = false,
    bool use24Hour = false,
  }) {
    if (allDay) {
      final last = CalendarDates.addDays(end, -1);
      if (!last.isAfter(start) || CalendarDates.isSameDay(start, last)) {
        return date(start);
      }
      return '${date(start)} – ${date(last)}';
    }
    if (CalendarDates.isSameDay(start, end)) {
      return '${date(start)} · ${timeRange(start, end, use24Hour: use24Hour)}';
    }
    return '${date(start)}, ${time(start, use24Hour: use24Hour)} – '
        '${date(end)}, ${time(end, use24Hour: use24Hour)}';
  }

  /// Who deleted an event and when, said from [now] (#4828):
  /// "Deleted by bob · 2 hours ago", or "Deleted 2 hours ago" when [deletedBy]
  /// is empty.
  static String deletedByWhen(
    String deletedBy,
    DateTime deletedAt,
    DateTime now,
  ) {
    final who = deletedBy.trim();
    final when = _ago(deletedAt, now);
    return who.isEmpty ? 'Deleted $when' : 'Deleted by $who · $when';
  }

  /// When a followed calendar was last read, said from [now] (#4885):
  /// "Updated just now", "Updated 5 minutes ago", "Updated 2 hours ago",
  /// "Updated yesterday", "Updated 3 days ago", then "Updated Sep 29".
  static String updated(DateTime at, DateTime now) =>
      'Updated ${_ago(at, now)}';

  /// How long ago [at] was from [now]: "just now", "5 minutes ago",
  /// "2 hours ago", "yesterday", "3 days ago", then "Sep 29".
  static String _ago(DateTime at, DateTime now) {
    final ago = now.difference(at);
    if (ago.inMinutes < 1) return 'just now';
    if (ago.inMinutes < 60) {
      return ago.inMinutes == 1
          ? '1 minute ago'
          : '${ago.inMinutes} minutes ago';
    }
    if (ago.inHours < 24) {
      return ago.inHours == 1 ? '1 hour ago' : '${ago.inHours} hours ago';
    }
    final days = _daysBetween(at, now);
    if (days <= 1) return 'yesterday';
    if (days < 7) return '$days days ago';
    return '${monthShort(at.month)} ${at.day}';
  }

  /// How long a followed calendar has failed to load, said from [now]
  /// (#4885): "Couldn't be reached since 2:30 PM" the same day, "since
  /// yesterday", "since Tuesday" within the week, then "since Sep 29".
  /// [since] is its last good read; null, when it never had one, says
  /// "Couldn't be reached".
  static String unreachableSince(
    DateTime? since,
    DateTime now, {
    bool use24Hour = false,
  }) {
    if (since == null) return "Couldn't be reached";
    final days = _daysBetween(since, now);
    final when = switch (days) {
      <= 0 => time(since, use24Hour: use24Hour),
      1 => 'yesterday',
      < 7 => weekday(since.weekday),
      _ => '${monthShort(since.month)} ${since.day}',
    };
    return "Couldn't be reached since $when";
  }

  /// Calendar dates from [from]'s to [to]'s, rounded so a daylight saving
  /// change between them does not drop a day.
  static int _daysBetween(DateTime from, DateTime to) =>
      (CalendarDates.dateOnly(
                to,
              ).difference(CalendarDates.dateOnly(from)).inHours /
              24)
          .round();

  /// The stored title for a birthday or anniversary made from [name] (#4820):
  /// `"[Name]'s birthday"` or `"[Name]'s anniversary"`, or empty when [name] is
  /// blank. An ordinary event keeps its trimmed title.
  static String occasionTitle(CalendarEventKind kind, String name) {
    final trimmed = name.trim();
    if (trimmed.isEmpty) return '';
    return switch (kind) {
      CalendarEventKind.event => trimmed,
      CalendarEventKind.birthday => "$trimmed's birthday",
      CalendarEventKind.anniversary => "$trimmed's anniversary",
    };
  }

  /// Extracts the person or couple name from a stored birthday or anniversary
  /// title (`"[Name]'s birthday"` / `"[Name]'s anniversary"`) (#4820).
  static String occasionName(CalendarEventKind kind, String title) {
    final trimmed = title.trim();
    final noun = switch (kind) {
      CalendarEventKind.event => '',
      CalendarEventKind.birthday => 'birthday',
      CalendarEventKind.anniversary => 'anniversary',
    };
    if (noun.isEmpty) return trimmed;
    final lower = trimmed.toLowerCase();
    for (final suffix in [
      "'s $noun",
      '\u2019s $noun',
      "' $noun",
      '\u2019 $noun',
    ]) {
      if (lower.endsWith(suffix)) {
        return trimmed.substring(0, trimmed.length - suffix.length).trim();
      }
    }
    return trimmed;
  }

  /// The display title for an occurrence of a calendar event in
  /// [occurrenceYear], given its [kind], stored [title] and [seriesStartYear]
  /// (#4820).
  ///
  /// When [kind] is birthday or anniversary, [seriesStartYear] is known (not
  /// [CalendarEventKind.noYear]), and `occurrenceYear - seriesStartYear` is
  /// positive, returns `"[Name] turns [age]"` or `"[Name], [count] year(s)"`.
  /// Otherwise returns [title] unchanged.
  static String occurrenceTitle({
    required CalendarEventKind kind,
    required String title,
    required int seriesStartYear,
    required int occurrenceYear,
  }) {
    if (!kind.isSpecial || seriesStartYear == CalendarEventKind.noYear) {
      return title;
    }
    final count = occurrenceYear - seriesStartYear;
    if (count <= 0) return title;
    final name = occasionName(kind, title);
    if (name.isEmpty) return title;
    return switch (kind) {
      CalendarEventKind.event => title,
      CalendarEventKind.birthday => '$name turns $count',
      CalendarEventKind.anniversary =>
        count == 1 ? '$name, 1 year' : '$name, $count years',
    };
  }

  /// Whom an event is for, in words (#4835): "For everyone" for the
  /// [household], "For Ada", "For Ada and Sam" or "For Ada, Sam and Lee",
  /// or empty when it names nobody.
  static String forPeople(List<String> people, {bool household = false}) {
    if (household) return 'For everyone';
    return switch (people) {
      [] => '',
      [final one] => 'For $one',
      [...final rest, final last] => 'For ${rest.join(', ')} and $last',
    };
  }

  static String _monthlyWeekdaySentence(String prefix, DateTime start) {
    final nth = CalendarDates.weekdayOccurrenceInMonth(start);
    final skip = nth == 5 ? ', skipping months without one' : '';
    return '$prefix on the ${_ordinalWord(nth)} ${weekday(start.weekday)}$skip';
  }

  static List<int> _canonicalWeekdays(List<int> weekdays) {
    final seen = <int>{};
    for (final wd in weekdays) {
      if (wd >= DateTime.monday && wd <= DateTime.sunday) seen.add(wd);
    }
    return seen.toList()..sort();
  }

  static String _joinWithAnd(List<String> items) => switch (items) {
    [] => '',
    [final one] => one,
    [...final rest, final last] => '${rest.join(', ')} and $last',
  };

  static String _ordinalWord(int n) => switch (n) {
    1 => 'first',
    2 => 'second',
    3 => 'third',
    4 => 'fourth',
    5 => 'fifth',
    _ => _ordinal(n),
  };

  static String _ordinal(int n) {
    if (n >= 11 && n <= 13) return '${n}th';
    return switch (n % 10) {
      1 => '${n}st',
      2 => '${n}nd',
      3 => '${n}rd',
      _ => '${n}th',
    };
  }
}
