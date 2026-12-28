import 'package:material_ui/material_ui.dart';
import 'package:quark/models/photo_album.dart';
import 'package:quark/utils/shared_library_copy.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The photo viewer's "More options" menu, opened at the pointer from the
/// bar's `more_vert` button the way every item's menu opens (#2267).
///
/// Its rows sit under four headings, so the menu reads as a few short lists
/// instead of one long one (#5492), and a heading with no row is left out:
///
/// - **Save** takes the photo off the Quark: "Save to phone" through
///   [onSaveToPhone] (#4167), which the app passes only on iOS and Android,
///   Download, the format Download does not save, [otherFormatDownload]
///   (#4188), the other location choice, [locationDownload] (#4496),
///   "Download original" for a photo an edit was saved over (#4163),
///   "Export…" (#4209), and "Export clip…" through [onExportClip] for a
///   photo paired with a short clip (#3571). A chat photo has "Save to
///   device" and "Save to my files" instead, through [onSaveToDevice] and
///   [onSaveToFiles] (#5836), with [includeBarActions].
/// - **Organize** files it: the album entry, the shared library through
///   [onToggleSharedLibrary] (#4181), "Archive" or "Unarchive" through
///   [onToggleArchived] and "Move to private" or "Remove from private"
///   through [onTogglePrivate] (#4487), Copy and Duplicate.
/// - **Edit** holds what changes the photo without opening the editor:
///   rotate, "Choose key photo" through [onChooseKeyPhoto] (#4159), which
///   [keyPhotoUnavailable] disables while the clip cannot be read, "Copy
///   edits" through [onCopyEdits] (#4656), and "Revert to original" (#4163).
///   The editing tools themselves are behind the viewer's Edit action.
/// - **View** has Slideshow through [onSlideshow], including for a photo
///   only this phone has.
///
/// With [includeBarActions], on a phone, it also offers rotate and download,
/// which a narrow bar has no room for (#1709), and leaves out Share and
/// Delete, which the row under the photo holds there (#4235). Without it
/// the two close the menu under a divider. The server actions only exist
/// for a photo on the Quark, which is when [relPath] is set.
///
/// Key prefix: `image_viewer_more_<action>` on each entry.
@immutable
class ImageViewerMoreMenu {
  /// Creates the menu.
  const ImageViewerMoreMenu({
    required this.includeBarActions,
    required this.relPath,
    required this.sourceAlbum,
    required this.onRotate,
    required this.onDownload,
    required this.onAddToAlbum,
    required this.onRemoveFromAlbum,
    required this.onCopy,
    required this.copyUnavailableReason,
    required this.onDuplicate,
    required this.onShare,
    required this.onDelete,
    this.otherFormatDownload,
    this.locationDownload,
    this.onExport,
    this.onDownloadOriginal,
    this.onRevertToOriginal,
    this.onExportClip,
    this.onChooseKeyPhoto,
    this.keyPhotoUnavailable = false,
    this.onCopyEdits,
    this.onSlideshow,
    this.onSaveToPhone,
    this.onSaveToDevice,
    this.onSaveToFiles,
    this.archived = false,
    this.isPrivate = false,
    this.onToggleArchived,
    this.onTogglePrivate,
    this.inSharedLibrary = false,
    this.onToggleSharedLibrary,
  });

  /// Whether to offer rotate and download, which a wide bar shows as
  /// buttons, and leave out Share and Delete, which a phone keeps under the
  /// photo.
  final bool includeBarActions;

  /// Path of the photo on the Quark, or null for a local device asset.
  final String? relPath;

  /// Album the user navigated from, which turns "Add to Album" into
  /// "Remove from [PhotoAlbum.name]".
  final PhotoAlbum? sourceAlbum;
  final VoidCallback onRotate;
  final VoidCallback onDownload;
  final VoidCallback onAddToAlbum;
  final VoidCallback onRemoveFromAlbum;

  /// Copies the photo showing to the system clipboard (#3436).
  final VoidCallback onCopy;

  /// Why the clipboard cannot take a photo here, or null when it can. While
  /// set, the Copy entry is disabled.
  final String? copyUnavailableReason;

  /// Duplicates the photo on the Quark, beside the original.
  final VoidCallback onDuplicate;
  final VoidCallback onShare;
  final VoidCallback onDelete;

  /// The entry beside Download that saves a HEIC photo in the format Download
  /// does not (#4188): "Download as JPEG", or the original when Download
  /// already converts. Null leaves it out, as for every other format.
  final ({String label, VoidCallback onSelected})? otherFormatDownload;

  /// The entry that saves this one photo with the other location choice
  /// (#4496): "Download with location" or "Download without location". Null
  /// leaves it out, as for a file whose location cannot be removed.
  final ({String label, VoidCallback onSelected})? locationDownload;

  /// Opens the export sheet: a new file of a chosen size, format, quality
  /// and metadata (#4209). Null leaves the entry out.
  final VoidCallback? onExport;

  /// Saves the file the photo held before an edit was saved over it (#4163).
  /// Null leaves the entry out, as for a photo that was never edited.
  final VoidCallback? onDownloadOriginal;

  /// Puts the photo back to how it was before its edits (#4163). Null leaves
  /// the entry out, as for a photo that was never edited.
  final VoidCallback? onRevertToOriginal;

  /// Copies the clip paired with the photo into a folder the person picks
  /// (#3571), or null to leave the entry out, as for a photo with no clip.
  final VoidCallback? onExportClip;

  /// Opens the key photo picker on a Live Photo (#4159), or null to leave the
  /// entry out, as for a photo with no clip.
  final VoidCallback? onChooseKeyPhoto;

  /// Whether the clip cannot be read here, which disables
  /// [onChooseKeyPhoto]'s entry rather than hiding it.
  final bool keyPhotoUnavailable;

  /// Copies the adjustments the last adjust save over the photo rendered
  /// with, for Paste edits elsewhere (#4656). Null leaves the entry out, as
  /// for a photo no adjust save went over.
  final VoidCallback? onCopyEdits;

  /// Plays the list this viewer was opened from, starting at the photo on
  /// screen. Null leaves Slideshow out.
  final VoidCallback? onSlideshow;

  /// Saves the photo into the phone's photo library (#4167). Null leaves
  /// "Save to phone" out.
  final VoidCallback? onSaveToPhone;

  /// Saves a photo that is not a file on the Quark, as one in a chat message
  /// (#5836), to this device. Null leaves "Save to device" out.
  final VoidCallback? onSaveToDevice;

  /// Saves such a photo to the reader's own files. Null leaves "Save to my
  /// files" out.
  final VoidCallback? onSaveToFiles;

  /// Whether the signed-in account archived the photo, which words
  /// [onToggleArchived]'s entry Unarchive.
  final bool archived;

  /// Whether the photo is in the signed-in account's private collection,
  /// which words [onTogglePrivate]'s entry Remove from private.
  final bool isPrivate;

  /// Archives the photo, or unarchives it when [archived]. Null leaves the
  /// entry out.
  final VoidCallback? onToggleArchived;

  /// Moves the photo into the private collection, or out when [isPrivate].
  /// Null leaves the entry out.
  final VoidCallback? onTogglePrivate;

  /// Whether the photo is in the household's shared library, which words
  /// [onToggleSharedLibrary]'s entry Remove from shared library.
  final bool inSharedLibrary;

  /// Moves the photo into the shared library, or out when [inSharedLibrary].
  /// Null leaves the entry out, as while there is no shared library.
  final VoidCallback? onToggleSharedLibrary;

  /// Whether the menu has anything to offer.
  bool get isEmpty =>
      !includeBarActions && relPath == null && onSlideshow == null;

  /// The menu's rows, in order.
  List<QuarkMenuEntry> get entries {
    final sourceAlbum = this.sourceAlbum;
    final otherFormatDownload = this.otherFormatDownload;
    final locationDownload = this.locationDownload;
    QuarkMenuEntry entry(
      String id,
      String label,
      VoidCallback? onSelected, {
      bool destructive = false,
    }) => QuarkMenuEntry(
      key: ValueKey('image_viewer_more_$id'),
      label: label,
      destructive: destructive,
      onSelected: onSelected,
    );

    List<QuarkMenuEntry> group(String title, List<QuarkMenuEntry> rows) =>
        rows.isEmpty ? const [] : [QuarkMenuEntry.header(title), ...rows];

    final onQuark = relPath != null;
    return [
      ...group('Save', [
        if (includeBarActions) ...[
          if (onSaveToDevice != null)
            entry('save_to_device', 'Save to device', onSaveToDevice),
          if (onSaveToFiles != null)
            entry('save_to_files', 'Save to my files', onSaveToFiles),
        ],
        if (onQuark) ...[
          if (onSaveToPhone != null)
            entry('save_to_phone', 'Save to phone', onSaveToPhone),
          if (includeBarActions) entry('download', 'Download', onDownload),
          if (otherFormatDownload != null)
            entry(
              'download_other_format',
              otherFormatDownload.label,
              otherFormatDownload.onSelected,
            ),
          if (locationDownload != null)
            entry(
              'download_location',
              locationDownload.label,
              locationDownload.onSelected,
            ),
          if (onDownloadOriginal != null)
            entry('download_original', 'Download original', onDownloadOriginal),
          if (onExport != null) entry('export', 'Export…', onExport),
          if (onExportClip != null)
            entry('export_clip', 'Export clip…', onExportClip),
        ],
      ]),
      ...group('Organize', [
        if (onQuark) ...[
          if (sourceAlbum != null)
            entry(
              'remove_from_album',
              'Remove from ${sourceAlbum.name}',
              onRemoveFromAlbum,
            )
          else
            entry('add_to_album', 'Add to album', onAddToAlbum),
          if (onToggleSharedLibrary != null)
            entry(
              'shared_library',
              SharedLibraryCopy.label(add: !inSharedLibrary),
              onToggleSharedLibrary,
            ),
          if (onToggleArchived != null)
            entry(
              'archive',
              archived ? 'Unarchive' : 'Archive',
              onToggleArchived,
            ),
          if (onTogglePrivate != null)
            entry(
              'private',
              isPrivate ? 'Remove from private' : 'Move to private',
              onTogglePrivate,
            ),
          entry('copy', 'Copy', copyUnavailableReason == null ? onCopy : null),
          entry('duplicate', 'Duplicate', onDuplicate),
        ],
      ]),
      ...group('Edit', [
        if (includeBarActions) entry('rotate', 'Rotate 90° CW', onRotate),
        if (onQuark) ...[
          if (onChooseKeyPhoto != null)
            entry(
              'key_photo',
              'Choose key photo',
              keyPhotoUnavailable ? null : onChooseKeyPhoto,
            ),
          if (onCopyEdits != null)
            entry('copy_edits', 'Copy edits', onCopyEdits),
          if (onRevertToOriginal != null)
            entry('revert', 'Revert to original', onRevertToOriginal),
        ],
      ]),
      ...group('View', [
        if (onSlideshow != null) entry('slideshow', 'Slideshow', onSlideshow),
      ]),
      if (onQuark && !includeBarActions) ...[
        const QuarkMenuEntry.divider(),
        entry('share', 'Share…', onShare),
        entry('delete', 'Delete photo', onDelete, destructive: true),
      ],
    ];
  }

  /// Opens the menu at [globalPosition].
  Future<void> showAt(BuildContext context, Offset globalPosition) =>
      showQuarkMenu(context, position: globalPosition, entries: entries);
}
