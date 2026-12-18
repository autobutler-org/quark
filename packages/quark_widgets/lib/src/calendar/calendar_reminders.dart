import '../models/calendar_event_item.dart';
import 'calendar_dates.dart';
import 'calendar_labels.dart';

/// When a reminder is due, who it goes to, and how a due one is worded:
/// shared by the Upcoming list, the reminder bar, the page that decides which
/// bar to show, and the event form's reminder row.
abstract final class CalendarReminders {
  /// The time of day an all-day reminder falls at until a person picks
  /// another, in minutes past midnight: 9 AM.
  static const int defaultAllDayMinuteOfDay = 9 * 60;

  /// The default reminder for a new birthday or anniversary (#4820): 9 AM on
  /// the day itself (`-540`).
  static const int defaultOccasionMinutes = -defaultAllDayMinuteOfDay;

  /// The least and most reminder minutes an all-day event may store, the
  /// bounds the Quark enforces: 11:59 PM on the day itself, back to the
  /// midnight a week before.
  static const int minAllDayMinutes = -(_minutesPerDay - 1);

  /// See [minAllDayMinutes].
  static const int maxAllDayMinutes = 7 * _minutesPerDay;

  static const int _minutesPerDay = 24 * 60;

  /// The reminder minutes of an all-day event reminded [daysBefore] dates
  /// before it starts (0 is the day itself) at [minuteOfDay] minutes past
  /// midnight. An all-day reminder counts back from the event's midnight, so
  /// the day before at 9 AM is 900 and the day itself at 9 AM is -540.
  static int allDayMinutes({
    required int daysBefore,
    required int minuteOfDay,
  }) => daysBefore * _minutesPerDay - minuteOfDay;

  /// How many dates before an all-day event its reminder of [minutes] falls
  /// on: 0 for the day itself, 1 for the day before.
  static int allDayDaysBefore(int minutes) => (minutes / _minutesPerDay).ceil();

  /// The time of day an all-day reminder of [minutes] falls at, in minutes
  /// past midnight. With [allDayDaysBefore] it undoes [allDayMinutes].
  static int allDayMinuteOfDay(int minutes) =>
      allDayDaysBefore(minutes) * _minutesPerDay - minutes;

  /// Whether [item]'s reminder is due at [now]: its time has come, and the
  /// event is still ahead. A timed event is ahead until it starts. An all-day
  /// one is ahead until its last date ends, so a reminder at 9 AM on the day
  /// itself counts.
  static bool isDue(CalendarEventItem item, DateTime now) {
    final at = item.reminderAt;
    if (at == null || now.isBefore(at)) return false;
    return now.isBefore(item.allDay ? item.end : item.start);
  }

  /// Whether [account] is reminded of an event (#4857): one that is for it,
  /// and with [everyone], the account's choice to be reminded of everyone's
  /// events, every one.
  ///
  /// An event is for an account when it is the whole [household]'s, when
  /// [people] names it, or, naming nobody, when [owner] (who added it) is
  /// that account. One that names nobody and that nobody added, such as a
  /// followed calendar's, is everyone's. The person who adds an event for
  /// someone else is not reminded of it otherwise. One reminder time is
  /// shared by everyone it reminds.
  ///
  /// The Quark's copy of this rule is `Event.Reminds` in
  /// `internal/calendar`, which the notifications bell and the photo frame
  /// follow.
  static bool reminds({
    required String account,
    required List<String> people,
    required bool household,
    String owner = '',
    bool everyone = false,
    bool isPrivate = false,
  }) {
    if (isPrivate) return owner.isNotEmpty && owner == account;
    if (everyone || household) return true;
    if (people.isNotEmpty) return people.contains(account);
    return owner.isEmpty || owner == account;
  }

  /// The line the event form shows under a reminder when it goes to someone
  /// other than [me], the person editing: "Sam will be reminded.", "Ada, Sam
  /// and you will be reminded.", or "Everyone will be reminded." when it
  /// reminds each of [accounts], the household. Null when it reminds only
  /// [me], or when [accounts] holds fewer than two, since there is nobody
  /// else. [people] and [household] are who the event is for, as [reminds]
  /// reads them; a person's choice to be reminded of everyone's events is
  /// theirs, so it is not counted.
  static String? remindedLine({
    required List<String> accounts,
    required List<String> people,
    required bool household,
    String? me,
    bool isPrivate = false,
  }) {
    if (isPrivate || accounts.length < 2) return null;
    final reminded = [
      for (final account in accounts)
        if (reminds(account: account, people: people, household: household))
          account,
    ];
    if (reminded.length == accounts.length) return 'Everyone will be reminded.';
    final others = [
      for (final name in reminded)
        if (name != me) name,
    ];
    if (others.isEmpty) return null;
    final names = [...others, if (reminded.contains(me)) 'you'];
    final who = names.length == 1
        ? names.single
        : '${names.sublist(0, names.length - 1).join(', ')} and ${names.last}';
    return '$who will be reminded.';
  }

  /// A due reminder in a few words: "Starts in 20 min" for a timed event;
  /// "Today", "Tomorrow" or the date for an all-day one.
  static String dueLabel(CalendarEventItem item, DateTime now) {
    if (!item.allDay) {
      return CalendarLabels.startsIn(item.start.difference(now));
    }
    final today = CalendarDates.dateOnly(now);
    if (!item.start.isAfter(today)) return 'Today';
    if (CalendarDates.isSameDay(item.start, CalendarDates.addDays(today, 1))) {
      return 'Tomorrow';
    }
    return CalendarLabels.dayTitleShort(item.start);
  }
}
