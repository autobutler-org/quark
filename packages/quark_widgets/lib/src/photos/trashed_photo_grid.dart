import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../core/quark_loader.dart';
import '../models/trashed_photo_item.dart';
import '../theme/quark_tokens.dart';
import 'trashed_photo_grid/trashed_photo_tile.dart';

/// The photos in the trash as a grid sliver, each with its thumbnail, when it
/// was deleted, how long it has left, and Restore and Delete forever
/// buttons: the Photos page's Recently deleted view (#4180).
///
/// Holds nothing. The photos, which are busy, and the loading, error and
/// empty states come in; a restore or delete goes out with the photo's id,
/// and the caller decides whether to ask first. While a photo's id is in
/// [busyIds] its buttons are disabled, so a second tap cannot send a second
/// request.
///
/// A sliver, so it sits in a `CustomScrollView` or `QuarkSplitView`'s
/// slivers beside the rest of a page.
///
/// Key prefixes: `trashed_photo_grid_loading` on the loader, and from each
/// cell `trashed_photo_tile_<id>`, `trashed_photo_restore_<id>` and
/// `trashed_photo_delete_<id>`.
///
/// ```dart
/// TrashedPhotoGrid(
///   photos: controller.photos,
///   crossAxisCount: 4,
///   isLoading: controller.isLoading,
///   error: controller.error == null ? null : Errors.message(...),
///   busyIds: controller.busyIds,
///   thumbnailBuilder: (context, photo) => thumbnailFor(photo.id),
///   onRestore: controller.restore,
///   onDeleteForever: confirmAndDelete,
///   emptyState: const EmptyStateWidget(...),
/// );
/// ```
class TrashedPhotoGrid extends StatelessWidget {
  /// Creates the grid over [photos].
  const TrashedPhotoGrid({
    required this.photos,
    required this.crossAxisCount,
    required this.thumbnailBuilder,
    required this.onRestore,
    required this.onDeleteForever,
    this.emptyState = const SizedBox.shrink(),
    this.busyIds = const {},
    this.isLoading = false,
    this.error,
    super.key,
  });

  /// The trashed photos, in display order.
  final List<TrashedPhotoItem> photos;

  /// How many cells across, at most: fewer when a cell would be narrower
  /// than [minCellWidth].
  final int crossAxisCount;

  /// The narrowest a cell gets: room for its two buttons' 48dp tap targets
  /// side by side.
  static const double minCellWidth = 112;

  /// Builds a photo's thumbnail. The app loads it from the Quark; the gallery
  /// draws a placeholder.
  final Widget Function(BuildContext context, TrashedPhotoItem photo)
  thumbnailBuilder;

  /// Called with the id of a photo whose Restore button was tapped.
  final ValueChanged<String> onRestore;

  /// Called with the id of a photo whose Delete forever button was tapped.
  final ValueChanged<String> onDeleteForever;

  /// Shown, filling the rest of the view, when there are no photos and no
  /// load or error.
  final Widget emptyState;

  /// The ids of the photos a restore or delete is running for.
  final Set<String> busyIds;

  /// Whether the photos are loading. With none on hand it shows a
  /// `QuarkLoader`; with some, they stay.
  final bool isLoading;

  /// A user-facing message for a load that failed, or null.
  final String? error;

  @override
  Widget build(BuildContext context) {
    final error = this.error;
    if (isLoading && photos.isEmpty) {
      return const SliverFillRemaining(
        hasScrollBody: false,
        child: Center(
          child: QuarkLoader(key: ValueKey('trashed_photo_grid_loading')),
        ),
      );
    }
    if (error != null) {
      return SliverFillRemaining(
        hasScrollBody: false,
        child: Center(child: Text(error, textAlign: TextAlign.center)),
      );
    }
    if (photos.isEmpty) {
      return SliverFillRemaining(hasScrollBody: false, child: emptyState);
    }

    final tokens = QuarkTokens.of(context);
    final gap = tokens.spacingSm;
    return SliverPadding(
      padding: EdgeInsets.all(gap),
      // A square thumbnail with its labels under it, at any width.
      sliver: SliverLayoutBuilder(
        builder: (context, constraints) {
          final extent = constraints.crossAxisExtent;
          // Fewer columns than asked when a cell would be too narrow for its
          // two buttons' tap targets.
          final columns = math.max(
            1,
            math.min(crossAxisCount, (extent + gap) ~/ (minCellWidth + gap)),
          );
          final cell = (extent - gap * (columns - 1)) / columns;
          return SliverGrid(
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: columns,
              crossAxisSpacing: gap,
              mainAxisSpacing: gap,
              mainAxisExtent: cell + TrashedPhotoTile.labelsHeight(context),
            ),
            delegate: SliverChildBuilderDelegate(childCount: photos.length, (
              context,
              index,
            ) {
              final photo = photos[index];
              final busy = busyIds.contains(photo.id);
              return TrashedPhotoTile(
                photo: photo,
                thumbnail: thumbnailBuilder(context, photo),
                onRestore: busy ? null : () => onRestore(photo.id),
                onDeleteForever: busy ? null : () => onDeleteForever(photo.id),
              );
            }),
          );
        },
      ),
    );
  }
}
