import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/photo_export_controller.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/utils/file_browser_dialog_utils.dart';
import 'package:quark/utils/file_browser_path_utils.dart';
import 'package:quark/widgets/photos/export/export_folder_dialog.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Exports photos as new files of a chosen size, format, quality and
/// metadata (#4209), as the sheet the viewer's More menu and the selection
/// bar open. It composes the package's [PhotoExportForm] over a
/// [PhotoExportController], opens [ExportFolderDialog] on the first photo's
/// drive for "Choose a folder…", and pops with what the export did once it
/// is done. Use [exportPhotosWithSheet], which also says so.
///
/// Key prefixes: those of [PhotoExportForm].
class PhotoExportSheet extends StatefulWidget {
  /// Creates the sheet over [controller], which it disposes.
  const PhotoExportSheet({
    required this.controller,
    this.internalRoot = '',
    super.key,
  });

  /// The export's state.
  final PhotoExportController controller;

  /// Where the folder picker starts on the internal drive: the top for an
  /// admin, the account's home for anyone else.
  final String internalRoot;

  @override
  State<PhotoExportSheet> createState() => _PhotoExportSheetState();
}

class _PhotoExportSheetState extends State<PhotoExportSheet> {
  PhotoExportController get _c => widget.controller;

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  Future<void> _chooseFolder() async {
    final serial = _c.serial;
    final folder = await ExportFolderDialog.show(
      context,
      driveName: serial.isEmpty ? 'Internal storage' : 'This drive',
      rootPath: serial.isEmpty ? widget.internalRoot : '',
      listFiles: _c.listFolder,
    );
    if (!mounted) return;
    if (folder != null) _c.selectFolder(folder);
  }

  Future<void> _export() async {
    final done = await _c.export();
    if (done != null && mounted) Navigator.of(context).pop(done);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _c,
    builder: (context, _) => PhotoExportForm(
      settings: _c.settings,
      photoCount: _c.photos.length,
      unavailableFormats: PhotoExportController.unavailableFormats,
      folderName: _c.folderName,
      allowDownload: _c.allowDownload,
      isExporting: _c.isExporting,
      error: _c.error,
      onChanged: _c.update,
      onChooseFolder: _chooseFolder,
      onExport: _export,
      onCancel: () => Navigator.of(context).pop(),
    ),
  );
}

/// Opens [PhotoExportSheet] for [photos] and, once it is done, says what
/// happened: the export was saved, downloaded, or is running under Jobs.
/// Answers whether anything was exported.
Future<bool> exportPhotosWithSheet(
  BuildContext context,
  List<({String serial, String relPath})> photos,
) async {
  final settings = AppSettings.instance;
  final count = photos.length;
  final done = await showQuarkSheet<PhotoExportDone>(
    context,
    title: count == 1 ? 'Export photo' : 'Export $count photos',
    builder: (sheetContext) => PhotoExportSheet(
      controller: PhotoExportController(photos: photos),
      internalRoot: landingPath(
        isAdmin: settings.isAdmin.value,
        username: settings.username,
      ),
    ),
  );
  if (done == null || !context.mounted) return false;
  showMessage(context, switch (done) {
    PhotoExportDone.written => 'Exported the photo',
    PhotoExportDone.downloaded => 'Downloaded the export',
    PhotoExportDone.queued => 'Exporting $count photos. Follow it in Jobs.',
  });
  return true;
}
