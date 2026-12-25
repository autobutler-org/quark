/// Static tuning and safety thresholds for two-way phone calendar sync
/// (#4890, #5484, #5485).
abstract final class PhoneCalendarSyncConfig {
  /// Default native calendar container title created on the phone.
  static const String defaultCalendarTitle = 'Quark';

  /// How far back from today active one-off events are synced onto the phone.
  static const Duration pastWindow = Duration(days: 90);

  /// How far ahead from today active one-off events and native events are
  /// queried on the phone.
  static const Duration futureWindow = Duration(days: 365);

  /// Minimum number of disappeared mapped native events in a single pass
  /// (`> 5`, so at least 6) required to trip the bulk-wipe circuit breaker.
  static const int bulkRemovalMinCount = 6;

  /// Minimum fraction of mapped native events disappearing in a single pass
  /// (`>= 50%`) required to trip the bulk-wipe circuit breaker.
  static const double bulkRemovalMinFraction = 0.5;

  /// Title suffix appended to the phone's version when both Quark and the
  /// phone edited conflicting core fields on the same event.
  static const String conflictCopySuffix = ' (Conflict copy)';

  /// Maximum event title length accepted by Quark (`internal/calendar/events.go`).
  static const int maxTitleLength = 200;

  /// Maximum event location length accepted by Quark.
  static const int maxLocationLength = 500;

  /// Maximum event notes length accepted by Quark.
  static const int maxNotesLength = 10000;

  /// Maximum clientUid length accepted by Quark (`MaxClientUIDLength`).
  static const int maxClientUidLength = 255;

  /// Maximum reminder lead time in minutes (7 days).
  static const int maxReminderMinutes = 7 * 24 * 60;

  /// Minimum all-day reminder offset in minutes (`-1439`, 11:59 PM on the day).
  static const int minAllDayReminderMinutes = -(24 * 60 - 1);

  /// Debounce window applied to incoming `calendar_changed` and native phone
  /// calendar change notifications before starting a foreground sync pass.
  static const Duration changeDebounce = Duration(seconds: 2);
}
