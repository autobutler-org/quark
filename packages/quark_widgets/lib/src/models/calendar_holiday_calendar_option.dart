import 'package:flutter/foundation.dart' show immutable;

/// One standalone opt-in religious or cultural observance calendar offered in
/// `CalendarHolidaysSettings` (#4887).
@immutable
class CalendarHolidayCalendarOption {
  /// Creates a standalone calendar option.
  const CalendarHolidayCalendarOption({
    required this.id,
    required this.name,
    this.lunarNote = '',
  });

  /// Stable identifier such as `'jewish'`, `'islamic'`, or `'hindu'`.
  final String id;

  /// Plain-language display name, such as `'Christian (Western)'` or
  /// `'Lunar / Chinese'`.
  final String name;

  /// Optional moon-sighting note shown in Settings and holiday details for
  /// lunar calendars; empty otherwise.
  final String lunarNote;

  @override
  bool operator ==(Object other) =>
      other is CalendarHolidayCalendarOption &&
      other.id == id &&
      other.name == name &&
      other.lunarNote == lunarNote;

  @override
  int get hashCode => Object.hash(id, name, lunarNote);
}
