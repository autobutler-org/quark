import 'package:flutter/foundation.dart';

/// One photo in the trash as `TrashedPhotoGrid` shows it: a name, how long ago
/// it was deleted, and how long it has left before the trash empties it.
///
/// The package's own view of a trashed photo, so no widget imports the app's
/// trash model. The controller works the days out, so the widget never reads
/// a clock.
@immutable
class TrashedPhotoItem {
  /// Creates a trashed photo.
  const TrashedPhotoItem({
    required this.id,
    required this.name,
    required this.deletedDaysAgo,
    this.daysLeft,
  });

  /// The photo's stable identifier, and what callbacks are matched on.
  final String id;

  /// The photo's file name.
  final String name;

  /// Whole days since it was deleted: zero for today.
  final int deletedDaysAgo;

  /// Whole days until the trash deletes it for good, or null when the trash
  /// keeps it with no expiry.
  final int? daysLeft;

  /// When it was deleted, as a phrase: "Deleted today", "Deleted yesterday",
  /// "Deleted 4 days ago".
  String get deletedLabel => switch (deletedDaysAgo) {
    <= 0 => 'Deleted today',
    1 => 'Deleted yesterday',
    final days => 'Deleted $days days ago',
  };

  /// How long it has left, as a phrase ("1 day left", "27 days left"), or
  /// null with no expiry.
  String? get daysLeftLabel {
    final days = daysLeft;
    if (days == null) return null;
    return days == 1 ? '1 day left' : '$days days left';
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is TrashedPhotoItem &&
          other.id == id &&
          other.name == name &&
          other.deletedDaysAgo == deletedDaysAgo &&
          other.daysLeft == daysLeft;

  @override
  int get hashCode => Object.hash(id, name, deletedDaysAgo, daysLeft);
}
