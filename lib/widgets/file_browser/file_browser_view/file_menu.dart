import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:quark/controllers/save_to_phone_controller.dart';
import 'package:quark/models/copy_format.dart';
import 'package:quark/models/file_node.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/takeout_import_service.dart';
import 'package:quark/utils/copy_download.dart';
import 'package:quark/utils/file_browser_path_utils.dart';
import 'package:quark/utils/file_kind.dart';
import 'package:quark/utils/phone_backup_config.dart';
import 'package:quark/utils/presentation_viewer_files.dart';
import 'package:quark/widgets/file_browser/file_browser_view.dart';
import 'package:quark/widgets/file_browser/file_browser_view/file_node_display.dart';

/// Runs one of the row's menu entries. The [BuildContext] is the one the menu
/// was built from — the three-dot button's or the row's, never the popup
/// route's, which is disposed as the menu closes — because the caller checks
/// it for mounting before it touches the tree.
typedef FileMenuActionDispatch =
    void Function(BuildContext context, FileNode item, FileMenuAction action);

/// Whether Move/Rename and Delete apply to [node].
///
/// Nothing inside an archive, and not the `users` or `groups` folder, a home
/// folder, or a group's own folder unless [isAdmin]. A `users` or `groups`
/// folder on another drive is an ordinary folder.
bool canChangeFileNode(
  FileNode node, {
  required bool isAdmin,
  bool inArchive = false,
}) {
  if (inArchive) return false;
  final serial = node.deviceSerial;
  final path = node.apiPath;
  final structural = isUsersDir(serial, path) || isGroupsDir(serial, path);
  return isAdmin ||
      !(structural || isHomeRoot(serial, path) || isGroupRoot(serial, path));
}

/// What one file or folder's menu offers, built once and shown by both the
/// three-dot `FileMenuButton` and a long press on the row (#2245).
///
/// Download names the format a Quark document, spreadsheet or presentation
/// saves in ("Download as Word"), with **Other formats…** under it (#6095).
///
/// [entries] leaves out whatever does not apply to [item]: nothing that
/// changes or shares a file inside an archive, Extract only on an archive,
/// Convert video only on a video file, Open as presentation only on a
/// PowerPoint file the Quark can import when [AppId.slides] is granted,
/// Read as a book only on a `.txt` file when [AppId.books] is granted,
/// Import into Photos only on a Google Takeout export when [AppId.photos] is
/// granted, Add to calendar only on a calendar file when [AppId.calendar] is
/// granted, Restore to this phone only on a phone backup folder and only on a
/// phone, Navigate to folder only in search results, and no Move/Rename or
/// Delete on the `users` or `groups` folder, a home folder, or a group's
/// folder itself unless the viewer is an admin.
/// Version history is offered on a file or folder on the internal drive, the
/// only place the Quark keeps versions, and only where [onVersionHistory] is
/// set: a file's opens its versions, a folder's how long it keeps them.
/// Share is hidden on the `users` and `groups`
/// folders for everyone, admins included: access is additive down the tree, so
/// a grant there would expose every home or every group folder at once, and
/// the Quark refuses it (#2016).
@immutable
class FileMenu {
  const FileMenu({
    required this.item,
    required this.menuActions,
    required this.extractingPaths,
    required this.inArchive,
    required this.isSearchMode,
    required this.onDispatchMenuAction,
    this.isAdmin = false,
    this.onNavigateToFolder,
    this.onVersionHistory,
  });

  final FileNode item;

  /// The entries the menu may offer; one that does not apply to [item] is
  /// still left out.
  final Set<FileMenuAction> menuActions;

  /// `FileNode.apiPath` values with an extraction in flight.
  final Set<String> extractingPaths;
  final bool inArchive;
  final bool isSearchMode;

  /// Whether the viewer is an admin, who may move or delete the `users` and
  /// `groups` folders, a home folder (`users/<name>`) and a group's folder
  /// (`groups/<name>`) on the internal drive; a member may not (#2016).
  final bool isAdmin;
  final FileMenuActionDispatch onDispatchMenuAction;
  final void Function(FileNode)? onNavigateToFolder;

  /// Opens the version history of a file (#2992), or a folder's version
  /// settings (#4713). Null leaves the entry out.
  final void Function(FileNode)? onVersionHistory;

  /// Whether [item] can be moved or deleted. See [canChangeFileNode].
  bool get canChange =>
      canChangeFileNode(item, isAdmin: isAdmin, inArchive: inArchive);

  /// The entries for [item], empty when nothing applies to it.
  ///
  /// [dispatchContext] is handed to [onDispatchMenuAction] and has to outlive
  /// the menu, so it is the button's or the row's context rather than the one
  /// an entry is built with.
  List<QuarkMenuEntry> entries(BuildContext dispatchContext) {
    final extracting = extractingPaths.contains(item.apiPath);
    final serial = item.deviceSerial;
    final path = item.apiPath;
    final isStructuralDir =
        isUsersDir(serial, path) || isGroupsDir(serial, path);

    QuarkMenuEntry entry(
      FileMenuAction action,
      String label, {
      bool destructive = false,
    }) => QuarkMenuEntry(
      key: ValueKey('file_menu_${action.name}'),
      label: label,
      destructive: destructive,
      onSelected: () => onDispatchMenuAction(dispatchContext, item, action),
    );

    final onNavigateToFolder = this.onNavigateToFolder;
    final onVersionHistory = this.onVersionHistory;
    return [
      if (menuActions.contains(FileMenuAction.download)) ...[
        entry(
          FileMenuAction.download,
          item.isDir || inArchive ? 'Download' : downloadLabelFor(item.name),
        ),
        if (!item.isDir &&
            !inArchive &&
            CopyFormat.forDownload(item.name).isNotEmpty)
          entry(FileMenuAction.downloadOtherFormats, otherFormatsLabel),
      ],
      if (menuActions.contains(FileMenuAction.moveRename) && canChange)
        entry(FileMenuAction.moveRename, 'Move/Rename'),
      if (menuActions.contains(FileMenuAction.share) &&
          !inArchive &&
          !isStructuralDir)
        entry(FileMenuAction.share, 'Share…'),
      if (menuActions.contains(FileMenuAction.tags) &&
          !inArchive &&
          !isStructuralDir)
        entry(FileMenuAction.tags, 'Tags'),
      if (onVersionHistory != null && !inArchive && serial.trim().isEmpty)
        QuarkMenuEntry(
          key: const ValueKey('file_version_history'),
          label: 'Version history',
          onSelected: () => onVersionHistory(item),
        ),
      if (menuActions.contains(FileMenuAction.delete) && canChange)
        entry(FileMenuAction.delete, 'Delete', destructive: true),
      if (menuActions.contains(FileMenuAction.extractHere) &&
          !inArchive &&
          isArchiveNode(item))
        extracting
            ? const QuarkMenuEntry(
                key: ValueKey('file_menu_extractHere'),
                label: 'Extracting...',
                busy: true,
                onSelected: null,
              )
            : entry(FileMenuAction.extractHere, 'Extract here'),
      if (menuActions.contains(FileMenuAction.convertVideo) &&
          !inArchive &&
          !item.isDir &&
          fileKindForName(item.name) == FileKind.video)
        entry(FileMenuAction.convertVideo, 'Convert video'),
      if (menuActions.contains(FileMenuAction.editMusicInfo) &&
          !inArchive &&
          !item.isDir &&
          fileKindForName(item.name) == FileKind.audio)
        if (audioTagEditDisabledReason(item.name) case final reason?)
          QuarkMenuEntry(
            key: const ValueKey('file_menu_editMusicInfo'),
            label: 'Edit info',
            tooltip: reason,
            onSelected: null,
          )
        else
          entry(FileMenuAction.editMusicInfo, 'Edit info'),
      if (menuActions.contains(FileMenuAction.openAsPresentation) &&
          !inArchive &&
          !item.isDir &&
          AppSettings.instance.hasApp(AppId.slides) &&
          opensInPresentationViewer(item.name))
        entry(FileMenuAction.openAsPresentation, 'Open as presentation'),
      if (menuActions.contains(FileMenuAction.readAsBook) &&
          !inArchive &&
          !item.isDir &&
          AppSettings.instance.hasApp(AppId.books) &&
          item.name.toLowerCase().endsWith('.txt'))
        entry(FileMenuAction.readAsBook, 'Read as a book'),
      if (menuActions.contains(FileMenuAction.restoreToPhone) &&
          !inArchive &&
          item.isDir &&
          SaveToPhoneController.isAvailable &&
          PhoneBackupConfig.isBackupFolder(path))
        entry(FileMenuAction.restoreToPhone, 'Restore to this phone'),
      if (menuActions.contains(FileMenuAction.importGooglePhotos) &&
          !inArchive &&
          !item.isDir &&
          AppSettings.instance.hasApp(AppId.photos) &&
          TakeoutImportService.isTakeoutExport(item.name))
        entry(FileMenuAction.importGooglePhotos, 'Import into Photos'),
      if (menuActions.contains(FileMenuAction.addToCalendar) &&
          !inArchive &&
          !item.isDir &&
          AppSettings.instance.hasApp(AppId.calendar) &&
          isCalendarFile(item.name))
        entry(FileMenuAction.addToCalendar, 'Add to calendar'),
      if (menuActions.contains(FileMenuAction.navigateToFolder) &&
          isSearchMode &&
          onNavigateToFolder != null)
        QuarkMenuEntry(
          key: const ValueKey('file_menu_navigateToFolder'),
          label: 'Navigate to folder',
          onSelected: () => onNavigateToFolder(item),
        ),
      if (menuActions.contains(FileMenuAction.restore))
        entry(FileMenuAction.restore, 'Restore'),
      if (menuActions.contains(FileMenuAction.deletePermanently))
        entry(
          FileMenuAction.deletePermanently,
          'Delete permanently',
          destructive: true,
        ),
    ];
  }

  /// Opens the menu where the finger or pointer is, [globalPosition].
  ///
  /// Does nothing when no entry applies to [item]. [context] is what the
  /// entries dispatch against, so it must still be mounted once the menu has
  /// closed.
  Future<void> showAt(BuildContext context, Offset globalPosition) =>
      showQuarkMenu(
        context,
        position: globalPosition,
        entries: entries(context),
      );
}
