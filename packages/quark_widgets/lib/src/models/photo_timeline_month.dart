import 'package:flutter/foundation.dart';

import '../calendar/calendar_labels.dart';
import 'photo_item.dart';

/// One month of a photo library, as the timeline widgets draw it: when it is,
/// how many photos it holds, and whichever of them the caller has on hand.
///
/// A list of these, in the grid's order, is the library's timeline. Months
/// are counts rather than photo lists, so a library of tens of thousands of
/// photos can be scrubbed and zoomed out without loading every page: the
/// caller fills [photos] with what it has loaded, and the widgets draw a
/// placeholder for the rest. The month's photos follow the previous month's
/// in the grid, so the month at timeline index `i` starts at the sum of the
/// counts before it.
///
/// Used by `PhotoTimelineScrubber`, `PhotoYearsView` and `PhotoMonthsView`.
@immutable
class PhotoTimelineMonth {
  /// Creates the month [month] of [year] holding [count] photos.
  const PhotoTimelineMonth({
    required this.year,
    required this.month,
    required this.count,
    this.photos = const [],
    this.startIndex,
  }) : assert(month >= 1 && month <= 12, 'month runs from 1 to 12');

  /// The calendar year, such as 2025.
  final int year;

  /// The calendar month, 1 for January to 12 for December.
  final int month;

  /// How many photos the month holds, loaded or not.
  final int count;

  /// The month's photos the caller has on hand, in grid order, for covers
  /// and previews. May be fewer than [count], or empty.
  final List<PhotoItem> photos;

  /// The index of this month's first photo across the timeline, when the
  /// caller sets it so repeated months (such as Quark then device photos in
  /// All photos) jump to the exact section tapped.
  final int? startIndex;

  /// Unique within a timeline that visits each month once: `2025-03`. The
  /// suffix of every key the timeline widgets give a month.
  String get id => '$year-${month.toString().padLeft(2, '0')}';

  /// The month as a reader says it: "March 2025".
  String get label => '${CalendarLabels.month(month)} $year';

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PhotoTimelineMonth &&
          other.year == year &&
          other.month == month &&
          other.count == count &&
          other.startIndex == startIndex &&
          listEquals(other.photos, photos);

  @override
  int get hashCode =>
      Object.hash(year, month, count, startIndex, Object.hashAll(photos));
}
