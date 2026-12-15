import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/file_tree_controller.dart';
import 'package:quark/models/file_node.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/file_kind.dart';
import 'package:quark/widgets/file_browser/file_browser_view.dart';
import 'package:quark/widgets/file_browser/file_browser_view/file_menu.dart';
import 'package:quark/widgets/file_browser/file_browser_view/file_menu_button.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The left-hand folder tree panel in the wide-screen Files split view (#3242,
/// #328).
///
/// Renders a header with the current root label and a "Collapse all folders"
/// button (`file_tree_collapse_all`) when subfolders are expanded, then maps
/// [FileTreeController.entries] into a [QuarkFileTree], which builds only the
/// rows on screen and handles keyboard navigation. A row's id is
/// `<deviceSerial>:<apiPath>`, so its key is `file_tree_row_<serial>:<path>`.
///
/// On a Quark with more than one drive, each row carries a dot per drive it is
/// on, in the same color as that drive's tag in the Files list. Each row's
/// trailing button, long press, right-click and Shift+F10 open the standard
/// file menu, so a delete from the tree trashes through that drive's
/// namespace exactly as the list does.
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
    this.deviceSerials = const [],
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

  /// Serials of the Quark's drives in their listing order (`''` is the
  /// internal drive), so each keeps the color it has in the Files list.
  final List<String> deviceSerials;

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

  /// The tree row id for [node].
  static String idFor(FileNode node) => '${node.deviceSerial}:${node.apiPath}';

  FileMenu _menuFor(FileNode node) => FileMenu(
    item: node,
    menuActions: FileBrowserView.defaultMenuActions,
    extractingPaths: extractingPaths,
    inArchive: false,
    isSearchMode: false,
    isAdmin: isAdmin,
    onDispatchMenuAction: onDispatchMenuAction,
    onVersionHistory: onVersionHistory,
  );

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final textTheme = Theme.of(context).textTheme;
    final entries = controller.entries;

    // One color per drive (#3936): the Quark's drives in order, then any a
    // listing names that it lacks. Dots only mean something with two or more.
    final listed = <String>{
      for (final entry in entries)
        if (entry is FileTreeNodeEntry)
          for (final device in entry.node.onDevices) device.serial,
    };
    final serials = {...deviceSerials, ...listed};
    final colors = serials.length > 1
        ? DeviceTag.colorsFor(context, serials)
        : const <String, Color>{};

    final nodesById = <String, FileNode>{};
    String? selectedId;
    QuarkFileTreeItem toItem(FileTreeEntry entry) => switch (entry) {
      FileTreeNodeEntry(:final node) => QuarkFileTreeNode(
        id: idFor(node),
        depth: entry.depth,
        name: node.name,
        kind: fileIconKindForName(node.name, isDir: node.isDir),
        isExpanded: entry.isExpanded,
        isLoading: entry.isLoading,
        devices: [
          if (colors.isNotEmpty)
            for (final device in node.onDevices)
              QuarkFileTreeDevice(
                name: device.name,
                color: colors[device.serial]!,
              ),
        ],
      ),
      FileTreeEmptyEntry(:final parentPath) => QuarkFileTreeMessage(
        id: '$parentPath#empty',
        depth: entry.depth,
        parentId: parentPath,
        message: 'Empty folder',
      ),
      FileTreeErrorEntry(:final parentPath, :final error) =>
        QuarkFileTreeMessage(
          id: '$parentPath#error',
          depth: entry.depth,
          parentId: parentPath,
          message: Errors.message(error, 'load this folder'),
          isError: true,
        ),
    };
    final items = <QuarkFileTreeItem>[];
    for (final entry in entries) {
      if (entry is FileTreeNodeEntry) {
        final id = idFor(entry.node);
        nodesById[id] = entry.node;
        if (entry.isSelected) selectedId = id;
      }
      items.add(toItem(entry));
    }
    final isRootLoading =
        !controller.hasRootData && (isInitialLoad || controller.isRootLoading);
    final rootError = isRootLoading || controller.hasRootData
        ? null
        : controller.rootError;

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
        Expanded(
          child: rootError != null && errorBuilder != null
              ? errorBuilder!(context, rootError)
              : QuarkFileTree(
                  items: items,
                  selectedId: selectedId,
                  isLoading: isRootLoading,
                  error: rootError == null
                      ? null
                      : Errors.message(rootError, 'load your files'),
                  onRetry: onRetryRoot,
                  emptySubtext:
                      'Upload files or create a folder to get started.',
                  semanticLabel: rootLabel,
                  onToggle: (id) => onToggleFolder(nodesById[id]!),
                  onOpen: (id) => onSelectFile(nodesById[id]!),
                  onRetryFolder: controller.loadFolder,
                  onContextMenu: (id, position) =>
                      _menuFor(nodesById[id]!).showAt(context, position),
                  trailingBuilder: (context, node) =>
                      FileMenuButton(menu: _menuFor(nodesById[node.id]!)),
                ),
        ),
      ],
    );
  }
}
