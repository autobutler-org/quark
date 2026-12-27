import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/workbook_viewer_controller.dart';
import 'package:quark/router.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/utils/document_properties_files.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/file_browser_dialog_utils.dart';
import 'package:quark/utils/file_browser_path_utils.dart';
import 'package:quark/utils/file_page_navigation.dart';
import 'package:quark/utils/file_viewer_actions.dart';
import 'package:quark/utils/workbook_viewer_files.dart';
import 'package:quark/widgets/document_properties_sheet.dart';
import 'package:quark/widgets/layout/embedded_file_pane_scope.dart';
import 'package:quark/widgets/layout/file_route_chrome.dart';
import 'package:quark/widgets/workbook_viewer/workbook_convert_conflict_dialog.dart';
import 'package:quark/widgets/workbook_viewer/workbook_viewer_body.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The read-only workbook viewer at `/workbook/<path>` (#3272): a workbook
/// (`.xlsx`, `.xlsm`, `.ods`, `.xls`) drawn in a read-only `DataSheet` with a
/// tab strip to switch sheets, as the Quark read it.
///
/// "Open as Quark sheet" (shown when the account holds [AppId.sheets], #4119)
/// writes the workbook as a `.qsheet` beside it and opens that in the editor;
/// the original is never changed. When that `.qsheet` is already there, the
/// reader chooses between opening it and replacing it with a fresh copy.
/// Download saves the original file. Properties is left out for an `.xls`,
/// which the Quark reads no metadata from.
///
/// Keys: `workbook_viewer_open_as_sheet`, `workbook_viewer_properties`, and
/// `workbook_viewer_download`.
class WorkbookViewerPage extends StatefulWidget {
  /// The file's files-relative path.
  final String filePath;

  /// The device the file is on, empty for the internal drive.
  final String deviceSerial;

  /// The viewer's state; a test passes one with fake reads.
  final WorkbookViewerController? controller;

  /// Creates the read-only workbook viewer page.
  const WorkbookViewerPage({
    required this.filePath,
    this.deviceSerial = '',
    this.controller,
    super.key,
  });

  @override
  State<WorkbookViewerPage> createState() => _WorkbookViewerPageState();
}

class _WorkbookViewerPageState extends State<WorkbookViewerPage> {
  late final WorkbookViewerController _controller =
      widget.controller ??
      WorkbookViewerController(
        path: widget.filePath,
        serial: serialOrNull(widget.deviceSerial),
      );

  String get _name => widget.filePath.split('/').last;

  @override
  void initState() {
    super.initState();
    _controller.load();
  }

  @override
  void dispose() {
    if (widget.controller == null) _controller.dispose();
    super.dispose();
  }

  void _openSheet(String path) {
    final embedded = EmbeddedFilePaneScope.maybeOfUnwatched(context);
    if (embedded?.onSelectFilePath != null) {
      embedded!.onSelectFilePath!(path, widget.deviceSerial);
      return;
    }
    openFilePage(
      GoRouter.of(context),
      AppRoutes.sheetFile(
        path,
        serial: widget.deviceSerial,
        // Back from the editor returns here.
        from: GoRouter.maybeOf(context) != null
            ? GoRouterState.of(context).uri.toString()
            : null,
      ),
    );
  }

  Future<void> _convert({bool overwrite = false}) async {
    try {
      final qsheetPath = await _controller.convert(overwrite: overwrite);
      if (!mounted) return;
      _openSheet(qsheetPath);
    } catch (e) {
      if (!mounted) return;
      if (e is ApiException && e.statusCode == 409 && !overwrite) {
        await _resolveConflict();
        return;
      }
      showMessage(context, Errors.message(e, 'convert the spreadsheet'));
    }
  }

  /// The `.qsheet` is already there: open it, replace it, or leave both alone.
  Future<void> _resolveConflict() async {
    final existing = siblingQsheetPath(widget.filePath);
    final choice = await showDialog<WorkbookConvertConflictChoice>(
      context: context,
      builder: (_) => WorkbookConvertConflictDialog(
        qsheetName: existing.split('/').last,
        sourceName: _name,
      ),
    );
    if (!mounted) return;
    switch (choice) {
      case WorkbookConvertConflictChoice.replace:
        await _convert(overwrite: true);
      case WorkbookConvertConflictChoice.openExisting:
        _openSheet(existing);
      case null:
        break;
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([_controller, AppSettings.instance.apps]),
      builder: (context, _) => FileRouteChrome(
        filePath: widget.filePath,
        deviceSerial: widget.deviceSerial,
        hasDownloadAction: true,
        actions: [
          if (AppSettings.instance.hasApp(AppId.sheets))
            QuarkBarChip(
              key: const ValueKey('workbook_viewer_open_as_sheet'),
              icon: QuarkIcons.table_chart,
              label: 'Open as Quark sheet',
              tooltip: 'Open as Quark sheet',
              onPressed: _controller.canConvert ? _convert : null,
            ),
          if (supportsDocumentProperties(widget.filePath))
            QuarkBarIconButton(
              key: const ValueKey('workbook_viewer_properties'),
              icon: QuarkIcons.info_outline,
              tooltip: 'Properties',
              onPressed: () =>
                  showControllerPropertiesSheet(context, _controller),
            ),
          QuarkBarIconButton(
            key: const ValueKey('workbook_viewer_download'),
            icon: QuarkIcons.download_outlined,
            tooltip: 'Download',
            onPressed: () => downloadViewedFile(
              context,
              path: widget.filePath,
              serial: serialOrNull(widget.deviceSerial),
              name: _name,
            ),
          ),
        ],
        body: SafeArea(
          top: false,
          child: WorkbookViewerBody(controller: _controller),
        ),
      ),
    );
  }
}
