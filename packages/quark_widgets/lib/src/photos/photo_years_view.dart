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
/// [onYearShown] is called after a frame with each year whose tile it
/// built, for a caller whose months are not all loaded to fetch a cover.
///
/// Key prefixes: `photo_years_view` on the grid, `photo_year_<year>` on each
/// tile (or `photo_year_<year>_<n>` if a year repeats).
///
/// ```dart
/// CustomScrollView(
///   slivers: [
///     PhotoYearsView(
///       months: controller.timeline,
///       crossAxisCount: 3,
///       emptyState: const Text('No photos yet'),
///       thumbnailBuilder: (context, photo) => Image.network(urlFor(photo)),
///       onYearTap: (year, startIndex) => controller.zoomToMonths(year),
///     ),
///   ],
/// );
/// ```
class PhotoYearsView extends StatefulWidget {
  /// Creates the years of [months].
  const PhotoYearsView({
    required this.months,
    required this.crossAxisCount,
    required this.emptyState,
    required this.thumbnailBuilder,
    required this.onYearTap,
    this.onYearShown,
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

  /// Called with the year whose tile was tapped and the timeline photo index
  /// where that year's run begins.
  final void Function(int year, int startIndex) onYearTap;

  /// Called after a frame with each year whose tile it built. Null asks for
  /// nothing.
  final ValueChanged<int>? onYearShown;

  /// Whether the first load is in flight. Shows a spinner only while there
  /// are no months, so a refresh keeps the years on screen.
  final bool isLoading;

  /// A user-facing message for a load that failed, or null.
  final String? error;

  @override
  State<PhotoYearsView> createState() => _PhotoYearsViewState();
}

class _PhotoYearsViewState extends State<PhotoYearsView> {
  final Set<int> _pendingShown = {};

  void _yearBuilt(int year) {
    if (widget.onYearShown == null) return;
    if (_pendingShown.isEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final shown = [..._pendingShown];
        _pendingShown.clear();
        if (!mounted) return;
        final onYearShown = widget.onYearShown;
        if (onYearShown == null) return;
        shown.forEach(onYearShown);
      });
    }
    _pendingShown.add(year);
  }

  @override
  void dispose() {
    _pendingShown.clear();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final years =
        <
          ({
            int year,
            int count,
            PhotoItem? cover,
            int startIndex,
            int occurrence,
          })
        >[];
    final seenYears = <int, int>{};
    var offset = 0;
    for (final month in widget.months) {
      if (month.count == 0) continue;
      final monthStart = month.startIndex ?? offset;
      final cover = month.photos.firstOrNull;
      final last = years.lastOrNull;
      if (last != null && last.year == month.year) {
        years.last = (
          year: last.year,
          count: last.count + month.count,
          cover: last.cover ?? cover,
          startIndex: last.startIndex,
          occurrence: last.occurrence,
        );
      } else {
        final occurrence = seenYears.update(
          month.year,
          (n) => n + 1,
          ifAbsent: () => 0,
        );
        years.add((
          year: month.year,
          count: month.count,
          cover: cover,
          startIndex: monthStart,
          occurrence: occurrence,
        ));
      }
      offset = monthStart + month.count;
    }
    final status = PhotoTimelineStatusSliver.of(
      isEmpty: years.isEmpty,
      isLoading: widget.isLoading,
      error: widget.error,
      emptyState: widget.emptyState,
    );
    if (status != null) return status;

    final gap = QuarkTokens.of(context).spacingSm;
    return SliverPadding(
      padding: EdgeInsets.all(gap),
      sliver: SliverGrid(
        key: const ValueKey('photo_years_view'),
        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: widget.crossAxisCount,
          crossAxisSpacing: gap,
          mainAxisSpacing: gap,
        ),
        delegate: SliverChildBuilderDelegate((context, i) {
          final (:year, :count, :cover, :startIndex, :occurrence) = years[i];
          _yearBuilt(year);
          return PhotoYearTile(
            key: ValueKey(
              occurrence == 0
                  ? 'photo_year_$year'
                  : 'photo_year_${year}_$occurrence',
            ),
            year: year,
            count: count,
            cover: cover,
            thumbnailBuilder: widget.thumbnailBuilder,
            onTap: () => widget.onYearTap(year, startIndex),
          );
        }, childCount: years.length),
      ),
    );
  }
}
