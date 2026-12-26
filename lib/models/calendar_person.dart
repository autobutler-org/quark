/// An account a calendar event can be for, as `/api/v1/calendar/people`
/// lists it (#4833), with its calendar color (#4838): the index into
/// `QuarkTokens.eventColors` its events are drawn in when nobody gave them
/// a color of their own. [avatarUpdatedAt] is the version of their profile
/// picture, null without one, for the avatars on the event form (#4835).
class CalendarPerson {
  const CalendarPerson({
    required this.id,
    required this.username,
    this.colorIndex = 0,
    this.colorChosen = false,
    this.avatarUpdatedAt,
  });

  factory CalendarPerson.fromJson(Map<String, dynamic> json) => CalendarPerson(
    id: json['id'] as int,
    username: json['username'] as String,
    colorIndex: json['colorIndex'] as int? ?? 0,
    colorChosen: json['colorChosen'] as bool? ?? false,
    avatarUpdatedAt: json['avatarUpdatedAt'] as int?,
  );

  final int id;
  final String username;

  /// The account's calendar color.
  final int colorIndex;

  /// Whether the account picked [colorIndex] itself, rather than having the
  /// one its place in the order accounts were made gave it.
  final bool colorChosen;

  /// The profile picture's version, or null when the account has none.
  final int? avatarUpdatedAt;

  /// This person with [colorIndex] as a color they chose.
  CalendarPerson withColor(int colorIndex) => CalendarPerson(
    id: id,
    username: username,
    colorIndex: colorIndex,
    colorChosen: true,
    avatarUpdatedAt: avatarUpdatedAt,
  );
}
