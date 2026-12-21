import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../layout/quark_bar_icon_button.dart';
import '../layout/quark_bar_menu_button.dart';
import '../theme/quark_tokens.dart';

/// The bar that sits at the bottom of the photo grid while photos are being
/// selected: a count, Add to album, and every other action a single photo
/// has, run on the whole selection (#4154).
///
/// Leaving selection is the top bar's job — the same `FileSelectionBar` close
/// button Files and the trash use — so this bar carries no Cancel (#2311).
///
/// Every action is optional: a null callback leaves it out, Add to album
/// included, for a view whose photos cannot join an album (the private
/// collection, #4487). The favorite action reads Unfavorite when
/// [allFavorites] is true. Archive reads Unarchive when [archived] is true,
/// and Move to private reads Remove from private when [inPrivate] is true:
/// both marks change only the signed-in account's own view (#3499). Share
/// is passed only while the share sheet can take the selection, and Remove
/// from album only where the grid shows an album; [removeFromAlbumLabel]
/// words it, "Remove from favorites" in Favorites.
///
/// [quarkOnlyDisabledReason] disables every action except Add to album and
/// Slideshow, for a selection holding a photo only the phone has, and is the
/// tooltip that says why. Slideshow stays on, because a phone photo plays
/// from the phone. Every action is disabled at a count of zero.
///
/// Tag… (#3567) opens the caller's tag editor for the selection, and
/// Location… (#4175) the caller's location editor.
///
/// Adjust date… (#4174) opens the caller's date editor, which shifts, sets
/// or changes the time zone of the selection's capture dates.
///
/// Make a collage and Make an animated GIF (#4190) are passed only while
/// the selection holds a number of photos each can take.
///
/// At [collapseBelow] and narrower, or wherever the actions would not fit
/// beside the count and Add to album, only those two stay in the row and the
/// rest move into a menu labeled More.
///
/// Key prefixes: `photo_selection_add_to_album`, `photo_selection_slideshow`,
/// `photo_selection_cast`,
/// `photo_selection_favorite`, `photo_selection_download`,
/// `photo_selection_save_to_phone`, `photo_selection_export`,
/// `photo_selection_tag`, `photo_selection_location`,
/// `photo_selection_adjust_date`,
/// `photo_selection_share`, `photo_selection_copy`,
/// `photo_selection_collage`, `photo_selection_animation`,
/// `photo_selection_shared_library_add`,
/// `photo_selection_shared_library_remove`,
/// `photo_selection_archive`, `photo_selection_private`,
/// `photo_selection_apply_preset`, `photo_selection_paste_edits`,
/// `photo_selection_remove_from_album`, `photo_selection_delete`, and `photo_selection_more` on the More menu.
///
/// ```dart
/// PhotoSelectionBar(
///   selectedCount: controller.selectedIds.length,
///   onAddToAlbum: () => showAlbumPicker(context),
///   allFavorites: controller.selectionAllFavorites,
///   onFavorite: controller.favoriteSelected,
///   onDelete: confirmAndDelete,
/// );
/// ```
class PhotoSelectionBar extends StatelessWidget {
  /// Creates the selection bar for [selectedCount] photos.
  const PhotoSelectionBar({
    required this.selectedCount,
    this.onAddToAlbum,
    this.allFavorites = false,
    this.onSlideshow,
    this.onCast,
    this.onFavorite,
    this.onDownload,
    this.onSaveToPhone,
    this.onExport,
    this.onTag,
    this.onLocation,
    this.onAdjustDate,
    this.onShare,
    this.onCopy,
    this.onCollage,
    this.onAnimation,
    this.onAddToSharedLibrary,
    this.onRemoveFromSharedLibrary,
    this.onArchive,
    this.archived = false,
    this.onPrivate,
    this.inPrivate = false,
    this.onApplyPreset,
    this.onPasteEdits,
    this.onRemoveFromAlbum,
    this.removeFromAlbumLabel = 'Remove from album',
    this.onDelete,
    this.quarkOnlyDisabledReason,
    super.key,
  });

  /// The width at and below which the actions after Add to album collapse
  /// into the More menu.
  static const double collapseBelow = 600;

  /// The room Add to album keeps beside the actions when it shrinks.
  static const double _addToAlbumMinWidth = 96;

  /// The share of the row the actions and Add to album get; the count takes
  /// the rest.
  static const int _actionsFlex = 4;

  /// How many photos are selected, shown at the start of the bar.
  final int selectedCount;

  /// Opens the album picker. Not called while [selectedCount] is zero. Null
  /// leaves the button out.
  final VoidCallback? onAddToAlbum;

  /// Whether every selected photo is already a favorite, which words the
  /// favorite action Unfavorite.
  final bool allFavorites;

  /// Plays the selection as a slideshow. Null leaves the action out.
  final VoidCallback? onSlideshow;

  /// Shows the selection on a TV (#4191). Null leaves the action out, for a
  /// network with no TV on it.
  final VoidCallback? onCast;

  /// Favorites the selection, or takes it out of Favorites when [allFavorites]. Null
  /// leaves the action out.
  final VoidCallback? onFavorite;

  /// Downloads the selection, which the app saves as one zip. Null leaves
  /// the action out.
  final VoidCallback? onDownload;

  /// Saves the selection into the phone's photo library, which the app
  /// offers only on a phone. Null leaves the action out.
  final VoidCallback? onSaveToPhone;

  /// Exports the selection as new files of a chosen size, format and
  /// metadata (#4209). Null leaves the action out.
  final VoidCallback? onExport;

  /// Opens the tag editor for the selection (#3567). Null leaves the action
  /// out.
  final VoidCallback? onTag;

  /// Opens the location editor for the selection, to set, remove or revert
  /// where the photos were taken (#4175). Null leaves the action out.
  final VoidCallback? onLocation;

  /// Opens the date editor for the selection (#4174). Null leaves the
  /// action out.
  final VoidCallback? onAdjustDate;

  /// Opens the share sheet for the selection. Null leaves the action out.
  final VoidCallback? onShare;

  /// Makes a copy of every selected photo. Null leaves the action out.
  final VoidCallback? onCopy;

  /// Opens the collage editor on the selection. Null leaves the action out.
  final VoidCallback? onCollage;

  /// Opens the animated GIF editor on the selection. Null leaves the action
  /// out.
  final VoidCallback? onAnimation;

  /// Moves the selection into the household's shared library (#4181). Null
  /// leaves the action out.
  final VoidCallback? onAddToSharedLibrary;

  /// Moves the selection out of the shared library, to the person's own
  /// photos. Null leaves the action out. A mixed selection takes both.
  final VoidCallback? onRemoveFromSharedLibrary;

  /// Archives the selection, or unarchives it when [archived]. Null leaves
  /// the action out.
  final VoidCallback? onArchive;

  /// Whether the selection is already archived, which words [onArchive]'s
  /// action Unarchive.
  final bool archived;

  /// Moves the selection into the private collection, or out of it when
  /// [inPrivate]. Null leaves the action out.
  final VoidCallback? onPrivate;

  /// Whether the selection is already in the private collection, which
  /// words [onPrivate]'s action Remove from private.
  final bool inPrivate;

  /// Applies one of the account's edit presets to every selected photo, as
  /// one job (#4205). Null leaves the action out.
  final VoidCallback? onApplyPreset;

  /// Applies the adjustments Copy edits copied in the editor to every
  /// selected photo, as one job (#4197). Null leaves the action out.
  final VoidCallback? onPasteEdits;

  /// Takes the selection out of the album showing. Null leaves the action
  /// out.
  final VoidCallback? onRemoveFromAlbum;

  /// The words on [onRemoveFromAlbum]'s action.
  final String removeFromAlbumLabel;

  /// Moves the selection to the trash. Null leaves the action out.
  final VoidCallback? onDelete;

  /// Why the actions only a Quark photo can take are off, shown as their
  /// tooltip; null when they are on.
  final String? quarkOnlyDisabledReason;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final tokens = QuarkTokens.of(context);
    final reason = quarkOnlyDisabledReason;
    // Slideshow plays a phone photo from the phone, so the reason that turns
    // the Quark actions off leaves it on (#4358).
    bool actionOn(String key) =>
        selectedCount > 0 &&
        (reason == null || key == 'photo_selection_slideshow');

    final actions =
        <({String key, IconData icon, String label, VoidCallback? onPressed})>[
          if (onSlideshow case final onSlideshow?)
            (
              key: 'photo_selection_slideshow',
              icon: QuarkIcons.play_arrow,
              label: 'Slideshow',
              onPressed: onSlideshow,
            ),
          if (onCast case final onCast?)
            (
              key: 'photo_selection_cast',
              icon: QuarkIcons.cast,
              label: 'Cast',
              onPressed: onCast,
            ),
          if (onFavorite case final onFavorite?)
            (
              key: 'photo_selection_favorite',
              icon: allFavorites ? QuarkIcons.star : QuarkIcons.star_border,
              label: allFavorites ? 'Unfavorite' : 'Favorite',
              onPressed: onFavorite,
            ),
          if (onDownload case final onDownload?)
            (
              key: 'photo_selection_download',
              icon: QuarkIcons.download_outlined,
              label: 'Download',
              onPressed: onDownload,
            ),
          if (onSaveToPhone case final onSaveToPhone?)
            (
              key: 'photo_selection_save_to_phone',
              icon: QuarkIcons.smartphone,
              label: 'Save to phone',
              onPressed: onSaveToPhone,
            ),
          if (onExport case final onExport?)
            (
              key: 'photo_selection_export',
              icon: QuarkIcons.photo_size_select_large_outlined,
              label: 'Export…',
              onPressed: onExport,
            ),
          if (onTag case final onTag?)
            (
              key: 'photo_selection_tag',
              icon: QuarkIcons.photo_tag,
              label: 'Tag…',
              onPressed: onTag,
            ),
          if (onLocation case final onLocation?)
            (
              key: 'photo_selection_location',
              icon: QuarkIcons.location_on_outlined,
              label: 'Location…',
              onPressed: onLocation,
            ),
          if (onAdjustDate case final onAdjustDate?)
            (
              key: 'photo_selection_adjust_date',
              icon: QuarkIcons.calendar_today_outlined,
              label: 'Adjust date…',
              onPressed: onAdjustDate,
            ),
          if (onShare case final onShare?)
            (
              key: 'photo_selection_share',
              icon: QuarkIcons.share_outlined,
              label: 'Share…',
              onPressed: onShare,
            ),
          if (onCopy case final onCopy?)
            (
              key: 'photo_selection_copy',
              icon: QuarkIcons.content_copy,
              label: 'Make copies',
              onPressed: onCopy,
            ),
          if (onCollage case final onCollage?)
            (
              key: 'photo_selection_collage',
              icon: QuarkIcons.collage,
              label: 'Make a collage',
              onPressed: onCollage,
            ),
          if (onAnimation case final onAnimation?)
            (
              key: 'photo_selection_animation',
              icon: QuarkIcons.gif,
              label: 'Make an animated GIF',
              onPressed: onAnimation,
            ),
          if (onAddToSharedLibrary case final onAdd?)
            (
              key: 'photo_selection_shared_library_add',
              icon: QuarkIcons.group_outlined,
              label: 'Add to shared library',
              onPressed: onAdd,
            ),
          if (onRemoveFromSharedLibrary case final onRemove?)
            (
              key: 'photo_selection_shared_library_remove',
              icon: QuarkIcons.group_off_outlined,
              label: 'Remove from shared library',
              onPressed: onRemove,
            ),
          if (onArchive case final onArchive?)
            (
              key: 'photo_selection_archive',
              icon: archived
                  ? QuarkIcons.unarchive_outlined
                  : QuarkIcons.archive_outlined,
              label: archived ? 'Unarchive' : 'Archive',
              onPressed: onArchive,
            ),
          if (onPrivate case final onPrivate?)
            (
              key: 'photo_selection_private',
              icon: inPrivate ? QuarkIcons.lock_open : QuarkIcons.lock_outline,
              label: inPrivate ? 'Remove from private' : 'Move to private',
              onPressed: onPrivate,
            ),
          if (onApplyPreset case final onApplyPreset?)
            (
              key: 'photo_selection_apply_preset',
              icon: QuarkIcons.tune,
              label: 'Apply preset',
              onPressed: onApplyPreset,
            ),
          if (onPasteEdits case final onPasteEdits?)
            (
              key: 'photo_selection_paste_edits',
              icon: QuarkIcons.content_paste,
              label: 'Paste edits',
              onPressed: onPasteEdits,
            ),
          if (onRemoveFromAlbum case final onRemove?)
            (
              key: 'photo_selection_remove_from_album',
              icon: QuarkIcons.remove_circle_outline,
              label: removeFromAlbumLabel,
              onPressed: onRemove,
            ),
          if (onDelete case final onDelete?)
            (
              key: 'photo_selection_delete',
              icon: QuarkIcons.delete_outline,
              label: 'Delete',
              onPressed: onDelete,
            ),
        ];

    return SafeArea(
      top: false,
      child: Container(
        decoration: BoxDecoration(
          color: colorScheme.surface,
          border: Border(top: BorderSide(color: colorScheme.outline)),
          boxShadow: [
            BoxShadow(
              color: colorScheme.shadow.withValues(alpha: 0.2),
              blurRadius: 8,
              offset: const Offset(0, -2),
            ),
          ],
        ),
        padding: EdgeInsets.symmetric(
          horizontal: tokens.spacingMd,
          vertical: tokens.spacingXs,
        ),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final room =
                constraints.maxWidth * _actionsFlex / (_actionsFlex + 1);
            final collapsed =
                constraints.maxWidth <= collapseBelow ||
                actions.length * QuarkBarIconButton.tapTargetSize +
                        (onAddToAlbum == null ? 0 : _addToAlbumMinWidth) >
                    room;
            // `spaceBetween` rather than a Spacer: it keeps the actions flush
            // right while leaving Add to album the only flexible action, so
            // it gives up label width instead of overflowing the row on a
            // narrow phone (#1599).
            return Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Flexible(
                  child: Text(
                    '$selectedCount ${selectedCount == 1 ? 'photo' : 'photos'} '
                    'selected',
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: tokens.secondaryForeground,
                      // Equal-width digits, so the label does not shift as
                      // each tap changes the count.
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
                // Four fifths of the row for the actions: the count needs
                // little, and every action shows on a wide bar (#4175).
                Flexible(
                  flex: _actionsFlex,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (onAddToAlbum case final onAddToAlbum?)
                        Flexible(
                          child: FilledButton(
                            key: const ValueKey('photo_selection_add_to_album'),
                            onPressed: selectedCount > 0 ? onAddToAlbum : null,
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Icon(
                                  QuarkIcons.photo_album_outlined,
                                  size: 16,
                                ),
                                SizedBox(width: tokens.spacingSm),
                                const Flexible(
                                  child: Text(
                                    'Add to Album',
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      if (actions.isNotEmpty && collapsed)
                        QuarkBarMenuButton(
                          buttonKey: const ValueKey('photo_selection_more'),
                          icon: QuarkIcons.more_vert,
                          label: 'More',
                          keepLabel: true,
                          tooltip: actions.any((action) => actionOn(action.key))
                              ? null
                              : reason,
                          enabled: actions.any(
                            (action) => actionOn(action.key),
                          ),
                          menuChildren: [
                            for (final action in actions)
                              MenuItemButton(
                                key: ValueKey(action.key),
                                leadingIcon: Icon(action.icon),
                                onPressed: actionOn(action.key)
                                    ? action.onPressed
                                    : null,
                                child: Text(action.label),
                              ),
                          ],
                        ),
                      if (!collapsed)
                        for (final action in actions)
                          QuarkBarIconButton(
                            key: ValueKey(action.key),
                            icon: action.icon,
                            tooltip: actionOn(action.key)
                                ? action.label
                                : (reason ?? action.label),
                            destructive: action.key == 'photo_selection_delete',
                            onPressed: actionOn(action.key)
                                ? action.onPressed
                                : null,
                          ),
                    ],
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}
