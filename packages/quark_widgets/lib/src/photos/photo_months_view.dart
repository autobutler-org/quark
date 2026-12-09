import 'package:flutter/rendering.dart';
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
/// Every row is the same height, so its [PhotoMonthsViewState] can
/// [PhotoMonthsViewState.jumpToMonth] a month whose row was never built, as
/// a tap on a year in `PhotoYearsView` asks (#4494). [onMonthShown] is
/// called after a frame with each month whose row it built, for a caller
/// whose months are not all loaded to fetch their first photos.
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
class PhotoMonthsView extends StatefulWidget {
  /// Creates the months of [months].
  const PhotoMonthsView({
    required this.months,
    required this.crossAxisCount,
    required this.emptyState,
    required this.thumbnailBuilder,
    required this.onMonthTap,
    this.onMonthShown,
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

  /// Called after a frame with each month whose row it built: the months
  /// scrolled into view, or near it. Null asks for nothing.
  final ValueChanged<PhotoTimelineMonth>? onMonthShown;

  /// Whether the first load is in flight. Shows a spinner only while there
  /// are no months, so a refresh keeps the rows on screen.
  final bool isLoading;

  /// A user-facing message for a load that failed, or null.
  final String? error;

  @override
  State<PhotoMonthsView> createState() => PhotoMonthsViewState();
}

/// The state of a [PhotoMonthsView], which can scroll it to any month.
class PhotoMonthsViewState extends State<PhotoMonthsView> {
  final Set<PhotoTimelineMonth> _pendingShown = {};

  List<PhotoTimelineMonth> get _shown => [
    for (final month in widget.months)
      if (month.count > 0) month,
  ];

  void _monthBuilt(PhotoTimelineMonth month) {
    if (widget.onMonthShown == null) return;
    if (_pendingShown.isEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final shown = [..._pendingShown];
        _pendingShown.clear();
        if (!mounted) return;
        final onMonthShown = widget.onMonthShown;
        if (onMonthShown == null) return;
        shown.forEach(onMonthShown);
      });
    }
    _pendingShown.add(month);
  }

  @override
  void dispose() {
    _pendingShown.clear();
    super.dispose();
  }

  /// Scrolls the scroll view holding the view so the first row of [year],
  /// or of [month] in that year, is at the top. When [startIndex] is given,
  /// jumps to the row whose timeline range contains it, disambiguating months
  /// or years that repeat. Does nothing before the rows have been laid out,
  /// while showing an error, or for a month with no row.
  void jumpToMonth({required int year, int? month, int? startIndex}) {
    if (widget.error != null) return;
    final shown = _shown;
    var row = -1;
    if (startIndex != null) {
      var offset = 0;
      for (var i = 0; i < shown.length; i++) {
        final m = shown[i];
        final start = m.startIndex ?? offset;
        if (startIndex >= start && startIndex < start + m.count) {
          row = i;
          break;
        }
        offset = start + m.count;
      }
    }
    if (row < 0) {
      row = shown.indexWhere(
        (m) => m.year == year && (month == null || m.month == month),
      );
    }
    final sliver = context.findRenderObject();
    final position = Scrollable.maybeOf(context)?.position;
    if (row < 0 || sliver is! RenderSliver || position == null) return;
    final geometry = sliver.geometry;
    final viewport = RenderAbstractViewport.maybeOf(sliver);
    if (geometry == null || viewport == null) return;
    // Every row is the prototype's height, so the list's extent splits
    // evenly between them.
    final rowExtent = geometry.scrollExtent / shown.length;
    final offset =
        viewport.getOffsetToReveal(sliver, 0).offset + row * rowExtent;
    position.jumpTo(
      offset.clamp(position.minScrollExtent, position.maxScrollExtent),
    );
  }

  @override
  Widget build(BuildContext context) {
    final PhotoMonthsView(:crossAxisCount, :thumbnailBuilder, :onMonthTap) =
        widget;
    final shown = _shown;
    final status = PhotoTimelineStatusSliver.of(
      isEmpty: shown.isEmpty,
      isLoading: widget.isLoading,
      error: widget.error,
      emptyState: widget.emptyState,
    );
    if (status != null) return status;

    final seen = <String, int>{};
    final occurrences = [
      for (final month in shown)
        seen.update(month.id, (n) => n + 1, ifAbsent: () => 0),
    ];

    return SliverPrototypeExtentList(
      key: const ValueKey('photo_months_view'),
      // Rows differ only in what they hold, never in height.
      prototypeItem: PhotoMonthRow(
        month: const PhotoTimelineMonth(year: 2000, month: 1, count: 0),
        slots: crossAxisCount,
        thumbnailBuilder: thumbnailBuilder,
        onTap: () {},
      ),
      delegate: SliverChildBuilderDelegate((context, i) {
        final month = shown[i];
        final occurrence = occurrences[i];
        _monthBuilt(month);
        return PhotoMonthRow(
          key: ValueKey(
            occurrence == 0
                ? 'photo_month_${month.id}'
                : 'photo_month_${month.id}_$occurrence',
          ),
          month: month,
          slots: crossAxisCount,
          thumbnailBuilder: thumbnailBuilder,
          onTap: () => onMonthTap(month),
        );
      }, childCount: shown.length),
    );
  }
}
