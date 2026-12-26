/// A calendar someone else keeps that the household follows from its link
/// (#4882), as `GET /api/v1/calendar/followed` lists it.
///
/// Its events come back with the household's own, read-only, carrying its
/// [id] as their `calendarId`. Whether the signed-in account shows them is
/// not here: that is the account's own setting (#4885).
class FollowedCalendar {
  const FollowedCalendar({
    required this.id,
    required this.name,
    this.colorIndex = 0,
    this.lastFetchedAt,
    this.lastError = '',
    this.mine = false,
  });

  factory FollowedCalendar.fromJson(Map<String, dynamic> json) =>
      FollowedCalendar(
        id: json['id'] as int,
        name: json['name'] as String? ?? '',
        colorIndex: json['colorIndex'] as int? ?? 0,
        lastFetchedAt: switch (json['lastFetchedAt']) {
          final String at => DateTime.tryParse(at)?.toLocal(),
          _ => null,
        },
        lastError: json['lastError'] as String? ?? '',
        mine: json['mine'] as bool? ?? false,
      );

  final int id;
  final String name;

  /// Which of `QuarkTokens.eventColors` its events are drawn in.
  final int colorIndex;

  /// The last good read, local time, or null before one.
  final DateTime? lastFetchedAt;

  /// Why the last read failed, empty after a good one. For logs: the row
  /// only says that it failed, and since when.
  final String lastError;

  /// Whether the signed-in account followed it.
  final bool mine;

  /// Whether its last read failed.
  bool get failing => lastError.isNotEmpty;
}
