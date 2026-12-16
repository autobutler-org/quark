import 'package:flutter/foundation.dart';

/// One person's calendar color (#4838), as `CalendarPersonColors` lists it:
/// the color the calendar draws their events in when nobody picked one.
@immutable
class CalendarPersonColorItem {
  /// Creates the item for [username].
  const CalendarPersonColorItem({
    required this.username,
    required this.colorIndex,
    this.isYou = false,
  });

  /// The account's username.
  final String username;

  /// Which of `QuarkTokens.eventColors` their events take.
  final int colorIndex;

  /// Whether this is the signed-in account.
  final bool isYou;

  @override
  bool operator ==(Object other) =>
      other is CalendarPersonColorItem &&
      other.username == username &&
      other.colorIndex == colorIndex &&
      other.isYou == isYou;

  @override
  int get hashCode => Object.hash(username, colorIndex, isYou);
}
