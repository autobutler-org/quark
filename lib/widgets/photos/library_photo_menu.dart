import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The menu on a Quark photo in the library, outside any album (#2276): the
/// single-photo actions the image viewer offers, minus the ones that only
/// mean something there (Info, Rotate) or in an album (Remove from album).
///
/// The tile's `more_vert` button and a right-click open it at the pointer. A
/// long press stays selection, as it always has in the library.
///
/// A HEIC photo also offers the format **Download** does not save (#4188):
/// **Download as JPEG**, a copy the other side can open, or the original
/// when Settings makes Download convert.
///
/// **Copy** puts the image on the system clipboard; **Duplicate** makes a
/// second file on the Quark (#3436).
///
/// Key prefix: `library_photo_action_<action>` on the entries.
@immutable
class LibraryPhotoMenu {
  /// Creates the menu.
  const LibraryPhotoMenu({
    required this.isFavorite,
    required this.onAddToAlbum,
    required this.onToggleFavorite,
    required this.onDownload,
    required this.onShare,
    this.onCopy,
    required this.copyUnavailableReason,
    this.onDuplicate,
    required this.onDelete,
    this.otherFormatDownload,
  });

  /// Whether the photo is starred, which words the favorite entry.
  final bool isFavorite;
  final VoidCallback onAddToAlbum;
  final VoidCallback onToggleFavorite;
  final VoidCallback onDownload;

  /// The entry beside Download that saves a HEIC photo in the format Download
  /// does not (#4188): "Download as JPEG", or the original when Download
  /// already converts. Null leaves it out, as for every other format.
  final ({String label, VoidCallback onSelected})? otherFormatDownload;
  final VoidCallback onShare;

  /// Copies the photo to the system clipboard (#3436), or null to leave the
  /// entry out, as for a video (#3428).
  final VoidCallback? onCopy;

  /// Why the clipboard cannot take a photo here, or null when it can. While
  /// set, the Copy entry is disabled.
  final String? copyUnavailableReason;

  /// Duplicates the photo on the Quark, beside the original, or null to
  /// leave the entry out, as for a video (#3428).
  final VoidCallback? onDuplicate;
  final VoidCallback onDelete;

  /// Opens the menu at [globalPosition].
  Future<void> showAt(BuildContext context, Offset globalPosition) {
    final otherFormatDownload = this.otherFormatDownload;
    return showQuarkMenu(
      context,
      position: globalPosition,
      entries: [
        QuarkMenuEntry(
          key: const ValueKey('library_photo_action_add_to_album'),
          label: 'Add to album',
          icon: QuarkIcons.photo_album_outlined,
          onSelected: onAddToAlbum,
        ),
        QuarkMenuEntry(
          key: const ValueKey('library_photo_action_favorite'),
          label: isFavorite ? 'Unfavorite' : 'Favorite',
          icon: isFavorite ? QuarkIcons.star : QuarkIcons.star_border,
          onSelected: onToggleFavorite,
        ),
        QuarkMenuEntry(
          key: const ValueKey('library_photo_action_download'),
          label: 'Download',
          icon: QuarkIcons.download_outlined,
          onSelected: onDownload,
        ),
        if (otherFormatDownload != null)
          QuarkMenuEntry(
            key: const ValueKey('library_photo_action_download_other_format'),
            label: otherFormatDownload.label,
            icon: QuarkIcons.download_outlined,
            onSelected: otherFormatDownload.onSelected,
          ),
        QuarkMenuEntry(
          key: const ValueKey('library_photo_action_share'),
          label: 'Share…',
          icon: QuarkIcons.share_outlined,
          onSelected: onShare,
        ),
        if (onCopy != null)
          QuarkMenuEntry(
            key: const ValueKey('library_photo_action_copy'),
            label: 'Copy',
            icon: QuarkIcons.content_copy,
            onSelected: copyUnavailableReason == null ? onCopy : null,
          ),
        if (onDuplicate != null)
          QuarkMenuEntry(
            key: const ValueKey('library_photo_action_duplicate'),
            label: 'Duplicate',
            icon: QuarkIcons.duplicate,
            onSelected: onDuplicate,
          ),
        const QuarkMenuEntry.divider(),
        QuarkMenuEntry(
          key: const ValueKey('library_photo_action_delete'),
          label: 'Delete',
          icon: QuarkIcons.delete_outline,
          destructive: true,
          onSelected: onDelete,
        ),
      ],
    );
  }
}
