import 'package:material_ui/material_ui.dart';

import '../models/photo_item.dart';
import '../models/photo_timeline_month.dart';
import 'photo_months_view/photo_month_row.dart';
import 'photo_timeline/photo_timeline_status_sliver.dart';

/// A photo library zoomed out one step: one row of small tiles per month,
/// headed by the month and its count, as a sliver (#4173).
///
/// Built from the library's [months] in grid order, so it needs only the
/// month counts and whichever photos are on hand: each row shows the month's
/// first [crossAxisCount] photos, with a plain card for one not loaded yet.
/// Only the rows on screen are built, however many months there are.
///
/// Tapping a month calls [onMonthTap], for the caller to zoom in to the grid
/// at that month. A sliver so it shares a `CustomScrollView` the way
/// `PhotoGrid` does, and the same states come first, in the same order:
/// [isLoading] with no months shows a spinner, then [error], then
/// [emptyState] when there are no photos. A month with no photos gets no row.
///
/// Key prefixes: `photo_months_view` on the list, `photo_month_<id>` on each
/// row, where the id is `PhotoTimelineMonth.id` (`2025-03`).
///
/// ```dart
/// CustomScrollView(
///   slivers: [
///     PhotoMonthsView(
///       months: controller.timeline,
///       crossAxisCount: 6,
///       emptyState: const Text('No photos yet'),
///       thumbnailBuilder: (context, photo) => Image.network(urlFor(photo)),
///       onMonthTap: (month) => controller.zoomToDays(month),
///     ),
///   ],
/// );
/// ```
class PhotoMonthsView extends StatelessWidget {
  /// Creates the months of [months].
  const PhotoMonthsView({
    required this.months,
    required this.crossAxisCount,
    required this.emptyState,
    required this.thumbnailBuilder,
    required this.onMonthTap,
    this.isLoading = false,
    this.error,
    super.key,
  });

  /// The library's months in grid order, with their counts and the photos
  /// on hand.
  final List<PhotoTimelineMonth> months;

  /// How many small tiles fit across each month's row.
  final int crossAxisCount;

  /// What fills the space when there are no photos and nothing is loading.
  final Widget emptyState;

  /// Builds each photo's thumbnail.
  final Widget Function(BuildContext context, PhotoItem item) thumbnailBuilder;

  /// Called with the month whose row was tapped.
  final ValueChanged<PhotoTimelineMonth> onMonthTap;

  /// Whether the first load is in flight. Shows a spinner only while there
  /// are no months, so a refresh keeps the rows on screen.
  final bool isLoading;

  /// A user-facing message for a load that failed, or null.
  final String? error;

  @override
  Widget build(BuildContext context) {
    final shown = [
      for (final month in months)
        if (month.count > 0) month,
    ];
    final status = PhotoTimelineStatusSliver.of(
      isEmpty: shown.isEmpty,
      isLoading: isLoading,
      error: error,
      emptyState: emptyState,
    );
    if (status != null) return status;

    return SliverList(
      key: const ValueKey('photo_months_view'),
      delegate: SliverChildBuilderDelegate((context, i) {
        final month = shown[i];
        return PhotoMonthRow(
          key: ValueKey('photo_month_${month.id}'),
          month: month,
          slots: crossAxisCount,
          thumbnailBuilder: thumbnailBuilder,
          onTap: () => onMonthTap(month),
        );
      }, childCount: shown.length),
    );
  }
}
