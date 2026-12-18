import 'package:flutter/foundation.dart';

/// One day in a reader's week of reading (#4918), for `QuarkReadingWeekBars`:
/// its stable key, short weekday label, and minutes read.
@immutable
class ReadingDayItem {
  /// Describes one day's reading bar.
  const ReadingDayItem({
    required this.key,
    required this.label,
    required this.minutes,
    this.isToday = false,
  });

  /// Stable identifier for keys, e.g. `2026-12-16`.
  final String key;

  /// Short weekday label shown under the bar, e.g. `Mon`.
  final String label;

  /// Whole minutes read on this day; 0 draws a flat baseline.
  final int minutes;

  /// Whether this day is today, highlighted with a stronger label.
  final bool isToday;

  @override
  bool operator ==(Object other) =>
      other is ReadingDayItem &&
      other.key == key &&
      other.label == label &&
      other.minutes == minutes &&
      other.isToday == isToday;

  @override
  int get hashCode => Object.hash(key, label, minutes, isToday);
}
