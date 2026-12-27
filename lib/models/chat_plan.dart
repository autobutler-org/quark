import 'package:quark/models/calendar_event.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The calendar event a chat poll asks who is coming to (#5639), as the
/// message's plaintext carries it beside the question:
///
/// `"event":{"id":14,"title":"…","start":"…","end":"…","allDay":false,"location":"…"}`
///
/// Only [eventId] says which event it is. The rest is how it stood when it
/// was posted, so a card can say it moved, and can still say what was planned
/// to a reader the calendar can't answer. [start] and [end] are UTC, an
/// all-day event's midnight UTC standing for its dates, as [CalendarEvent]'s
/// are.
class ChatPlan {
  /// Builds a plan explicitly; tests use it.
  const ChatPlan({
    required this.eventId,
    required this.title,
    required this.start,
    required this.end,
    this.allDay = false,
    this.location = '',
  });

  /// The plan for [event] as it stands.
  ChatPlan.of(CalendarEvent event)
    : eventId = event.id,
      title = event.title,
      start = event.start,
      end = event.end,
      allDay = event.allDay,
      location = event.location;

  /// The options a plan's poll offers, in order.
  static const answers = ['Coming', 'Maybe', "Can't"];

  /// What its card asks. The poll's own prompt is the event's title, which is
  /// what an app from before #5639 shows.
  static const prompt = 'Are you coming?';

  /// The event's id in the calendar.
  final int eventId;

  /// Its title when it was posted.
  final String title;

  /// Its start when it was posted, in UTC.
  final DateTime start;

  /// Its end when it was posted, in UTC, exclusive.
  final DateTime end;

  /// Whether it took whole dates when it was posted.
  final bool allDay;

  /// Where it was when it was posted, or empty.
  final String location;

  /// When it was planned for, on the local clock.
  ChatPlanTime get time => (
    start: allDay
        ? DateTime(start.year, start.month, start.day)
        : start.toLocal(),
    end: allDay ? DateTime(end.year, end.month, end.day) : end.toLocal(),
    allDay: allDay,
  );

  /// This plan as [ChatPlan.parse] reads it.
  Map<String, Object> toJson() => {
    'id': eventId,
    'title': title,
    'start': start.toUtc().toIso8601String(),
    'end': end.toUtc().toIso8601String(),
    'allDay': allDay,
    if (location.isNotEmpty) 'location': location,
  };

  /// The plan [json] holds, or null when it isn't one, which leaves the
  /// message an ordinary poll.
  static ChatPlan? parse(Object? json) {
    if (json case {
      'id': final int id,
      'title': final String title,
      'start': final String start,
      'end': final String end,
    }) {
      final from = DateTime.tryParse(start)?.toUtc();
      final to = DateTime.tryParse(end)?.toUtc();
      if (from == null || to == null) return null;
      return ChatPlan(
        eventId: id,
        title: title,
        start: from,
        end: to,
        allDay: json['allDay'] == true,
        location: switch (json['location']) {
          final String location => location,
          _ => '',
        },
      );
    }
    return null;
  }
}
