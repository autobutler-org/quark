import 'package:flutter/foundation.dart' show immutable, listEquals;

/// One state, province, or region option under a country in
/// `CalendarHolidaysSettings` (#4887).
@immutable
class CalendarHolidaySubdivisionOption {
  /// Creates a subdivision option.
  const CalendarHolidaySubdivisionOption({
    required this.code,
    required this.name,
  });

  /// Subdivision code (ISO 3166-2 suffix, such as `'CA'` or `'SCT'`).
  final String code;

  /// Plain-language display name, such as `'California'` or `'Scotland'`.
  final String name;

  @override
  bool operator ==(Object other) =>
      other is CalendarHolidaySubdivisionOption &&
      other.code == code &&
      other.name == name;

  @override
  int get hashCode => Object.hash(code, name);
}

/// One country option in `CalendarHolidaysSettings` (#4887).
@immutable
class CalendarHolidayCountryOption {
  /// Creates a country option with optional regional [subdivisions].
  const CalendarHolidayCountryOption({
    required this.code,
    required this.name,
    this.subdivisions = const [],
  });

  /// ISO 3166-1 alpha-2 country code (such as `'US'`, `'GB'`, `'CA'`).
  final String code;

  /// Plain-language country name, such as `'United States'`.
  final String name;

  /// Optional states, provinces, or regions with regional public holidays.
  final List<CalendarHolidaySubdivisionOption> subdivisions;

  @override
  bool operator ==(Object other) =>
      other is CalendarHolidayCountryOption &&
      other.code == code &&
      other.name == name &&
      listEquals(other.subdivisions, subdivisions);

  @override
  int get hashCode => Object.hash(code, name, Object.hashAll(subdivisions));
}

/// One country/region currently turned on for the household (#4887).
@immutable
class CalendarHolidayEntry {
  /// Creates a selected country entry.
  const CalendarHolidayEntry({required this.code, this.subdivision = ''});

  /// ISO 3166-1 alpha-2 country code.
  final String code;

  /// Optional subdivision code, or empty for whole-country holidays only.
  final String subdivision;

  @override
  bool operator ==(Object other) =>
      other is CalendarHolidayEntry &&
      other.code == code &&
      other.subdivision == subdivision;

  @override
  int get hashCode => Object.hash(code, subdivision);
}
