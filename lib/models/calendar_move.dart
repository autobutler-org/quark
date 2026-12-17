import 'package:quark/models/calendar_event.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Which occurrences of a repeating event a move changes (#3215).
///
/// Alias for [CalendarSeriesScope], shared across move, edit, and delete
/// (#4818).
typedef CalendarMoveScope = CalendarSeriesScope;

/// The series after a move, and the one-off or new series when the move
/// created one.
class CalendarMoveResult {
  /// A move that left [series] as stored and created [created], if it did.
  const CalendarMoveResult({required this.series, this.created});

  /// The original series after the move.
  final CalendarEvent series;

  /// The one-off or the new series. Null when the whole series moved.
  final CalendarEvent? created;
}

/// The series after a scoped update or delete, plus the one-off or new series
/// when the change created one (#4816, #4818).
///
/// [series] is null when the operation deleted the series itself.
class CalendarOccurrenceChange {
  /// Creates a change leaving [series] (when still stored) and [created] (when
  /// a one-off or split series was created).
  const CalendarOccurrenceChange({this.series, this.created});

  factory CalendarOccurrenceChange.fromJson(Map<String, dynamic> json) =>
      CalendarOccurrenceChange(
        series: switch (json['series']) {
          final Map<String, dynamic> raw => CalendarEvent.fromJson(raw),
          _ => null,
        },
        created: switch (json['created']) {
          final Map<String, dynamic> raw => CalendarEvent.fromJson(raw),
          _ => null,
        },
      );

  /// The original series after the change, or null when it was deleted.
  final CalendarEvent? series;

  /// The one-off or the new series created by the change, or null.
  final CalendarEvent? created;
}
