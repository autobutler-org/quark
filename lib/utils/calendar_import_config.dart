/// Limits of importing a calendar file (#5451).
class CalendarImportConfig {
  const CalendarImportConfig._();

  /// The largest calendar file `POST /api/v0/calendar/ical` takes:
  /// `maxICalBytes` in `internal/calendar/handlers.go`. Files checks a
  /// file's size against it before downloading the file to import it.
  static const int maxFileBytes = 8 << 20;
}
