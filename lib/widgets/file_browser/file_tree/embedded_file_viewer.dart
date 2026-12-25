// cspell:ignore gcode
import 'package:material_ui/material_ui.dart';
import 'package:quark/models/file_node.dart';
import 'package:quark/pages/code_viewer_page.dart';
import 'package:quark/pages/document_editor_page.dart';
import 'package:quark/pages/document_viewer_page.dart';
import 'package:quark/pages/file_viewer_page.dart';
import 'package:quark/pages/gcode_viewer_page.dart';
import 'package:quark/pages/generic_file_viewer_page.dart';
import 'package:quark/pages/markdown_viewer_page.dart';
import 'package:quark/pages/model_viewer_page.dart';
import 'package:quark/pages/plaintext_editor_page.dart';
import 'package:quark/pages/presentation_viewer_page.dart';
import 'package:quark/pages/slide_editor_page.dart';
import 'package:quark/pages/spreadsheet_editor_page.dart';
import 'package:quark/pages/workbook_viewer_page.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/utils/code_viewer_files.dart';
import 'package:quark/utils/document_viewer_files.dart';
import 'package:quark/utils/file_browser_path_utils.dart';
import 'package:quark/utils/file_kind.dart';
import 'package:quark/utils/file_viewer_actions.dart';
import 'package:quark/utils/gcode_viewer_files.dart';
import 'package:quark/utils/markdown_viewer_files.dart';
import 'package:quark/utils/model_viewer_files.dart';
import 'package:quark/utils/presentation_viewer_files.dart';
import 'package:quark/utils/workbook_viewer_files.dart';
import 'package:quark/widgets/layout/embedded_file_pane_scope.dart';
import 'package:quark/widgets/layout/embedded_file_viewer_header.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The right-hand preview/editor pane in the wide-screen Files split view
/// (#3242).
///
/// Renders a clear empty state (`Select a file to preview`) when [selectedFile]
/// is null. Otherwise, wraps the appropriate viewer or editor in an
/// [EmbeddedFilePaneScope], respecting cross-app grants (#4119) for `.qdoc`,
/// `.qsheet`, and `.qslide` and keying each file view by serial, path, and
/// edit mode so rapid selection changes cleanly dispose previous controllers
/// and ignore stale async responses.
class EmbeddedFileViewer extends StatefulWidget {
  /// Creates the embedded right-hand viewer pane.
  const EmbeddedFileViewer({
    required this.selectedFile,
    required this.isSidebarCollapsed,
    required this.onToggleSidebar,
    required this.onOpenFullPage,
    this.onBrowseArchive,
    this.onConvertSpreadsheet,
    this.onSelectFilePath,
    this.onFileDeleted,
    this.viewerBuilder,
    this.reloads = 0,
    super.key,
  });

  /// The currently selected file, or null for the empty preview state.
  final FileNode? selectedFile;

  /// Changes when the app replaced the content of [selectedFile], which then
  /// opens afresh.
  final int reloads;

  /// Whether the left file tree sidebar is currently collapsed.
  final bool isSidebarCollapsed;

  /// Collapses or expands the left file tree sidebar.
  final VoidCallback onToggleSidebar;

  /// Opens [selectedFile] in its full standalone viewer/editor route.
  final ValueChanged<FileNode> onOpenFullPage;

  /// Opens an archive file in the browser's archive view.
  final ValueChanged<FileNode>? onBrowseArchive;

  /// Offers CSV conversion to `.qsheet` when Sheets is granted.
  final ValueChanged<FileNode>? onConvertSpreadsheet;

  /// Selects another file path inside the right pane (for in-document links
  /// or newly converted `.qdoc` files).
  final void Function(String path, String serial)? onSelectFilePath;

  /// Called when the embedded viewer deletes or closes its file.
  final VoidCallback? onFileDeleted;

  /// Optional test override replacing the concrete viewer/editor page builder.
  final Widget Function(BuildContext context, FileNode file)? viewerBuilder;

  @override
  State<EmbeddedFileViewer> createState() => _EmbeddedFileViewerState();
}

class _EmbeddedFileViewerState extends State<EmbeddedFileViewer> {
  bool _editingPlaintext = false;

  @override
  void didUpdateWidget(covariant EmbeddedFileViewer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.selectedFile?.apiPath != widget.selectedFile?.apiPath ||
        oldWidget.selectedFile?.deviceSerial !=
            widget.selectedFile?.deviceSerial) {
      _editingPlaintext = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final file = widget.selectedFile;
    if (file == null) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          EmbeddedFileViewerHeader(
            title: '',
            isSidebarCollapsed: widget.isSidebarCollapsed,
            onToggleSidebar: widget.onToggleSidebar,
          ),
          const Expanded(
            child: EmptyStateWidget(
              icon: QuarkIcons.folder_open,
              headline: 'Select a file to preview',
              subtext:
                  'Choose a file from the tree on the left to view or edit it here.',
            ),
          ),
        ],
      );
    }

    return ListenableBuilder(
      listenable: AppSettings.instance.apps,
      builder: (context, _) {
        final apps = AppSettings.instance.effectiveApps;
        final kind = fileKindForName(file.name);
        final viewerKey = ValueKey(
          '${file.deviceSerial}:${file.apiPath}:${widget.reloads}:'
          '${_editingPlaintext ? 'edit' : 'view'}',
        );

        final extraActions = <Widget>[
          if (kind == FileKind.archive && widget.onBrowseArchive != null)
            QuarkBarChip(
              key: const ValueKey('embedded_viewer_browse_archive'),
              icon: QuarkIcons.folder_open,
              label: 'Browse contents',
              onPressed: () => widget.onBrowseArchive!(file),
            )
          else if (kind == FileKind.csv &&
              apps.contains(AppId.sheets) &&
              widget.onConvertSpreadsheet != null)
            QuarkBarChip(
              key: const ValueKey('embedded_viewer_convert_sheet'),
              icon: QuarkIcons.table_chart,
              label: 'Convert to .qsheet',
              onPressed: () => widget.onConvertSpreadsheet!(file),
            ),
        ];

        final Widget viewer;
        if (widget.viewerBuilder != null) {
          viewer = KeyedSubtree(
            key: viewerKey,
            child: widget.viewerBuilder!(context, file),
          );
        } else if (_editingPlaintext) {
          viewer = PlaintextEditorPage(
            key: viewerKey,
            filePath: file.apiPath,
            deviceSerial: file.deviceSerial,
          );
        } else if (opensInCodeViewer(file.name)) {
          viewer = CodeViewerPage(
            key: viewerKey,
            filePath: file.apiPath,
            deviceSerial: file.deviceSerial,
          );
        } else if (opensInMarkdownViewer(file.name)) {
          viewer = MarkdownViewerPage(
            key: viewerKey,
            filePath: file.apiPath,
            deviceSerial: file.deviceSerial,
          );
        } else if (opensInModelViewer(file.name)) {
          viewer = ModelViewerPage(
            key: viewerKey,
            filePath: file.apiPath,
            deviceSerial: file.deviceSerial,
          );
        } else if (opensInGcodeViewer(file.name)) {
          viewer = GcodeViewerPage(
            key: viewerKey,
            filePath: file.apiPath,
            deviceSerial: file.deviceSerial,
          );
        } else if (opensInDocumentViewer(file.name)) {
          viewer = DocumentViewerPage(
            key: viewerKey,
            filePath: file.apiPath,
            deviceSerial: file.deviceSerial,
          );
        } else if (opensInWorkbookViewer(file.name)) {
          viewer = WorkbookViewerPage(
            key: viewerKey,
            filePath: file.apiPath,
            deviceSerial: file.deviceSerial,
          );
        } else if (opensInPresentationViewer(file.name)) {
          viewer = PresentationViewerPage(
            key: viewerKey,
            filePath: file.apiPath,
            deviceSerial: file.deviceSerial,
          );
        } else {
          viewer = switch (kind) {
            FileKind.qdoc when apps.contains(AppId.docs) => DocumentEditorPage(
              key: viewerKey,
              filePath: file.apiPath,
              deviceSerial: file.deviceSerial,
            ),
            FileKind.qsheet when apps.contains(AppId.sheets) =>
              SpreadsheetEditorPage(
                key: viewerKey,
                filePath: file.apiPath,
                deviceSerial: file.deviceSerial,
              ),
            FileKind.qslide when apps.contains(AppId.slides) => SlideEditorPage(
              key: viewerKey,
              filePath: file.apiPath,
              deviceSerial: file.deviceSerial,
            ),
            FileKind.image ||
            FileKind.svg ||
            FileKind.audio ||
            FileKind.video ||
            FileKind.pdf => FileViewerPage(
              key: viewerKey,
              filePath: file.apiPath,
              serial: file.deviceSerial,
              initialNode: file,
            ),
            _ => GenericFileViewerPage(key: viewerKey, node: file),
          };
        }

        return EmbeddedFilePaneScope(
          isSidebarCollapsed: widget.isSidebarCollapsed,
          onToggleSidebar: widget.onToggleSidebar,
          onOpenFullPage: () => widget.onOpenFullPage(file),
          onDownload: () => downloadViewedFile(
            context,
            path: file.apiPath,
            serial: serialOrNull(file.deviceSerial),
            name: file.name,
          ),
          onEditPlaintext: () => setState(() => _editingPlaintext = true),
          onClosePlaintextEdit: () => setState(() => _editingPlaintext = false),
          onSelectFilePath: widget.onSelectFilePath,
          onCloseViewer: widget.onFileDeleted,
          extraActions: extraActions,
          child: viewer,
        );
      },
    );
  }
}
