/// Tuning values for Calendar search (#4825).
class CalendarSearchConfig {
  const CalendarSearchConfig._();

  /// How long typing pauses before sending a search request, so a typed word
  /// becomes one request instead of one per keystroke.
  static const Duration searchDebounce = Duration(milliseconds: 300);

  /// Shortest trimmed query sent to `GET /api/v1/calendar/events/search`.
  static const int minQueryLength = 2;
}
