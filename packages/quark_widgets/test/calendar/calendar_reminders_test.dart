import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// An all-day reminder's minutes, to and from a date and a time of day.
void main() {
  test('the 9 AM presets keep their stored values', () {
    expect(
      CalendarReminders.allDayMinutes(
        daysBefore: 1,
        minuteOfDay: CalendarReminders.defaultAllDayMinuteOfDay,
      ),
      900,
    );
    expect(
      CalendarReminders.allDayMinutes(
        daysBefore: 0,
        minuteOfDay: CalendarReminders.defaultAllDayMinuteOfDay,
      ),
      -540,
    );
  });

  test('decodes a stored value into its date and time of day', () {
    expect(CalendarReminders.allDayDaysBefore(900), 1);
    expect(CalendarReminders.allDayMinuteOfDay(900), 540);
    expect(CalendarReminders.allDayDaysBefore(-540), 0);
    expect(CalendarReminders.allDayMinuteOfDay(-540), 540);
    // Midnight belongs to the date it starts: 0 is the day itself, 1440 the
    // day before.
    expect(CalendarReminders.allDayDaysBefore(0), 0);
    expect(CalendarReminders.allDayMinuteOfDay(0), 0);
    expect(CalendarReminders.allDayDaysBefore(1440), 1);
    expect(CalendarReminders.allDayMinuteOfDay(1440), 0);
    // 11:59 PM on the day, the lowest value stored.
    expect(CalendarReminders.allDayDaysBefore(-1439), 0);
    expect(CalendarReminders.allDayMinuteOfDay(-1439), 1439);
  });

  test('every stored value round-trips', () {
    for (
      var minutes = CalendarReminders.minAllDayMinutes;
      minutes <= CalendarReminders.maxAllDayMinutes;
      minutes++
    ) {
      final minuteOfDay = CalendarReminders.allDayMinuteOfDay(minutes);
      expect(minuteOfDay, inInclusiveRange(0, 1439));
      expect(
        CalendarReminders.allDayMinutes(
          daysBefore: CalendarReminders.allDayDaysBefore(minutes),
          minuteOfDay: minuteOfDay,
        ),
        minutes,
      );
    }
  });

  test('any time on the day or the day before is a value the Quark takes', () {
    for (final daysBefore in [0, 1]) {
      for (var minuteOfDay = 0; minuteOfDay < 24 * 60; minuteOfDay++) {
        expect(
          CalendarReminders.allDayMinutes(
            daysBefore: daysBefore,
            minuteOfDay: minuteOfDay,
          ),
          inInclusiveRange(
            CalendarReminders.minAllDayMinutes,
            CalendarReminders.maxAllDayMinutes,
          ),
        );
      }
    }
  });

  group('reminds (#4857)', () {
    bool reminds(
      String account, {
      List<String> people = const [],
      bool household = false,
      String owner = '',
      bool everyone = false,
    }) => CalendarReminders.reminds(
      account: account,
      people: people,
      household: household,
      owner: owner,
      everyone: everyone,
    );

    test('reminds the people an event names, not who added it', () {
      expect(reminds('sam', people: ['sam'], owner: 'ada'), isTrue);
      expect(reminds('ada', people: ['sam'], owner: 'ada'), isFalse);
      expect(reminds('bo', people: ['sam'], owner: 'ada'), isFalse);
      expect(reminds('ada', people: ['sam', 'ada'], owner: 'ada'), isTrue);
    });

    test('reminds everyone of a household event', () {
      expect(reminds('bo', household: true, owner: 'ada'), isTrue);
    });

    test('an event naming nobody reminds who added it, or everyone when '
        'nobody did', () {
      expect(reminds('ada', owner: 'ada'), isTrue);
      expect(reminds('sam', owner: 'ada'), isFalse);
      expect(reminds('sam'), isTrue);
    });

    test('asking for everyone\'s events reminds of every one', () {
      expect(
        reminds('ada', people: ['sam'], owner: 'ada', everyone: true),
        isTrue,
      );
      expect(reminds('bo', owner: 'ada', everyone: true), isTrue);
    });
  });

  group('remindedLine (#4857)', () {
    String? line(
      List<String> people, {
      bool household = false,
      String? me = 'ada',
    }) => CalendarReminders.remindedLine(
      accounts: const ['ada', 'bo', 'sam'],
      people: people,
      household: household,
      me: me,
    );

    test('names whoever else is reminded', () {
      expect(line(['sam']), 'sam will be reminded.');
      expect(line(['bo', 'sam']), 'bo and sam will be reminded.');
      expect(line(['sam', 'ada']), 'sam and you will be reminded.');
      expect(line(['bo', 'sam'], me: null), 'bo and sam will be reminded.');
    });

    test('says everyone when the whole household is reminded', () {
      expect(line(const [], household: true), 'Everyone will be reminded.');
      expect(line(['ada', 'bo', 'sam']), 'Everyone will be reminded.');
    });

    test('says nothing when only the person editing is reminded', () {
      expect(line(['ada']), isNull);
      expect(
        CalendarReminders.remindedLine(
          accounts: const ['ada'],
          people: const ['ada'],
          household: false,
          me: 'ada',
        ),
        isNull,
      );
    });
  });
}
