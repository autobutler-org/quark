import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/file_tree_controller.dart';
import 'package:quark/models/file_node.dart';
import 'package:quark/widgets/file_browser/file_browser_view/file_menu.dart';
import 'package:quark/widgets/file_browser/file_tree/embedded_file_viewer.dart';
import 'package:quark/widgets/file_browser/file_tree/file_tree_panel.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Wide-screen Files split view (#3242): a resizable, collapsible [FileTreePanel]
/// on the left beside an [EmbeddedFileViewer] on the right.
class FileBrowserSplitView extends StatelessWidget {
  /// Creates the split file tree and viewer layout.
  const FileBrowserSplitView({
    required this.controller,
    required this.rootLabel,
    required this.sidebarWidth,
    required this.isSidebarCollapsed,
    required this.onSidebarWidthChanged,
    required this.onSidebarCollapsedChanged,
    required this.isInitialLoad,
    required this.isAdmin,
    required this.extractingPaths,
    required this.onToggleFolder,
    required this.onSelectFile,
    required this.onDispatchMenuAction,
    required this.onRetryRoot,
    required this.onOpenFullPage,
    this.deviceSerials = const [],
    this.onVersionHistory,
    this.errorBuilder,
    this.onBrowseArchive,
    this.onConvertSpreadsheet,
    this.onSelectFilePath,
    this.onFileDeleted,
    this.viewerBuilder,
    super.key,
  });

  /// Tree state and lazy folder loader.
  final FileTreeController controller;

  /// Human-readable label shown at the top of the tree panel.
  final String rootLabel;

  /// Width of the left tree pane when open.
  final double sidebarWidth;

  /// Whether the left tree pane is collapsed to its resize handle.
  final bool isSidebarCollapsed;

  /// Called when the user drags or keyboard-resizes the tree pane.
  final ValueChanged<double> onSidebarWidthChanged;

  /// Called when the tree pane is collapsed or reopened.
  final ValueChanged<bool> onSidebarCollapsedChanged;

  /// True while the initial root listing is still in flight.
  final bool isInitialLoad;

  /// Whether the signed-in account is an admin (for context menu permissions).
  final bool isAdmin;

  /// `FileNode.apiPath` values currently extracting.
  final Set<String> extractingPaths;

  /// Serials of the Quark's drives in their listing order, so the tree colors
  /// each drive the way the Files list does.
  final List<String> deviceSerials;

  /// Called when a folder row is tapped.
  final ValueChanged<FileNode> onToggleFolder;

  /// Called when a file row is tapped.
  final ValueChanged<FileNode> onSelectFile;

  /// Dispatches a context menu action for a node in the tree.
  final FileMenuActionDispatch onDispatchMenuAction;

  /// Retries loading the root folder when an initial load failed.
  final VoidCallback onRetryRoot;

  /// Opens the currently selected file in its full standalone page.
  final ValueChanged<FileNode> onOpenFullPage;

  /// Opens version history for a node in the tree.
  final void Function(FileNode)? onVersionHistory;

  /// Optional custom error builder for the root folder failure state.
  final Widget Function(BuildContext context, Object error)? errorBuilder;

  /// Opens an archive file in the browser's archive mode.
  final ValueChanged<FileNode>? onBrowseArchive;

  /// Converts a CSV or XLSX file to `.qsheet` when Sheets is granted.
  final ValueChanged<FileNode>? onConvertSpreadsheet;

  /// Selects another file path in the right pane (e.g., from a link).
  final void Function(String path, String serial)? onSelectFilePath;

  /// Called when the embedded viewer deletes or closes its file.
  final VoidCallback? onFileDeleted;

  /// Optional test override replacing the concrete viewer/editor page builder.
  final Widget Function(BuildContext context, FileNode file)? viewerBuilder;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final split = isSidebarCollapsed
        ? null
        : QuarkDisplayFeatures.of(
            context,
          ).splitFor(direction: Directionality.of(context));
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final treeSurface = Material(
          key: const ValueKey('file_tree_sidebar'),
          color: tokens.sidebar,
          child: FileTreePanel(
            controller: controller,
            rootLabel: rootLabel,
            isInitialLoad: isInitialLoad,
            isAdmin: isAdmin,
            extractingPaths: extractingPaths,
            deviceSerials: deviceSerials,
            onToggleFolder: onToggleFolder,
            onSelectFile: onSelectFile,
            onDispatchMenuAction: onDispatchMenuAction,
            onVersionHistory: onVersionHistory,
            onRetryRoot: onRetryRoot,
            errorBuilder: errorBuilder,
          ),
        );
        final viewerSurface = Material(
          color: tokens.background,
          child: EmbeddedFileViewer(
            selectedFile: controller.selectedFile,
            reloads: controller.selectedReloads,
            isSidebarCollapsed: isSidebarCollapsed,
            onToggleSidebar: () =>
                onSidebarCollapsedChanged(!isSidebarCollapsed),
            onOpenFullPage: onOpenFullPage,
            onBrowseArchive: onBrowseArchive,
            onConvertSpreadsheet: onConvertSpreadsheet,
            onSelectFilePath: onSelectFilePath,
            onFileDeleted: onFileDeleted,
            viewerBuilder: viewerBuilder,
          ),
        );
        return Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            QuarkResizablePane(
              id: 'files_tree',
              semanticLabel: 'Resize file tree',
              width: split?.paneWidth ?? sidebarWidth,
              defaultWidth: QuarkSplitView.defaultSidebarWidth,
              minWidth: split == null ? QuarkResizablePane.defaultMinWidth : 0,
              maxWidth: split == null
                  ? QuarkResizablePane.defaultMaxWidth
                  : double.infinity,
              maxFraction: split == null
                  ? QuarkResizablePane.defaultMaxFraction
                  : 1,
              seamWidth: split?.seamWidth ?? QuarkResizablePane.handleWidth,
              isCollapsed: isSidebarCollapsed,
              onWidthChanged: onSidebarWidthChanged,
              onCollapsedChanged: onSidebarCollapsedChanged,
              child: split == null
                  ? treeSurface
                  : QuarkDisplayFeatures.scopeToSubScreen(
                      context,
                      split.paneSubScreen,
                      child: treeSurface,
                    ),
            ),
            Expanded(
              child: split == null
                  ? viewerSurface
                  : QuarkDisplayFeatures.scopeToSubScreen(
                      context,
                      split.contentSubScreen,
                      child: viewerSurface,
                    ),
            ),
          ],
        );
      },
    );
  }
}
