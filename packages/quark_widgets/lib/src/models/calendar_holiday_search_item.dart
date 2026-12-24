import 'package:flutter/foundation.dart' show immutable;

import '../calendar/calendar_dates.dart';

/// One deduplicated holiday match shown in the **Holidays** section of
/// `CalendarSearchResults` (#4887).
@immutable
class CalendarHolidaySearchItem {
  /// Creates a holiday search match.
  const CalendarHolidaySearchItem({
    required this.title,
    required this.source,
    this.category = 'public',
    this.lunarNote = '',
    this.nextDate,
    this.previousDate,
  });

  /// The holiday's display name.
  final String title;

  /// The country, region, or calendar display name.
  final String source;

  /// Either `'public'` or `'observance'`.
  final String category;

  /// Optional moon-sighting note for lunar calendars.
  final String lunarNote;

  /// Earliest occurrence on or after today within the search window, or null.
  final DateTime? nextDate;

  /// Latest occurrence before today within the search window, or null.
  final DateTime? previousDate;

  /// The date to open when the row is tapped: [nextDate] when available,
  /// otherwise [previousDate].
  DateTime? get primaryDate => nextDate ?? previousDate;

  /// Plain-language kind label for screen readers and subtitles.
  String get kindLabel =>
      category == 'observance' ? 'Observance' : 'Public holiday';

  /// Stable key suffix for `calendar_search_holiday_<key>`.
  String get key {
    final anchor = primaryDate;
    final datePart = anchor == null ? 'none' : CalendarDates.key(anchor);
    return '${datePart}_${title}_$source';
  }

  @override
  bool operator ==(Object other) =>
      other is CalendarHolidaySearchItem &&
      other.title == title &&
      other.source == source &&
      other.category == category &&
      other.lunarNote == lunarNote &&
      other.nextDate == nextDate &&
      other.previousDate == previousDate;

  @override
  int get hashCode =>
      Object.hash(title, source, category, lunarNote, nextDate, previousDate);
}
