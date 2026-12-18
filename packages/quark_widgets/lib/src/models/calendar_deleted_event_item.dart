import 'calendar_repeat.dart';

/// One soft-deleted calendar event shown in `CalendarDeletedEventsList`
/// (#4828): its title, when the event was, and who deleted it and when.
class CalendarDeletedEventItem {
  /// Creates a deleted calendar event row's data.
  const CalendarDeletedEventItem({
    required this.id,
    required this.title,
    required this.start,
    required this.end,
    required this.deletedAt,
    this.allDay = false,
    this.repeat = CalendarRepeat.none,
    this.deletedBy = '',
  });

  /// The event's server id.
  final int id;

  /// The event's title.
  final String title;

  /// The event's start on the local clock, or midnight on its first date for
  /// an all-day event.
  final DateTime start;

  /// The event's end on the local clock, or midnight after its last date for
  /// an all-day event.
  final DateTime end;

  /// Whether the event is an all-day event.
  final bool allDay;

  /// How the event repeats, if at all.
  final CalendarRepeat repeat;

  /// When the event was deleted, on the local clock.
  final DateTime deletedAt;

  /// The username of the account that deleted the event, or empty when
  /// unknown.
  final String deletedBy;
}
