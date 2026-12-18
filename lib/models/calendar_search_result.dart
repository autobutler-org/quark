import 'package:quark/models/calendar_event.dart';

/// One matching event returned by `GET /api/v0/calendar/events/search` (#4825).
///
/// For a repeating event, [nextOccurrence] is its earliest occurrence at or
/// after now and [previousOccurrence] is its latest one before now, computed
/// on the Quark in UTC (midnight UTC standing for the calendar date for an
/// all-day event). Both are null for a one-off event, or when none exists.
class CalendarSearchResult {
  /// Creates a search result for [event] with optional repeating bounds.
  const CalendarSearchResult({
    required this.event,
    this.nextOccurrence,
    this.previousOccurrence,
  });

  /// Parses one entry from the search response JSON.
  factory CalendarSearchResult.fromJson(Map<String, dynamic> json) =>
      CalendarSearchResult(
        event: CalendarEvent.fromJson(json['event'] as Map<String, dynamic>),
        nextOccurrence: switch (json['nextOccurrence']) {
          final String raw => DateTime.parse(raw).toUtc(),
          _ => null,
        },
        previousOccurrence: switch (json['previousOccurrence']) {
          final String raw => DateTime.parse(raw).toUtc(),
          _ => null,
        },
      );

  /// The matching stored event.
  final CalendarEvent event;

  /// The next occurrence start in UTC for a repeating event, or null.
  final DateTime? nextOccurrence;

  /// The latest past occurrence start in UTC for a repeating event, or null.
  final DateTime? previousOccurrence;

  /// [nextOccurrence] on the local clock: midnight on its date for an all-day
  /// event, wherever the viewer is.
  DateTime? get localNextOccurrence => _toLocal(nextOccurrence);

  /// [previousOccurrence] on the local clock. See [localNextOccurrence].
  DateTime? get localPreviousOccurrence => _toLocal(previousOccurrence);

  DateTime? _toLocal(DateTime? utc) {
    if (utc == null) return null;
    return event.allDay
        ? DateTime(utc.year, utc.month, utc.day)
        : utc.toLocal();
  }
}
