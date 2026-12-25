import 'package:flutter_test/flutter_test.dart';
import 'package:quark/services/phone_calendar.dart';
import 'package:quark/utils/phone_calendar_rrule.dart';

// cspell:ignore BYWEEKNO

/// The repeat-rule text Android keeps, to and from the bridge's rule (#4890).
void main() {
  group('encode', () {
    test('writes only the parts the rule names', () {
      expect(
        PhoneCalendarRrule.encode(
          const PhoneCalendarRepeat(frequency: PhoneCalendarFrequency.daily),
        ),
        'FREQ=DAILY',
      );
    });

    test('writes interval, weekdays and the last moment in UTC', () {
      expect(
        PhoneCalendarRrule.encode(
          PhoneCalendarRepeat(
            frequency: PhoneCalendarFrequency.weekly,
            interval: 2,
            weekdays: const [DateTime.monday, DateTime.sunday],
            until: DateTime.utc(2027, 1, 31, 23, 59, 59),
          ),
        ),
        'FREQ=WEEKLY;INTERVAL=2;BYDAY=MO,SU;UNTIL=20270131T235959Z',
      );
    });

    test('puts the week of the month on the weekday', () {
      expect(
        PhoneCalendarRrule.encode(
          const PhoneCalendarRepeat(
            frequency: PhoneCalendarFrequency.monthly,
            weekdays: [DateTime.friday],
            weekOrdinal: -1,
          ),
        ),
        'FREQ=MONTHLY;BYDAY=-1FR',
      );
    });

    test('writes days of the month and months', () {
      expect(
        PhoneCalendarRrule.encode(
          const PhoneCalendarRepeat(
            frequency: PhoneCalendarFrequency.yearly,
            monthDays: [29],
            months: [2],
          ),
        ),
        'FREQ=YEARLY;BYMONTHDAY=29;BYMONTH=2',
      );
    });
  });

  group('decode', () {
    test('reads what encode writes', () {
      final rule = PhoneCalendarRrule.decode(
        'FREQ=WEEKLY;INTERVAL=2;BYDAY=SU,MO;UNTIL=20270131T235959Z',
      );
      expect(rule.supported, isTrue);
      expect(rule.frequency, PhoneCalendarFrequency.weekly);
      expect(rule.interval, 2);
      expect(rule.weekdays, [DateTime.monday, DateTime.sunday]);
      expect(rule.weekOrdinal, isNull);
      expect(rule.until, DateTime.utc(2027, 1, 31, 23, 59, 59));
    });

    test('ignores the week start and reads lowercase', () {
      final rule = PhoneCalendarRrule.decode(
        'freq=monthly;wkst=su;bymonthday=15',
      );
      expect(rule.supported, isTrue);
      expect(rule.frequency, PhoneCalendarFrequency.monthly);
      expect(rule.monthDays, [15]);
    });

    test('reads the week of the month from the weekday or a set position', () {
      for (final text in [
        'FREQ=MONTHLY;BYDAY=2TU',
        'FREQ=MONTHLY;BYDAY=TU;BYSETPOS=2',
      ]) {
        final rule = PhoneCalendarRrule.decode(text);
        expect(rule.supported, isTrue, reason: text);
        expect(rule.weekdays, [DateTime.tuesday], reason: text);
        expect(rule.weekOrdinal, 2, reason: text);
      }
      expect(
        PhoneCalendarRrule.decode('FREQ=MONTHLY;BYDAY=-1FR').weekOrdinal,
        -1,
      );
    });

    test('a bare last date includes that whole day', () {
      expect(
        PhoneCalendarRrule.decode('FREQ=DAILY;UNTIL=20270131').until,
        DateTime.utc(2027, 1, 31, 23, 59, 59),
      );
    });

    test('says so when the rule holds more than it can carry', () {
      for (final text in [
        'FREQ=HOURLY',
        'FREQ=DAILY;COUNT=5',
        'FREQ=MONTHLY;BYDAY=1MO,2TU',
        'FREQ=MONTHLY;BYDAY=MO,2TU',
        'FREQ=MONTHLY;BYDAY=2TU;BYSETPOS=1',
        'FREQ=MONTHLY;BYSETPOS=2',
        'FREQ=WEEKLY;BYDAY=XX',
        'FREQ=DAILY;INTERVAL=0',
        'FREQ=DAILY;UNTIL=soon',
        'FREQ=YEARLY;BYWEEKNO=20',
        'INTERVAL=2',
        '',
      ]) {
        expect(
          PhoneCalendarRrule.decode(text).supported,
          isFalse,
          reason: text,
        );
      }
    });

    test('keeps what it could read of a rule it cannot carry', () {
      final rule = PhoneCalendarRrule.decode('FREQ=WEEKLY;COUNT=5;BYDAY=WE');
      expect(rule.supported, isFalse);
      expect(rule.frequency, PhoneCalendarFrequency.weekly);
      expect(rule.weekdays, [DateTime.wednesday]);
    });
  });
}
