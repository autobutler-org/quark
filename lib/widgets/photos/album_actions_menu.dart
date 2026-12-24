import 'package:quark/utils/kept_albums_text.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The menu a user album opens from its `more_vert` button, a long press, or
/// a right-click: rename, new sub-album, export, restore to this phone, keep
/// on this device, delete. A rule-based collection (#3570) trades the sub-album
/// and export entries for edit rules and convert to album. An ordinary album
/// offers "Fill automatically", its auto-add rule (#3568). The To-Do
/// collection (#978) cannot be renamed, deleted or converted, so it leaves
/// those out and offers "How long photos stay" instead.
/// It opens at the pointer, the way every item's menu does (#2267).
///
/// The menu closes before an entry fires, so the next dialog opens over the
/// page rather than over the menu.
///
/// Key prefixes: `album_action_share`, `album_action_guest_upload`,
/// `album_action_rename`, `album_action_review_window`,
/// `album_action_new_sub_album`, `album_action_edit_rules`,
/// `album_action_convert`, `album_action_auto_add`, `album_action_export`,
/// `album_action_restore_to_phone`, `album_action_keep_on_phone` and
/// `album_action_delete` on the entries.
@immutable
class AlbumActionsMenu {
  /// Creates the menu.
  const AlbumActionsMenu({
    this.onShare,
    this.onGuestUpload,
    this.onRename,
    this.onDelete,
    this.onReviewWindow,
    this.onCreateSubAlbum,
    this.onEditRules,
    this.onConvert,
    this.onAutoAdd,
    this.onExport,
    this.onRestoreToPhone,
    this.onKeepOnPhone,
    this.isKeptOnPhone = false,
  });

  /// Opens the share dialog for this album (#1952). Null leaves the entry out
  /// for system albums, collections, and shared-with-me albums.
  final VoidCallback? onShare;

  /// Opens the write-only guest upload link dialog for this album (#4183).
  /// Null leaves the entry out for system albums, collections, and
  /// shared-with-me albums.
  final VoidCallback? onGuestUpload;

  /// Renames the album. Null leaves the entry out, as for To-Do.
  final VoidCallback? onRename;

  /// Chooses how long photos stay in To-Do (#978). Null leaves the entry
  /// out.
  final VoidCallback? onReviewWindow;

  /// Creates an album under this one. Null leaves the entry out, as for a
  /// collection, which holds no albums.
  final VoidCallback? onCreateSubAlbum;

  /// Edits a collection's rules. Null leaves the entry out.
  final VoidCallback? onEditRules;

  /// Pins a collection's photos as a normal album. Null leaves the entry out.
  final VoidCallback? onConvert;

  /// Sets, pauses or removes the album's auto-add rule. Null leaves the
  /// entry out.
  final VoidCallback? onAutoAdd;

  /// Deletes the album. Null leaves the entry out, as for To-Do.
  final VoidCallback? onDelete;

  /// Exports the album as copied files (#3501). Null leaves Export out.
  final VoidCallback? onExport;

  /// Saves every photo in the album into the phone's photo library (#4167).
  /// Null leaves the entry out, as on the web.
  final VoidCallback? onRestoreToPhone;

  /// Keeps the album on this device for offline viewing, or stops keeping it
  /// when [isKeptOnPhone] (#4222). Null leaves the entry out, as on the web.
  final VoidCallback? onKeepOnPhone;

  /// Whether the album is already kept on this device, which turns the keep
  /// entry into one that stops keeping it.
  final bool isKeptOnPhone;

  /// Opens the menu at [globalPosition].
  Future<void> showAt(BuildContext context, Offset globalPosition) {
    final onShare = this.onShare;
    final onGuestUpload = this.onGuestUpload;
    final onRename = this.onRename;
    final onReviewWindow = this.onReviewWindow;
    final onDelete = this.onDelete;
    final onCreateSubAlbum = this.onCreateSubAlbum;
    final onEditRules = this.onEditRules;
    final onConvert = this.onConvert;
    final onAutoAdd = this.onAutoAdd;
    final onExport = this.onExport;
    final onRestoreToPhone = this.onRestoreToPhone;
    final onKeepOnPhone = this.onKeepOnPhone;
    return showQuarkMenu(
      context,
      position: globalPosition,
      entries: [
        if (onShare != null)
          QuarkMenuEntry(
            key: const ValueKey('album_action_share'),
            label: 'Share…',
            icon: QuarkIcons.share_outlined,
            onSelected: onShare,
          ),
        if (onGuestUpload != null)
          QuarkMenuEntry(
            key: const ValueKey('album_action_guest_upload'),
            label: 'Guest upload link…',
            icon: QuarkIcons.link,
            onSelected: onGuestUpload,
          ),
        if (onRename != null)
          QuarkMenuEntry(
            key: const ValueKey('album_action_rename'),
            label: 'Rename',
            icon: QuarkIcons.edit_outlined,
            onSelected: onRename,
          ),
        if (onReviewWindow != null)
          QuarkMenuEntry(
            key: const ValueKey('album_action_review_window'),
            label: 'How long photos stay…',
            icon: QuarkIcons.pending_actions_outlined,
            onSelected: onReviewWindow,
          ),
        if (onCreateSubAlbum != null)
          QuarkMenuEntry(
            key: const ValueKey('album_action_new_sub_album'),
            label: 'New sub-album',
            icon: QuarkIcons.create_new_folder_outlined,
            onSelected: onCreateSubAlbum,
          ),
        if (onEditRules != null)
          QuarkMenuEntry(
            key: const ValueKey('album_action_edit_rules'),
            label: 'Edit rules',
            icon: QuarkIcons.filter_active,
            onSelected: onEditRules,
          ),
        if (onConvert != null)
          QuarkMenuEntry(
            key: const ValueKey('album_action_convert'),
            label: 'Convert to album',
            icon: QuarkIcons.photo_album_outlined,
            onSelected: onConvert,
          ),
        if (onAutoAdd != null)
          QuarkMenuEntry(
            key: const ValueKey('album_action_auto_add'),
            label: 'Fill automatically…',
            icon: QuarkIcons.filter_active,
            onSelected: onAutoAdd,
          ),
        if (onExport != null)
          QuarkMenuEntry(
            key: const ValueKey('album_action_export'),
            label: 'Export…',
            icon: QuarkIcons.download_outlined,
            onSelected: onExport,
          ),
        if (onRestoreToPhone != null)
          QuarkMenuEntry(
            key: const ValueKey('album_action_restore_to_phone'),
            label: 'Restore to this phone',
            icon: QuarkIcons.smartphone,
            onSelected: onRestoreToPhone,
          ),
        if (onKeepOnPhone != null)
          QuarkMenuEntry(
            key: const ValueKey('album_action_keep_on_phone'),
            label: isKeptOnPhone
                ? KeptAlbumsText.stopKeepingEntry
                : KeptAlbumsText.keepEntry,
            icon: isKeptOnPhone
                ? QuarkIcons.cloud_off_outlined
                : QuarkIcons.smartphone,
            onSelected: onKeepOnPhone,
          ),
        if (onDelete != null)
          QuarkMenuEntry(
            key: const ValueKey('album_action_delete'),
            label: 'Delete',
            icon: QuarkIcons.delete_outline,
            destructive: true,
            onSelected: onDelete,
          ),
      ],
    );
  }
}
