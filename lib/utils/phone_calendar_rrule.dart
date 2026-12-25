import 'package:quark/services/phone_calendar.dart';

/// The repeat-rule text Android's calendar keeps with an event (an RFC 5545
/// `RRULE` value such as `FREQ=WEEKLY;BYDAY=MO,WE`), to and from a
/// [PhoneCalendarRepeat] (#4890). An iPhone hands over the rule's parts
/// instead, so only the Android side of the bridge comes through here.
abstract final class PhoneCalendarRrule {
  static const _days = ['MO', 'TU', 'WE', 'TH', 'FR', 'SA', 'SU'];

  /// Writes [repeat] as rule text.
  static String encode(PhoneCalendarRepeat repeat) {
    final ordinal = repeat.weekOrdinal?.toString() ?? '';
    return [
      'FREQ=${repeat.frequency.name.toUpperCase()}',
      if (repeat.interval > 1) 'INTERVAL=${repeat.interval}',
      if (repeat.weekdays.isNotEmpty)
        'BYDAY=${repeat.weekdays.map((day) => '$ordinal${_days[day - 1]}').join(',')}',
      if (repeat.monthDays.isNotEmpty)
        'BYMONTHDAY=${repeat.monthDays.join(',')}',
      if (repeat.months.isNotEmpty) 'BYMONTH=${repeat.months.join(',')}',
      if (repeat.until case final until?) 'UNTIL=${_stamp(until.toUtc())}',
    ].join(';');
  }

  /// Reads rule text. A rule with a part [PhoneCalendarRepeat] cannot hold
  /// (a number of times to repeat, a rule by the hour, a different week of
  /// the month for each weekday) comes back with
  /// [PhoneCalendarRepeat.supported] false and whatever else it could read.
  static PhoneCalendarRepeat decode(String rule) {
    PhoneCalendarFrequency? frequency;
    var interval = 1;
    var weekdays = <int>[];
    final ordinals = <int>{};
    int? position;
    var monthDays = <int>[];
    var months = <int>[];
    DateTime? until;
    var supported = true;

    for (final part in rule.trim().split(';')) {
      if (part.isEmpty) continue;
      final split = part.indexOf('=');
      final name = (split < 0 ? part : part.substring(0, split)).toUpperCase();
      final value = split < 0 ? '' : part.substring(split + 1).toUpperCase();
      switch (name) {
        case 'FREQ':
          frequency = PhoneCalendarFrequency.values
              .where((f) => f.name.toUpperCase() == value)
              .firstOrNull;
        case 'INTERVAL':
          interval = int.tryParse(value) ?? 0;
        case 'BYDAY':
          for (final item in value.split(',')) {
            final match = RegExp(r'^([+-]?\d+)?([A-Z]{2})$').firstMatch(item);
            final day = match == null ? -1 : _days.indexOf(match.group(2)!);
            if (day < 0) {
              supported = false;
              continue;
            }
            weekdays.add(day + 1);
            ordinals.add(int.parse(match!.group(1) ?? '0'));
          }
        case 'BYSETPOS':
          position = int.tryParse(value);
          supported = supported && position != null;
        case 'BYMONTHDAY':
          monthDays = _numbers(value);
          supported = supported && monthDays.isNotEmpty;
        case 'BYMONTH':
          months = _numbers(value);
          supported = supported && months.isNotEmpty;
        case 'UNTIL':
          until = _parseStamp(value);
          supported = supported && until != null;
        case 'WKST':
          // Which day a week starts on changes nothing Quark keeps.
          break;
        default:
          supported = false;
      }
    }

    // `BYDAY=TU;BYSETPOS=2` and `BYDAY=2TU` say the same thing.
    final named = ordinals.difference({0});
    int? weekOrdinal;
    if (named.length > 1 || (named.isNotEmpty && ordinals.contains(0))) {
      supported = false;
    } else if (named.isNotEmpty) {
      weekOrdinal = named.single;
      supported = supported && position == null;
    } else if (position != null) {
      weekOrdinal = position;
      supported = supported && weekdays.isNotEmpty;
    }

    return PhoneCalendarRepeat(
      frequency: frequency ?? PhoneCalendarFrequency.daily,
      interval: interval < 1 ? 1 : interval,
      weekdays: weekdays..sort(),
      weekOrdinal: weekOrdinal,
      monthDays: monthDays,
      months: months,
      until: until,
      supported: supported && frequency != null && interval >= 1,
    );
  }

  /// Comma-separated whole numbers; empty when any is not one.
  static List<int> _numbers(String value) {
    final numbers = [for (final item in value.split(',')) int.tryParse(item)];
    return numbers.contains(null) ? [] : numbers.cast<int>();
  }

  static String _stamp(DateTime utc) {
    String two(int n) => n.toString().padLeft(2, '0');
    return '${utc.year.toString().padLeft(4, '0')}${two(utc.month)}'
        '${two(utc.day)}T${two(utc.hour)}${two(utc.minute)}'
        '${two(utc.second)}Z';
  }

  /// A date-time (`20270131T235959Z`) is that instant in UTC; a bare date
  /// (`20270131`) is the end of that day, because the rule includes it.
  static DateTime? _parseStamp(String value) {
    final match = RegExp(
      r'^(\d{4})(\d{2})(\d{2})(?:T(\d{2})(\d{2})(\d{2})Z?)?$',
    ).firstMatch(value);
    if (match == null) return null;
    int at(int group, int fallback) =>
        match.group(group) == null ? fallback : int.parse(match.group(group)!);
    return DateTime.utc(
      at(1, 0),
      at(2, 0),
      at(3, 0),
      at(4, 23),
      at(5, 59),
      at(6, 59),
    );
  }
}
