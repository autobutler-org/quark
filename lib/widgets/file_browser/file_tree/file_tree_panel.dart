import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/file_tree_controller.dart';
import 'package:quark/models/file_node.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/widgets/file_browser/file_browser_view/file_menu.dart';
import 'package:quark/widgets/file_browser/file_tree/file_tree_row.dart';
import 'package:quark/widgets/file_browser/file_tree/file_tree_status_row.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The left-hand folder tree panel in the wide-screen Files split view (#3242).
///
/// Renders a header with the current root label and a "Collapse all folders"
/// button (`file_tree_collapse_all`) when subfolders are expanded, followed by a
/// lazy-loading [ListView.builder] over [FileTreeController.entries].
class FileTreePanel extends StatelessWidget {
  /// Creates a tree sidebar panel bound to [controller].
  const FileTreePanel({
    required this.controller,
    required this.rootLabel,
    required this.isInitialLoad,
    required this.isAdmin,
    required this.extractingPaths,
    required this.onToggleFolder,
    required this.onSelectFile,
    required this.onDispatchMenuAction,
    required this.onRetryRoot,
    this.onVersionHistory,
    this.errorBuilder,
    super.key,
  });

  /// Tree state and folder cache controller.
  final FileTreeController controller;

  /// Human-readable label for the current tree root.
  final String rootLabel;

  /// True while the page's initial load has not settled yet.
  final bool isInitialLoad;

  /// Whether the signed-in account is an admin (for context menu permissions).
  final bool isAdmin;

  /// `FileNode.apiPath` values currently extracting.
  final Set<String> extractingPaths;

  /// Called when a folder row is tapped to expand or collapse it.
  final ValueChanged<FileNode> onToggleFolder;

  /// Called when a file row is tapped to select it for preview.
  final ValueChanged<FileNode> onSelectFile;

  /// Dispatches a context menu action for an item in the tree.
  final FileMenuActionDispatch onDispatchMenuAction;

  /// Opens version history for a file or folder in the tree.
  final void Function(FileNode)? onVersionHistory;

  /// Retries loading the root folder after an error.
  final VoidCallback onRetryRoot;

  /// Optional custom error view when loading the root folder fails.
  final Widget Function(BuildContext context, Object error)? errorBuilder;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final textTheme = Theme.of(context).textTheme;
    final entries = controller.entries;

    final Widget content;
    if (!controller.hasRootData &&
        (isInitialLoad || controller.isRootLoading)) {
      content = const Center(child: QuarkLoader());
    } else if (!controller.hasRootData && controller.rootError != null) {
      content =
          errorBuilder?.call(context, controller.rootError!) ??
          EmptyStateWidget(
            icon: QuarkIcons.error_outline,
            headline: Errors.message(controller.rootError, 'load your files'),
            action: FilledButton(
              onPressed: onRetryRoot,
              child: const Text('Retry'),
            ),
          );
    } else if (entries.isEmpty) {
      content = const EmptyStateWidget(
        icon: QuarkIcons.folder_open,
        headline: 'No files yet',
        subtext: 'Upload files or create a folder to get started.',
      );
    } else {
      content = ListView.builder(
        itemCount: entries.length,
        itemBuilder: (context, index) {
          final entry = entries[index];
          return switch (entry) {
            FileTreeNodeEntry(
              :final node,
              :final depth,
              :final isExpanded,
              :final isLoading,
              :final isSelected,
            ) =>
              FileTreeRow(
                item: node,
                depth: depth,
                isExpanded: isExpanded,
                isLoading: isLoading,
                isSelected: isSelected,
                isAdmin: isAdmin,
                extractingPaths: extractingPaths,
                onTap: () =>
                    node.isDir ? onToggleFolder(node) : onSelectFile(node),
                onDispatchMenuAction: onDispatchMenuAction,
                onVersionHistory: onVersionHistory,
              ),
            FileTreeEmptyEntry() || FileTreeErrorEntry() => FileTreeStatusRow(
              entry: entry,
              onRetry: controller.loadFolder,
            ),
          };
        },
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          constraints: const BoxConstraints(
            minHeight: QuarkAppBarBottom.height,
          ),
          decoration: BoxDecoration(
            border: Border(bottom: BorderSide(color: tokens.border)),
          ),
          padding: EdgeInsets.only(
            left: tokens.spacingMd,
            right: tokens.spacingXs,
          ),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  rootLabel,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: textTheme.titleSmall?.copyWith(
                    color: tokens.secondaryForeground,
                  ),
                ),
              ),
              if (controller.hasExpandedFolders)
                QuarkBarIconButton(
                  key: const ValueKey('file_tree_collapse_all'),
                  icon: QuarkIcons.expand_less,
                  tooltip: 'Collapse all folders',
                  onPressed: controller.collapseAll,
                ),
            ],
          ),
        ),
        Expanded(child: content),
      ],
    );
  }
}
