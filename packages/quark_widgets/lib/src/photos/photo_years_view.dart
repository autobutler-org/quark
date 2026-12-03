import 'package:material_ui/material_ui.dart';

import '../models/photo_item.dart';
import '../models/photo_timeline_month.dart';
import '../theme/quark_tokens.dart';
import 'photo_timeline/photo_timeline_status_sliver.dart';
import 'photo_years_view/photo_year_tile.dart';

/// A photo library zoomed all the way out: one cover tile per year with how
/// many photos it holds, as a sliver (#4173).
///
/// Built from the library's [months] in grid order, so it needs only the
/// month counts and whichever photos are on hand, not every page: a year's
/// cover is the first photo any of its months has loaded, and a year with
/// none loaded is a plain card. Consecutive months of the same year make one
/// tile, so under a date sort every year has exactly one.
///
/// Tapping a year calls [onYearTap], for the caller to zoom in to the months
/// at that year. A sliver so it shares a `CustomScrollView` the way
/// `PhotoGrid` does, and the same states come first, in the same order:
/// [isLoading] with no months shows a spinner, then [error], then
/// [emptyState] when there are no photos.
///
/// Key prefixes: `photo_years_view` on the grid, `photo_year_<year>` on each
/// tile.
///
/// ```dart
/// CustomScrollView(
///   slivers: [
///     PhotoYearsView(
///       months: controller.timeline,
///       crossAxisCount: 3,
///       emptyState: const Text('No photos yet'),
///       thumbnailBuilder: (context, photo) => Image.network(urlFor(photo)),
///       onYearTap: (year) => controller.zoomToMonths(year),
///     ),
///   ],
/// );
/// ```
class PhotoYearsView extends StatelessWidget {
  /// Creates the years of [months].
  const PhotoYearsView({
    required this.months,
    required this.crossAxisCount,
    required this.emptyState,
    required this.thumbnailBuilder,
    required this.onYearTap,
    this.isLoading = false,
    this.error,
    super.key,
  });

  /// The library's months in grid order, with their counts and the photos
  /// on hand.
  final List<PhotoTimelineMonth> months;

  /// How many year tiles fit across a row.
  final int crossAxisCount;

  /// What fills the space when there are no photos and nothing is loading.
  final Widget emptyState;

  /// Builds a year's cover inside its tile.
  final Widget Function(BuildContext context, PhotoItem item) thumbnailBuilder;

  /// Called with the year whose tile was tapped.
  final ValueChanged<int> onYearTap;

  /// Whether the first load is in flight. Shows a spinner only while there
  /// are no months, so a refresh keeps the years on screen.
  final bool isLoading;

  /// A user-facing message for a load that failed, or null.
  final String? error;

  @override
  Widget build(BuildContext context) {
    final years = <({int year, int count, PhotoItem? cover})>[];
    for (final month in months) {
      if (month.count == 0) continue;
      final cover = month.photos.firstOrNull;
      final last = years.lastOrNull;
      if (last != null && last.year == month.year) {
        years.last = (
          year: last.year,
          count: last.count + month.count,
          cover: last.cover ?? cover,
        );
      } else {
        years.add((year: month.year, count: month.count, cover: cover));
      }
    }
    final status = PhotoTimelineStatusSliver.of(
      isEmpty: years.isEmpty,
      isLoading: isLoading,
      error: error,
      emptyState: emptyState,
    );
    if (status != null) return status;

    final gap = QuarkTokens.of(context).spacingSm;
    return SliverPadding(
      padding: EdgeInsets.all(gap),
      sliver: SliverGrid(
        key: const ValueKey('photo_years_view'),
        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: crossAxisCount,
          crossAxisSpacing: gap,
          mainAxisSpacing: gap,
        ),
        delegate: SliverChildBuilderDelegate((context, i) {
          final (:year, :count, :cover) = years[i];
          return PhotoYearTile(
            key: ValueKey('photo_year_$year'),
            year: year,
            count: count,
            cover: cover,
            thumbnailBuilder: thumbnailBuilder,
            onTap: () => onYearTap(year),
          );
        }, childCount: years.length),
      ),
    );
  }
}
