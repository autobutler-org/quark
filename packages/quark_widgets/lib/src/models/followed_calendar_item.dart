import 'package:flutter/foundation.dart';

/// A calendar someone else keeps that the household follows from its link
/// (#4885), as the Sync dialog lists it.
@immutable
class FollowedCalendarItem {
  /// Creates the calendar [id] called [name].
  const FollowedCalendarItem({
    required this.id,
    required this.name,
    this.colorIndex = 0,
    this.visible = true,
    this.lastUpdated,
    this.failing = false,
  });

  /// The followed calendar's id.
  final int id;

  /// What the calendar is called.
  final String name;

  /// Which of `QuarkTokens.eventColors` its events are drawn in.
  final int colorIndex;

  /// Whether the signed-in account shows its events.
  final bool visible;

  /// When it was last read successfully, local time, or null before the
  /// first good read.
  final DateTime? lastUpdated;

  /// Whether its last read failed: since [lastUpdated], it could not be
  /// reached.
  final bool failing;

  @override
  bool operator ==(Object other) =>
      other is FollowedCalendarItem &&
      other.id == id &&
      other.name == name &&
      other.colorIndex == colorIndex &&
      other.visible == visible &&
      other.lastUpdated == lastUpdated &&
      other.failing == failing;

  @override
  int get hashCode =>
      Object.hash(id, name, colorIndex, visible, lastUpdated, failing);
}
