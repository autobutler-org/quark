import '../../models/photo_timeline_month.dart';

/// Where each month of a timeline starts, counted in photos, so a position
/// along a `PhotoTimelineScrubber` maps to a photo and a photo to its month.
///
/// The track is spaced by photo count, not calendar time (#4173): a month
/// takes as much of it as it has photos, so a busy year gets more track.
class PhotoTimelineIndex {
  /// Indexes [all], in grid order. A month without photos takes no track
  /// and is left out.
  PhotoTimelineIndex(List<PhotoTimelineMonth> all)
    : months = [
        for (final month in all)
          if (month.count > 0) month,
      ] {
    var counted = 0;
    for (final month in months) {
      starts.add(counted);
      counted += month.count;
    }
    total = counted;
  }

  /// The months indexed, in grid order, each holding at least one photo.
  final List<PhotoTimelineMonth> months;

  /// The index of each month's first photo, across the whole timeline.
  final List<int> starts = [];

  /// How many photos the timeline holds.
  late final int total;

  /// The index into [months] of the month holding the photo at [photo],
  /// clamped to the timeline. -1 when there are no months.
  int monthAt(int photo) {
    if (months.isEmpty) return -1;
    var low = 0;
    var high = months.length - 1;
    while (low < high) {
      final mid = (low + high + 1) ~/ 2;
      if (starts[mid] <= photo) {
        low = mid;
      } else {
        high = mid - 1;
      }
    }
    return low;
  }

  /// How far along the track the photo at [photo] sits, from 0 to 1.
  double fractionOf(int photo) =>
      total <= 1 ? 0 : (photo.clamp(0, total - 1) / (total - 1));

  /// The photo at [fraction] of the way along the track.
  int photoAt(double fraction) =>
      total <= 1 ? 0 : (fraction.clamp(0.0, 1.0) * (total - 1)).round();

  /// Each year's first month, as the index of its first photo, in grid
  /// order. A year the grid visits twice, as an unsorted list would, is
  /// marked each time.
  List<({int year, int start})> get yearStarts => [
    for (var i = 0; i < months.length; i++)
      if (i == 0 || months[i].year != months[i - 1].year)
        (year: months[i].year, start: starts[i]),
  ];
}
