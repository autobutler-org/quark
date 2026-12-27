import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../models/trashed_photo_item.dart';
import '../../theme/quark_tokens.dart';

/// One cell of a `TrashedPhotoGrid`: the photo's thumbnail with its Restore
/// and Delete forever buttons in the bottom corners, and under it when it was
/// deleted and how long it has left.
///
/// Key prefixes: `trashed_photo_tile_<id>` on the cell,
/// `trashed_photo_restore_<id>` and `trashed_photo_delete_<id>` on its
/// buttons.
///
/// ```dart
/// TrashedPhotoTile(
///   photo: photo,
///   thumbnail: thumbnailBuilder(context, photo),
///   onRestore: () => restore(photo.id),
///   onDeleteForever: () => deleteForever(photo.id),
/// );
/// ```
class TrashedPhotoTile extends StatelessWidget {
  /// Creates the cell for [photo].
  const TrashedPhotoTile({
    required this.photo,
    required this.thumbnail,
    this.onRestore,
    this.onDeleteForever,
    super.key,
  });

  /// The photo the cell shows.
  final TrashedPhotoItem photo;

  /// The photo's thumbnail, filling the square above the labels.
  final Widget thumbnail;

  /// Puts the photo back. Null disables the button, as while it is busy.
  final VoidCallback? onRestore;

  /// Deletes the photo for good. Null disables the button.
  final VoidCallback? onDeleteForever;

  static const double _labelSize = 11;

  /// How tall the labels under the thumbnail are at the text size in
  /// [context], which a grid adds to the cell's width to size the cell.
  static double labelsHeight(BuildContext context) =>
      40 * MediaQuery.textScalerOf(context).scale(_labelSize) / _labelSize;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final colorScheme = Theme.of(context).colorScheme;
    final muted = TextStyle(
      fontSize: _labelSize,
      color: tokens.mutedForeground,
    );
    final daysLeft = photo.daysLeftLabel;
    // The buttons sit on the photo, so a scrim keeps them readable over a
    // bright one.
    final buttonStyle = IconButton.styleFrom(
      backgroundColor: colorScheme.surface.withValues(alpha: 0.8),
      disabledBackgroundColor: colorScheme.surface.withValues(alpha: 0.5),
      padding: EdgeInsets.zero,
      minimumSize: const Size.square(32),
      fixedSize: const Size.square(32),
    );

    return Column(
      key: ValueKey('trashed_photo_tile_${photo.id}'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: ClipRRect(
            borderRadius: BorderRadius.circular(tokens.radiusSm),
            child: Stack(
              fit: StackFit.expand,
              children: [
                Semantics(label: photo.name, image: true, child: thumbnail),
                Positioned(
                  left: tokens.spacingXs,
                  right: tokens.spacingXs,
                  bottom: tokens.spacingXs,
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      IconButton(
                        key: ValueKey('trashed_photo_restore_${photo.id}'),
                        tooltip: 'Restore',
                        icon: const Icon(QuarkIcons.restore, size: 18),
                        style: buttonStyle,
                        onPressed: onRestore,
                      ),
                      IconButton(
                        key: ValueKey('trashed_photo_delete_${photo.id}'),
                        tooltip: 'Delete forever',
                        icon: const Icon(
                          QuarkIcons.delete_forever_outlined,
                          size: 18,
                        ),
                        color: colorScheme.error,
                        style: buttonStyle,
                        onPressed: onDeleteForever,
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
        SizedBox(
          height: labelsHeight(context),
          child: Padding(
            padding: EdgeInsets.only(top: tokens.spacingXs),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  photo.deletedLabel,
                  style: muted,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                if (daysLeft != null)
                  Text(
                    daysLeft,
                    style: muted,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}
