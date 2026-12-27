import 'package:flutter/foundation.dart';

/// When a planned event runs, in the time zone it should be shown in. An
/// all-day one is midnight to midnight, with [end] exclusive.
typedef ChatPlanTime = ({DateTime start, DateTime end, bool allDay});

/// The calendar event a chat poll asks about (#5639), as `QuarkPollCard`
/// draws it above the answers.
///
/// The caller reads the event from the calendar. While it can't, [title],
/// [time] and [location] are what the message says was planned, and
/// [isCanceled] stays false.
@immutable
class ChatPlanItem {
  /// Creates an event value.
  const ChatPlanItem({
    required this.title,
    required this.time,
    this.location = '',
    this.movedFrom,
    this.isCanceled = false,
    this.names = const [],
  });

  /// What the event is called.
  final String title;

  /// When it runs now.
  final ChatPlanTime time;

  /// Where it is, or empty.
  final String location;

  /// When it was first planned for, once that is no longer [time]; null while
  /// it hasn't moved.
  final ChatPlanTime? movedFrom;

  /// Whether it is no longer on the calendar, which stops the answers.
  final bool isCanceled;

  /// Who picked each of the poll's options, index for index. A missing or
  /// empty entry draws no names.
  final List<List<String>> names;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ChatPlanItem &&
          other.title == title &&
          other.time == time &&
          other.location == location &&
          other.movedFrom == movedFrom &&
          other.isCanceled == isCanceled &&
          other.names.length == names.length &&
          [
            for (var i = 0; i < names.length; i++)
              listEquals(other.names[i], names[i]),
          ].every((same) => same);

  @override
  int get hashCode => Object.hash(
    title,
    time,
    location,
    movedFrom,
    isCanceled,
    Object.hashAll([for (final list in names) Object.hashAll(list)]),
  );
}
