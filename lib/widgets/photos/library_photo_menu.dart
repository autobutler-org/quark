import 'package:material_ui/material_ui.dart';
import 'package:quark/utils/shared_library_copy.dart';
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
/// A photo whose Download can lose its location also offers the other choice
/// for that one download (#4496): **Download with location** while Settings
/// removes it, **Download without location** while it keeps it.
///
/// **Copy** puts the image on the system clipboard; **Duplicate** makes a
/// second file on the Quark (#3436).
///
/// While the household has a shared library (#4181), **Add to shared
/// library** or **Remove from shared library** moves the photo there or back.
///
/// A tile standing for a stack, a burst or a RAW+JPEG pair (#4184), passes
/// [stackCount] and the stack's actions. The menu then opens with a line
/// saying the actions below it reach the photo shown only, and closes with
/// the stack's own: **Expand** or **Collapse**, **Show on the stack** for an
/// open stack's other photos, **Select all in stack**, **Unstack**, and
/// **Review duplicates**, where extra frames are deleted.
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
    this.inSharedLibrary = false,
    this.onToggleSharedLibrary,
    required this.onDelete,
    this.otherFormatDownload,
    this.locationDownload,
    this.stackCount = 0,
    this.stackExpanded = false,
    this.onToggleStack,
    this.onChoosePick,
    this.onSelectAllInStack,
    this.onUnstack,
    this.onReviewDuplicates,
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

  /// The entry beside Download that saves this one photo with the other
  /// location choice (#4496): "Download with location" or "Download without
  /// location". Null leaves it out, as for a file whose location cannot be
  /// removed.
  final ({String label, VoidCallback onSelected})? locationDownload;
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

  /// Whether the photo is in the shared library, which words
  /// [onToggleSharedLibrary]'s entry Remove from shared library.
  final bool inSharedLibrary;

  /// Moves the photo into the shared library, or out when [inSharedLibrary].
  /// Null leaves the entry out, as while there is no shared library.
  final VoidCallback? onToggleSharedLibrary;

  /// How many photos the stack the tile stands for holds, or 0 for a photo
  /// in none, which leaves every stack entry out.
  final int stackCount;

  /// Whether that stack is open, which words the expand entry.
  final bool stackExpanded;

  /// Opens or folds the stack.
  final VoidCallback? onToggleStack;

  /// Makes this photo the one the stack's tile shows, or null for the photo
  /// it already shows.
  final VoidCallback? onChoosePick;

  /// Selects every photo of the stack.
  final VoidCallback? onSelectAllInStack;

  /// Shows the stack's photos separately from now on.
  final VoidCallback? onUnstack;

  /// Opens the duplicates review, where extra frames are deleted, or null
  /// to leave the entry out.
  final VoidCallback? onReviewDuplicates;

  /// Opens the menu at [globalPosition].
  Future<void> showAt(BuildContext context, Offset globalPosition) {
    final otherFormatDownload = this.otherFormatDownload;
    final locationDownload = this.locationDownload;
    return showQuarkMenu(
      context,
      position: globalPosition,
      entries: [
        if (stackCount > 1) ...[
          QuarkMenuEntry(
            key: const ValueKey('library_photo_action_stack_note'),
            label: stackExpanded
                ? 'Actions below are for this photo only'
                : 'Actions below are for the photo shown, '
                      'not all $stackCount',
            icon: QuarkIcons.info_outline,
            // A note, not an action: shown disabled.
            onSelected: null,
          ),
          const QuarkMenuEntry.divider(),
        ],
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
        if (locationDownload != null)
          QuarkMenuEntry(
            key: const ValueKey('library_photo_action_download_location'),
            label: locationDownload.label,
            icon: QuarkIcons.download_outlined,
            onSelected: locationDownload.onSelected,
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
        if (onToggleSharedLibrary != null)
          QuarkMenuEntry(
            key: const ValueKey('library_photo_action_shared_library'),
            label: SharedLibraryCopy.label(add: !inSharedLibrary),
            icon: inSharedLibrary
                ? QuarkIcons.group_off_outlined
                : QuarkIcons.group_outlined,
            onSelected: onToggleSharedLibrary,
          ),
        if (stackCount > 1) ...[
          const QuarkMenuEntry.divider(),
          QuarkMenuEntry(
            key: const ValueKey('library_photo_action_toggle_stack'),
            label: stackExpanded ? 'Collapse stack' : 'Expand stack',
            icon: stackExpanded
                ? QuarkIcons.unfold_less
                : QuarkIcons.unfold_more,
            onSelected: onToggleStack,
          ),
          if (onChoosePick != null)
            QuarkMenuEntry(
              key: const ValueKey('library_photo_action_choose_pick'),
              label: 'Show on the stack',
              icon: QuarkIcons.photo_stack,
              onSelected: onChoosePick,
            ),
          QuarkMenuEntry(
            key: const ValueKey('library_photo_action_select_stack'),
            label: 'Select all in stack',
            icon: QuarkIcons.check_circle_outline,
            onSelected: onSelectAllInStack,
          ),
          QuarkMenuEntry(
            key: const ValueKey('library_photo_action_unstack'),
            label: 'Unstack',
            icon: QuarkIcons.grid_view,
            onSelected: onUnstack,
          ),
          if (onReviewDuplicates != null)
            QuarkMenuEntry(
              key: const ValueKey('library_photo_action_review_duplicates'),
              label: 'Review duplicates',
              icon: QuarkIcons.content_copy,
              onSelected: onReviewDuplicates,
            ),
        ],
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
