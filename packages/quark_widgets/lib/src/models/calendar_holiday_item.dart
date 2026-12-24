import 'package:flutter/foundation.dart' show immutable;

import '../calendar/calendar_dates.dart';

/// One read-only public holiday or observance shown on a calendar date (#4887).
///
/// Holidays live in a separate layer from household events: they are never
/// editable, never draggable, never counted toward empty states or event dots,
/// and never carry person colors.
@immutable
class CalendarHolidayItem {
  /// Creates a holiday occurrence on [date].
  const CalendarHolidayItem({
    required this.date,
    required this.title,
    required this.source,
    this.category = 'public',
    this.lunarNote = '',
  });

  /// The calendar date the holiday falls on (year, month, day in local time).
  final DateTime date;

  /// The holiday's display name, such as "Thanksgiving Day".
  final String title;

  /// Where the holiday comes from, such as "United States",
  /// "Scotland, United Kingdom", or "United States · Canada".
  final String source;

  /// Either `'public'` for a statutory public holiday or `'observance'`.
  final String category;

  /// Optional moon-sighting disclosure for lunar calendars; empty otherwise.
  final String lunarNote;

  /// Whether this item is a non-statutory observance rather than a public
  /// holiday.
  bool get isObservance => category == 'observance';

  /// Plain-language kind label shown in details and screen-reader output.
  String get kindLabel => isObservance ? 'Observance' : 'Public holiday';

  /// Stable identifier for widget keys on this occurrence.
  String get key => '${CalendarDates.key(date)}_${title}_$source';

  @override
  bool operator ==(Object other) =>
      other is CalendarHolidayItem &&
      CalendarDates.isSameDay(other.date, date) &&
      other.title == title &&
      other.source == source &&
      other.category == category &&
      other.lunarNote == lunarNote;

  @override
  int get hashCode =>
      Object.hash(CalendarDates.key(date), title, source, category, lunarNote);
}

/// Groups [holidays] by `CalendarDates.key(date)`, keeping each day's order.
Map<String, List<CalendarHolidayItem>> holidaysByDay(
  Iterable<CalendarHolidayItem> holidays,
) {
  final byDay = <String, List<CalendarHolidayItem>>{};
  for (final holiday in holidays) {
    (byDay[CalendarDates.key(holiday.date)] ??= []).add(holiday);
  }
  return byDay;
}
