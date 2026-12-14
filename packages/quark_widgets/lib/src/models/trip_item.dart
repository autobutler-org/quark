import 'package:flutter/foundation.dart';

/// One trip in a [TripList] (#4187): a run of photos taken away from home,
/// already worded by the caller.
@immutable
class TripItem {
  /// Creates an item.
  const TripItem({
    required this.id,
    required this.title,
    required this.subtitle,
    this.hidden = false,
  });

  /// Stable and unique across the list, and what callbacks are matched on.
  final String id;

  /// The trip's name, or the place it went to, or its dates.
  final String title;

  /// The dates and the number of photos, such as "12–19 Jun 2025 · 340
  /// photos".
  final String subtitle;

  /// Whether the person hid the trip, which the row marks.
  final bool hidden;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is TripItem &&
          other.id == id &&
          other.title == title &&
          other.subtitle == subtitle &&
          other.hidden == hidden;

  @override
  int get hashCode => Object.hash(id, title, subtitle, hidden);
}
