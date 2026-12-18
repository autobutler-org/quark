import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The edits the event form makes, each keeping the draft coherent.
void main() {
  final vet = CalendarEventDraft(
    title: 'Vet',
    start: DateTime(2026, 9, 29, 16),
    end: DateTime(2026, 9, 29, 16, 45),
    reminderMinutes: 30,
  );

  test('a new timed draft is an hour long', () {
    final draft = CalendarEventDraft.at(DateTime(2026, 9, 17, 16));
    expect(draft.end, DateTime(2026, 9, 17, 17));
    expect(draft.allDay, isFalse);
  });

  test('a new all-day draft covers its one date', () {
    final draft = CalendarEventDraft.allDayOn(DateTime(2026, 9, 17, 13, 20));
    expect(draft.start, DateTime(2026, 9, 17));
    expect(draft.end, DateTime(2026, 9, 18));
    expect(draft.lastDate, DateTime(2026, 9, 17));
  });

  test('a new draft starts with the reminder it is given, or none', () {
    expect(
      CalendarEventDraft.at(DateTime(2026, 9, 17, 16)).reminderMinutes,
      isNull,
    );
    expect(
      CalendarEventDraft.at(
        DateTime(2026, 9, 17, 16),
        reminderMinutes: 60,
      ).reminderMinutes,
      60,
    );
    expect(
      CalendarEventDraft.allDayOn(
        DateTime(2026, 9, 17),
        reminderMinutes: -540,
      ).reminderMinutes,
      -540,
    );
  });

  test('moving the start date keeps the time and the length', () {
    final moved = vet.withStartDate(DateTime(2026, 10, 2));
    expect(moved.start, DateTime(2026, 10, 2, 16));
    expect(moved.end, DateTime(2026, 10, 2, 16, 45));
  });

  test('moving an all-day start keeps its number of dates', () {
    final weekend = CalendarEventDraft(
      start: DateTime(2026, 9, 26),
      end: DateTime(2026, 9, 28),
      allDay: true,
    );
    final moved = weekend.withStartDate(DateTime(2026, 10, 10));
    expect(moved.start, DateTime(2026, 10, 10));
    expect(moved.end, DateTime(2026, 10, 12));
  });

  test('moving the start time keeps the length', () {
    final moved = vet.withStartTime(9, 30);
    expect(moved.start, DateTime(2026, 9, 29, 9, 30));
    expect(moved.end, DateTime(2026, 9, 29, 10, 15));
  });

  test('the end date of an all-day draft is its last, inclusive date', () {
    final draft = CalendarEventDraft.allDayOn(DateTime(2026, 9, 26));
    final longer = draft.withEndDate(DateTime(2026, 9, 27));
    expect(longer.end, DateTime(2026, 9, 28));
    expect(longer.lastDate, DateTime(2026, 9, 27));
  });

  test('an end before the start is kept for the form to flag', () {
    final backwards = vet.withEndTime(15, 0);
    expect(backwards.end, DateTime(2026, 9, 29, 15));
    expect(backwards.endsAfterStart, isFalse);
  });

  test('switching all day on covers the dates and clears the reminder', () {
    final allDay = vet.withAllDay(true);
    expect(allDay.allDay, isTrue);
    expect(allDay.start, DateTime(2026, 9, 29));
    expect(allDay.end, DateTime(2026, 9, 30));
    expect(allDay.reminderMinutes, isNull);
  });

  test('switching all day off gives 9 to 10 on its first date', () {
    final timed = CalendarEventDraft.allDayOn(
      DateTime(2026, 9, 26),
    ).withAllDay(false);
    expect(timed.start, DateTime(2026, 9, 26, 9));
    expect(timed.end, DateTime(2026, 9, 26, 10));
    expect(vet.withAllDay(false), vet);
  });

  test('copyWith keeps a reminder unless told to clear it', () {
    expect(vet.copyWith(title: 'Vet visit').reminderMinutes, 30);
    expect(vet.copyWith(clearReminder: true).reminderMinutes, isNull);
    expect(vet.copyWith(reminderMinutes: 5).reminderMinutes, 5);
  });

  test('an end to the repeat is kept for the form to flag', () {
    final weekly = vet.copyWith(
      repeat: CalendarRepeat.weekly,
      repeatUntil: DateTime(2026, 10, 31),
    );
    expect(weekly.repeatEndsInTime, isTrue);
    expect(weekly.savedRepeatUntil, DateTime(2026, 10, 31));
    // Its first day is enough: one occurrence.
    expect(
      weekly.copyWith(repeatUntil: DateTime(2026, 9, 29)).repeatEndsInTime,
      isTrue,
    );
    final early = weekly.copyWith(repeatUntil: DateTime(2026, 9, 28));
    expect(early.repeatEndsInTime, isFalse);
    expect(early, isNot(weekly));
    // A draft that no longer repeats keeps the date, saves none, and breaks
    // no rule.
    final once = early.copyWith(repeat: CalendarRepeat.none);
    expect(once.repeatUntil, DateTime(2026, 9, 28));
    expect(once.savedRepeatUntil, isNull);
    expect(once.repeatEndsInTime, isTrue);
    expect(weekly.copyWith(clearRepeatUntil: true).repeatUntil, isNull);
    expect(weekly.copyWith(title: 'x').repeatUntil, DateTime(2026, 10, 31));
  });

  // #4835: who it is for.
  test('people are added and taken off, never down to nobody', () {
    final forAda = vet.copyWith(people: ['ada']);
    final both = forAda.withPersonToggled('sam');
    expect(both.people, ['ada', 'sam']);
    expect(both.withPersonToggled('ada').people, ['sam']);
    expect(forAda.withPersonToggled('ada'), forAda);
    expect(both, isNot(forAda));
    expect(both, vet.copyWith(people: ['ada', 'sam']));
  });

  test('everyone takes the place of names, and a name takes it back', () {
    final everyone = vet.copyWith(people: ['ada', 'sam']).forEveryone();
    expect(everyone.household, isTrue);
    expect(everyone.people, isEmpty);
    final sam = everyone.withPersonToggled('sam');
    expect(sam.household, isFalse);
    expect(sam.people, ['sam']);
  });

  // #4815: yearly, every-N, weekday and positional monthly repeats.
  test('repeat presets, custom steps and weekday toggles stay coherent', () {
    final biweekly = vet.withRepeatPreset(CalendarRepeat.weekly, interval: 2);
    expect(biweekly.repeat, CalendarRepeat.weekly);
    expect(biweekly.repeatInterval, 2);
    expect(biweekly.isCustomRepeat, isFalse);

    final tueThu = biweekly.withRepeatWeekdayToggled(DateTime.thursday);
    expect(tueThu.repeatWeekdays, [DateTime.tuesday, DateTime.thursday]);
    expect(tueThu.isCustomRepeat, isTrue);

    // Cannot remove the last selected weekday.
    final thuOnly = tueThu.withRepeatWeekdayToggled(DateTime.tuesday);
    expect(thuOnly.repeatWeekdays, [DateTime.thursday]);
    expect(thuOnly.withRepeatWeekdayToggled(DateTime.thursday).repeatWeekdays, [
      DateTime.thursday,
    ]);

    // Switching unit clears options that belong to another unit.
    final every2Months = thuOnly.withRepeatUnit(CalendarRepeat.monthly);
    expect(every2Months.repeat, CalendarRepeat.monthly);
    expect(every2Months.repeatInterval, 2);
    expect(every2Months.repeatWeekdays, isEmpty);
    expect(every2Months.isCustomRepeat, isTrue);

    // Interval clamps to 1..99.
    expect(every2Months.withRepeatInterval(0).repeatInterval, 1);
    expect(every2Months.withRepeatInterval(150).repeatInterval, 99);

    // Moving a monthly last-weekday start off the last occurrence switches to
    // ordinal weekday so the start stays part of the series.
    final lastFriday = CalendarEventDraft(
      title: 'Retro',
      start: DateTime(2026, 11, 27, 17),
      end: DateTime(2026, 11, 27, 18),
      repeat: CalendarRepeat.monthly,
      repeatMonthlyBy: CalendarMonthlyBy.lastWeekday,
    );
    expect(
      lastFriday.withStartDate(DateTime(2026, 12, 25)).repeatMonthlyBy,
      CalendarMonthlyBy.lastWeekday,
    );
    expect(
      lastFriday.withStartDate(DateTime(2026, 12, 11)).repeatMonthlyBy,
      CalendarMonthlyBy.weekday,
    );
  });

  // #4820: birthdays and anniversaries.
  test('birthday and anniversary drafts keep all-day yearly defaults and '
      'validate optional years (#4820)', () {
    final birthday = vet.withKind(CalendarEventKind.birthday);
    expect(birthday.kind, CalendarEventKind.birthday);
    expect(birthday.allDay, isTrue);
    expect(birthday.repeat, CalendarRepeat.yearly);
    expect(birthday.repeatInterval, 1);
    expect(birthday.reminderMinutes, CalendarReminders.defaultOccasionMinutes);
    expect(birthday.occasionYear, '');
    expect(birthday.savedStart, DateTime(CalendarEventKind.noYear, 9, 29));
    expect(birthday.savedEnd, DateTime(CalendarEventKind.noYear, 9, 30));
    expect(birthday.hasValidYear, isTrue);

    final named = birthday.copyWith(title: 'Ada').withOccasionYear('2018');
    expect(named.savedTitle, "Ada's birthday");
    expect(named.savedStart, DateTime(2018, 9, 29));
    expect(named.savedEnd, DateTime(2018, 9, 30));
    expect(named.yearIssue, isNull);

    // Switching birthday -> anniversary keeps name, date, year and reminder.
    final anniversary = named
        .copyWith(title: 'Sam and Lee', reminderMinutes: 900)
        .withKind(CalendarEventKind.anniversary);
    expect(anniversary.savedTitle, "Sam and Lee's anniversary");
    expect(anniversary.occasionYear, '2018');
    expect(anniversary.reminderMinutes, 900);

    // Invalid partial year is flagged without losing the selected date.
    final partial = named.withOccasionYear('201');
    expect(partial.yearIssue, CalendarYearIssue.invalid);
    expect(partial.hasValidYear, isFalse);

    // Feb 29 with no year or a leap year is valid; with a non-leap year is not.
    final feb29NoYear = birthday.withOccasionMonthDay(2, 29);
    expect(feb29NoYear.start, DateTime(CalendarEventKind.noYear, 2, 29));
    expect(feb29NoYear.yearIssue, isNull);

    final feb29NonLeap = feb29NoYear.withOccasionYear('2025');
    expect(feb29NonLeap.start.month, 2);
    expect(feb29NonLeap.start.day, 29);
    expect(feb29NonLeap.yearIssue, CalendarYearIssue.notLeapYear);

    final feb29Leap = feb29NonLeap.withOccasionYear('2020');
    expect(feb29Leap.yearIssue, isNull);
    expect(feb29Leap.savedStart, DateTime(2020, 2, 29));

    // Switching March 31 -> April clamps day to 30.
    final apr = birthday
        .withOccasionMonthDay(3, 31)
        .withOccasionMonthDay(4, 31);
    expect(apr.start.month, 4);
    expect(apr.start.day, 30);

    // Switching back to ordinary event avoids leaking sentinel year 1604.
    final back = feb29NoYear.withKind(
      CalendarEventKind.event,
      fallbackYear: 2026,
    );
    expect(back.kind, CalendarEventKind.event);
    expect(back.allDay, isFalse);
    expect(back.repeat, CalendarRepeat.none);
    expect(back.start.year, 2026);
    expect(back.start.month, 2);
    expect(back.start.day, 28);
  });
}
