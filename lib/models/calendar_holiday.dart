import 'package:flutter/foundation.dart' show immutable, listEquals;
import 'package:quark/models/calendar_search_result.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Parses a `YYYY-MM-DD` calendar date string into a local calendar [DateTime]
/// without timezone shifting.
DateTime? parseCalendarDate(String? raw) {
  if (raw == null || raw.isEmpty) return null;
  final datePart = raw.length >= 10 ? raw.substring(0, 10) : raw;
  final parts = datePart.split('-');
  if (parts.length != 3) return null;
  final year = int.tryParse(parts[0]);
  final month = int.tryParse(parts[1]);
  final day = int.tryParse(parts[2]);
  if (year == null || month == null || day == null) return null;
  return DateTime(year, month, day);
}

/// One read-only public holiday returned by `GET /api/v0/calendar/holidays`
/// (#4887).
@immutable
class CalendarHoliday {
  /// Creates a holiday occurrence.
  const CalendarHoliday({
    required this.date,
    required this.title,
    required this.source,
    this.category = 'public',
    this.lunarNote = '',
  });

  /// Parses one entry from `HolidayListJSON.holidays`.
  factory CalendarHoliday.fromJson(Map<String, dynamic> json) =>
      CalendarHoliday(
        date:
            parseCalendarDate(json['date'] as String?) ?? DateTime(1970, 1, 1),
        title: json['title'] as String? ?? '',
        source: json['source'] as String? ?? '',
        category: json['category'] as String? ?? 'public',
        lunarNote: json['lunarNote'] as String? ?? '',
      );

  /// The calendar date the holiday falls on (local date-only).
  final DateTime date;

  /// Display name of the holiday.
  final String title;

  /// Country, region, or calendar display name.
  final String source;

  /// `'public'` or `'observance'`.
  final String category;

  /// Optional moon-sighting disclosure for lunar calendars.
  final String lunarNote;

  /// Maps this model into the package widget's [CalendarHolidayItem].
  CalendarHolidayItem toItem() => CalendarHolidayItem(
    date: date,
    title: title,
    source: source,
    category: category,
    lunarNote: lunarNote,
  );
}

/// Supported countries, regional subdivisions, standalone religious/cultural
/// calendars, and bundled year horizon returned by
/// `GET /api/v0/calendar/holidays/catalog` (#4887).
@immutable
class CalendarHolidayCatalog {
  /// Creates a holiday catalog.
  const CalendarHolidayCatalog({
    required this.firstYear,
    required this.lastYear,
    required this.countries,
    this.calendars = const [],
  });

  /// Parses `HolidayCatalogJSON`.
  factory CalendarHolidayCatalog.fromJson(Map<String, dynamic> json) {
    final rawCountries = json['countries'] as List<dynamic>? ?? const [];
    final rawCalendars = json['calendars'] as List<dynamic>? ?? const [];
    return CalendarHolidayCatalog(
      firstYear: json['firstYear'] as int? ?? 0,
      lastYear: json['lastYear'] as int? ?? 0,
      countries: [
        for (final raw in rawCountries)
          if (raw is Map<String, dynamic>)
            CalendarHolidayCountryOption(
              code: raw['code'] as String? ?? '',
              name: raw['name'] as String? ?? '',
              hasObservances: raw['hasObservances'] == true,
              subdivisions: [
                for (final sub
                    in raw['subdivisions'] as List<dynamic>? ?? const [])
                  if (sub is Map<String, dynamic>)
                    CalendarHolidaySubdivisionOption(
                      code: sub['code'] as String? ?? '',
                      name: sub['name'] as String? ?? '',
                    ),
              ],
            ),
      ],
      calendars: [
        for (final raw in rawCalendars)
          if (raw is Map<String, dynamic>)
            CalendarHolidayCalendarOption(
              id: raw['id'] as String? ?? '',
              name: raw['name'] as String? ?? '',
              lunarNote: raw['lunarNote'] as String? ?? '',
            ),
      ],
    );
  }

  /// Earliest year in the embedded dataset.
  final int firstYear;

  /// Latest year in the embedded dataset.
  final int lastYear;

  /// Supported countries with optional regional subdivisions.
  final List<CalendarHolidayCountryOption> countries;

  /// Supported standalone religious and cultural observance calendars.
  final List<CalendarHolidayCalendarOption> calendars;
}

/// Household public holiday selection persisted at
/// `/api/v0/settings/calendar-holidays` (#4887).
@immutable
class CalendarHolidaySettings {
  /// Creates a holiday settings snapshot.
  const CalendarHolidaySettings({
    this.countries = const [],
    this.calendars = const [],
    this.firstYear = 0,
    this.lastYear = 0,
  });

  /// Parses `CalendarHolidaysResponse`.
  factory CalendarHolidaySettings.fromJson(Map<String, dynamic> json) {
    final rawCountries = json['countries'] as List<dynamic>? ?? const [];
    final rawCalendars = json['calendars'] as List<dynamic>? ?? const [];
    return CalendarHolidaySettings(
      countries: [
        for (final raw in rawCountries)
          if (raw is Map<String, dynamic>)
            CalendarHolidayEntry(
              code: raw['code'] as String? ?? '',
              subdivision: raw['subdivision'] as String? ?? '',
              observances: raw['observances'] == true,
            ),
      ],
      calendars: [
        for (final raw in rawCalendars)
          if (raw is String) raw,
      ],
      firstYear: json['firstYear'] as int? ?? 0,
      lastYear: json['lastYear'] as int? ?? 0,
    );
  }

  /// Enabled countries and optional regions.
  final List<CalendarHolidayEntry> countries;

  /// Enabled standalone religious and cultural observance calendars.
  final List<String> calendars;

  /// Earliest bundled year reported by the Quark.
  final int firstYear;

  /// Latest bundled year reported by the Quark.
  final int lastYear;

  /// Whether at least one country or calendar is turned on for the household.
  bool get enabled => countries.isNotEmpty || calendars.isNotEmpty;

  /// Serializes the writable fields for `PUT /api/v0/settings/calendar-holidays`.
  Map<String, dynamic> toRequestJson() => {
    'countries': [
      for (final c in countries)
        {
          'code': c.code,
          if (c.subdivision.isNotEmpty) 'subdivision': c.subdivision,
          if (c.observances) 'observances': true,
        },
    ],
    if (calendars.isNotEmpty) 'calendars': calendars,
  };

  /// Returns a copy with updated fields.
  CalendarHolidaySettings copyWith({
    List<CalendarHolidayEntry>? countries,
    List<String>? calendars,
    int? firstYear,
    int? lastYear,
  }) => CalendarHolidaySettings(
    countries: countries ?? this.countries,
    calendars: calendars ?? this.calendars,
    firstYear: firstYear ?? this.firstYear,
    lastYear: lastYear ?? this.lastYear,
  );

  @override
  bool operator ==(Object other) =>
      other is CalendarHolidaySettings &&
      listEquals(other.countries, countries) &&
      listEquals(other.calendars, calendars) &&
      other.firstYear == firstYear &&
      other.lastYear == lastYear;

  @override
  int get hashCode => Object.hash(
    Object.hashAll(countries),
    Object.hashAll(calendars),
    firstYear,
    lastYear,
  );
}

/// One deduplicated holiday match returned alongside event search results by
/// `GET /api/v0/calendar/events/search` (#4887).
@immutable
class CalendarHolidaySearchResult {
  /// Creates a holiday search result.
  const CalendarHolidaySearchResult({
    required this.title,
    required this.source,
    this.category = 'public',
    this.lunarNote = '',
    this.nextOccurrence,
    this.previousOccurrence,
  });

  /// Parses one entry from `SearchResultsJSON.holidays`.
  factory CalendarHolidaySearchResult.fromJson(Map<String, dynamic> json) =>
      CalendarHolidaySearchResult(
        title: json['title'] as String? ?? '',
        source: json['source'] as String? ?? '',
        category: json['category'] as String? ?? 'public',
        lunarNote: json['lunarNote'] as String? ?? '',
        nextOccurrence: parseCalendarDate(json['nextOccurrence'] as String?),
        previousOccurrence: parseCalendarDate(
          json['previousOccurrence'] as String?,
        ),
      );

  /// Holiday title.
  final String title;

  /// Country, region, or calendar display name.
  final String source;

  /// `'public'` or `'observance'`.
  final String category;

  /// Optional lunar calendar note.
  final String lunarNote;

  /// Earliest date on or after today, or null.
  final DateTime? nextOccurrence;

  /// Latest date before today, or null.
  final DateTime? previousOccurrence;

  /// Maps this search match into the package widget's
  /// [CalendarHolidaySearchItem].
  CalendarHolidaySearchItem toItem() => CalendarHolidaySearchItem(
    title: title,
    source: source,
    category: category,
    lunarNote: lunarNote,
    nextDate: nextOccurrence,
    previousDate: previousOccurrence,
  );
}

/// Combined response from `GET /api/v0/calendar/events/search`: household &
/// followed event matches plus optional matching public holidays (#4887).
@immutable
class CalendarSearchResponse {
  /// Creates a combined search response.
  const CalendarSearchResponse({
    required this.results,
    this.holidays = const [],
  });

  /// Matching household and followed calendar events.
  final List<CalendarSearchResult> results;

  /// Matching public holidays when enabled and visible.
  final List<CalendarHolidaySearchResult> holidays;
}
