import 'package:quark/models/calendar_event.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// A soft-deleted calendar event returned by `GET /api/v1/calendar/events/deleted`
/// (#4828): the stored [event] along with when it was deleted and by whom.
class DeletedCalendarEvent {
  /// Creates a deleted calendar event record.
  const DeletedCalendarEvent({
    required this.event,
    required this.deletedAt,
    this.deletedBy = '',
  });

  /// Parses one entry of `/api/v1/calendar/events/deleted`.
  factory DeletedCalendarEvent.fromJson(Map<String, dynamic> json) =>
      DeletedCalendarEvent(
        event: CalendarEvent.fromJson(json),
        deletedAt: DateTime.parse(json['deletedAt'] as String).toUtc(),
        deletedBy: json['deletedBy'] as String? ?? '',
      );

  /// The soft-deleted calendar event.
  final CalendarEvent event;

  /// When the event was deleted, in UTC.
  final DateTime deletedAt;

  /// The username of the account that deleted the event, or empty when
  /// unknown or the account was removed.
  final String deletedBy;

  /// Maps this record into the presentational model for
  /// [CalendarDeletedEventsList].
  CalendarDeletedEventItem toItem() => CalendarDeletedEventItem(
    id: event.id,
    title: event.title,
    start: event.localStart,
    end: event.localEnd,
    allDay: event.allDay,
    repeat: event.repeat,
    deletedAt: deletedAt.toLocal(),
    deletedBy: deletedBy,
  );
}
