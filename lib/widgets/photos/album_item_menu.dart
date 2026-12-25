import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The menu on a photo while an album is showing: add it to another album,
/// and take it out of this one when the album allows that. The tile's
/// `more_vert` button, a right-click and a long press all open it, at the
/// pointer, the way a row's menu opens in Files (#2245, #2260).
///
/// Leave [onRemoveFromFavorites] and [onRemoveFromAlbum] null to hide them:
/// only Favorites offers the first, only a user album the second, since the
/// Quark fills other system albums itself (#992). [onMakeCover] is likewise
/// only an ordinary album's: Favorites, the inbox and a collection have no
/// cover choice (#4194).
///
/// The menu closes before an entry fires, so the next sheet or dialog opens
/// over the page rather than over the menu.
///
/// [onComments] is only a shared album's: an album nobody else sees has
/// nobody to talk to (#4182).
///
/// Key prefixes: `album_item_action_comments`, `album_item_action_add`,
/// `album_item_action_cover`,
/// `album_item_action_unfavorite` and `album_item_action_remove` on the
/// entries.
@immutable
class AlbumItemMenu {
  /// Creates the menu.
  const AlbumItemMenu({
    required this.onAddToAnotherAlbum,
    this.onComments,
    this.onMakeCover,
    this.onRemoveFromFavorites,
    this.onRemoveFromAlbum,
  });

  /// Opens the album picker for this photo.
  final VoidCallback onAddToAnotherAlbum;

  /// Opens the photo's comments and reactions.
  final VoidCallback? onComments;

  /// Makes the photo the album's cover.
  final VoidCallback? onMakeCover;

  /// Un-stars the photo, which takes it out of Favorites.
  final VoidCallback? onRemoveFromFavorites;

  /// Takes the photo out of this album.
  final VoidCallback? onRemoveFromAlbum;

  /// Opens the menu at [globalPosition].
  Future<void> showAt(BuildContext context, Offset globalPosition) {
    final onComments = this.onComments;
    final onMakeCover = this.onMakeCover;
    final onRemoveFromFavorites = this.onRemoveFromFavorites;
    final onRemoveFromAlbum = this.onRemoveFromAlbum;
    return showQuarkMenu(
      context,
      position: globalPosition,
      entries: [
        if (onComments != null)
          QuarkMenuEntry(
            key: const ValueKey('album_item_action_comments'),
            label: 'Comments',
            icon: QuarkIcons.forum_outlined,
            onSelected: onComments,
          ),
        QuarkMenuEntry(
          key: const ValueKey('album_item_action_add'),
          label: 'Add to another album',
          icon: QuarkIcons.photo_album_outlined,
          onSelected: onAddToAnotherAlbum,
        ),
        if (onMakeCover != null)
          QuarkMenuEntry(
            key: const ValueKey('album_item_action_cover'),
            label: 'Make cover photo',
            icon: QuarkIcons.album_cover,
            onSelected: onMakeCover,
          ),
        if (onRemoveFromFavorites != null)
          QuarkMenuEntry(
            key: const ValueKey('album_item_action_unfavorite'),
            label: 'Remove from favorites',
            icon: QuarkIcons.star,
            onSelected: onRemoveFromFavorites,
          ),
        if (onRemoveFromAlbum != null)
          QuarkMenuEntry(
            key: const ValueKey('album_item_action_remove'),
            label: 'Remove from album',
            icon: QuarkIcons.remove_circle_outline,
            destructive: true,
            onSelected: onRemoveFromAlbum,
          ),
      ],
    );
  }
}
