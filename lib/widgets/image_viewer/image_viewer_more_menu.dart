import 'package:material_ui/material_ui.dart';
import 'package:quark/models/photo_album.dart';
import 'package:quark/utils/shared_library_copy.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The photo viewer's "More options" menu, opened at the pointer from the
/// bar's `more_vert` button the way every item's menu opens (#2267).
///
/// With [includeBarActions] it also offers rotate and download, which a
/// narrow bar has no room for (#1709); a phone's favorite and info sit in the
/// row under the photo instead (#4235). The server actions only
/// exist for a photo on the Quark, which is when [relPath] is set. A HEIC
/// photo there also offers the format Download does not save,
/// [otherFormatDownload] (#4188), any photo there "Export…" (#4209), and
/// one an edit was saved over offers "Download original" and "Revert to
/// original" (#4163).
/// A photo whose Download can lose its location offers the other location
/// choice for one download, [locationDownload] (#4496).
/// A photo on the Quark offers "Develop RAW" through [onDevelopRaw] (#4208)
/// for camera RAW files, "Adjust light and color" through [onAdjust]
/// (#4204), "Fix perspective and lens" through [onFixGeometry] (#4206), and
/// "Retouch" through [onRetouch] (#4207, #4512), and "Markup" through
/// [onMarkup] (#4196). One an adjust save went over offers "Copy edits"
/// through [onCopyEdits] (#4656).
///
/// A photo paired with a short clip also offers "Export clip…" through
/// [onExportClip] (#3571), and "Choose key photo" through
/// [onChooseKeyPhoto] (#4159), which [keyPhotoUnavailable] disables while the
/// clip cannot be read.
///
/// [onToggleArchived] adds "Archive", or "Unarchive" when [archived], and
/// [onTogglePrivate] adds "Move to private", or "Remove from private" when
/// [isPrivate] (#4487): the signed-in account's own marks, read from the
/// photo's metadata.
///
/// [onToggleSharedLibrary] adds "Add to shared library", or "Remove from
/// shared library" when [inSharedLibrary] (#4181).
///
/// [onSlideshow] adds Slideshow, including for a photo only this phone has.
/// [onSaveToPhone] adds "Save to phone" for a photo on the Quark (#4167),
/// which the app passes only on iOS and Android; the web has Download.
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
    this.onDevelopRaw,
    this.onAdjust,
    this.onFixGeometry,
    this.onRetouch,
    this.onMarkup,
    this.onCopyEdits,
    this.onSlideshow,
    this.onSaveToPhone,
    this.archived = false,
    this.isPrivate = false,
    this.onToggleArchived,
    this.onTogglePrivate,
    this.inSharedLibrary = false,
    this.onToggleSharedLibrary,
  });

  /// Whether to offer rotate and download, which a wide bar shows as buttons.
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

  /// Opens the camera RAW development editor on a RAW photo (#4208). Null
  /// leaves the entry out, as for non-RAW photos and videos.
  final VoidCallback? onDevelopRaw;

  /// Opens the light and color editor on the photo (#4204). Null leaves the
  /// entry out, as for a video.
  final VoidCallback? onAdjust;

  /// Opens the perspective and lens editor on the photo (#4206). Null
  /// leaves the entry out, as for a video.
  final VoidCallback? onFixGeometry;

  /// Opens the retouch editor on the photo (#4207, #4512). Null leaves
  /// the entry out, as for a video.
  final VoidCallback? onRetouch;

  /// Opens the markup editor on the photo (#4196). Null leaves the entry
  /// out, as for a video.
  final VoidCallback? onMarkup;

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

    return [
      if (onSlideshow != null) entry('slideshow', 'Slideshow', onSlideshow),
      if (includeBarActions) ...[
        entry('rotate', 'Rotate 90° CW', onRotate),
        if (relPath != null) entry('download', 'Download', onDownload),
      ],
      if (relPath != null) ...[
        if (includeBarActions) const QuarkMenuEntry.divider(),
        if (onSaveToPhone != null)
          entry('save_to_phone', 'Save to phone', onSaveToPhone),
        if (onDevelopRaw != null)
          entry('raw_develop', 'Develop RAW', onDevelopRaw),
        if (onAdjust != null)
          entry('adjust', 'Adjust light and color', onAdjust),
        if (onFixGeometry != null)
          entry('geometry', 'Fix perspective and lens', onFixGeometry),
        if (onRetouch != null) entry('retouch', 'Retouch', onRetouch),
        if (onMarkup != null) entry('markup', 'Markup', onMarkup),
        if (onCopyEdits != null) entry('copy_edits', 'Copy edits', onCopyEdits),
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
        if (onExport != null) entry('export', 'Export…', onExport),
        if (onDownloadOriginal != null)
          entry('download_original', 'Download original', onDownloadOriginal),
        if (onRevertToOriginal != null)
          entry('revert', 'Revert to original', onRevertToOriginal),
        if (onExportClip != null)
          entry('export_clip', 'Export clip…', onExportClip),
        if (onChooseKeyPhoto != null)
          entry(
            'key_photo',
            'Choose key photo',
            keyPhotoUnavailable ? null : onChooseKeyPhoto,
          ),
        if (sourceAlbum != null)
          entry(
            'remove_from_album',
            'Remove from ${sourceAlbum.name}',
            onRemoveFromAlbum,
          )
        else
          entry('add_to_album', 'Add to Album', onAddToAlbum),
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
        if (onToggleSharedLibrary != null)
          entry(
            'shared_library',
            SharedLibraryCopy.label(add: !inSharedLibrary),
            onToggleSharedLibrary,
          ),
        entry('copy', 'Copy', copyUnavailableReason == null ? onCopy : null),
        entry('duplicate', 'Duplicate', onDuplicate),
        entry('share', 'Share…', onShare),
        entry('delete', 'Delete photo', onDelete, destructive: true),
      ],
    ];
  }

  /// Opens the menu at [globalPosition].
  Future<void> showAt(BuildContext context, Offset globalPosition) =>
      showQuarkMenu(context, position: globalPosition, entries: entries);
}
