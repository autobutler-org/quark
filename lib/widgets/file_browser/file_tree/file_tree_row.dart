import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:quark/models/file_node.dart';
import 'package:quark/utils/file_kind.dart';
import 'package:quark/widgets/file_browser/file_browser_view.dart';
import 'package:quark/widgets/file_browser/file_browser_view/file_menu.dart';
import 'package:quark/widgets/file_browser/file_browser_view/file_menu_button.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// One folder or file row inside the Files tree sidebar (#3242).
///
/// Folders show an expand/collapse chevron (or a small [QuarkLoader] while
/// fetching children); files show a leading spacer aligned with sibling
/// folders, a [QuarkFileIcon], and an active highlight when [isSelected].
/// Every row keeps at least a 48dp touch target and offers the standard file
/// context menu via its trailing button, long press, or right-click.
class FileTreeRow extends StatelessWidget {
  /// Creates a tree row for [item] at indentation [depth].
  const FileTreeRow({
    required this.item,
    required this.depth,
    required this.isExpanded,
    required this.isLoading,
    required this.isSelected,
    required this.isAdmin,
    required this.extractingPaths,
    required this.onTap,
    required this.onDispatchMenuAction,
    this.onVersionHistory,
    super.key,
  });

  /// The file or folder represented by this row.
  final FileNode item;

  /// Zero-based indentation depth in the tree.
  final int depth;

  /// Whether this directory row is currently expanded.
  final bool isExpanded;

  /// Whether this directory's initial fetch is in progress.
  final bool isLoading;

  /// Whether this file is currently previewed in the right pane.
  final bool isSelected;

  /// Passed to [FileMenu.isAdmin] to gate structural directory actions.
  final bool isAdmin;

  /// `FileNode.apiPath` values currently extracting.
  final Set<String> extractingPaths;

  /// Invoked when the row itself is tapped (toggles folders, selects files).
  final VoidCallback onTap;

  /// Dispatches a context menu action for [item].
  final FileMenuActionDispatch onDispatchMenuAction;

  /// Opens version history for [item], when supported.
  final void Function(FileNode)? onVersionHistory;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = QuarkTokens.of(context);
    final menu = FileMenu(
      item: item,
      menuActions: FileBrowserView.defaultMenuActions,
      extractingPaths: extractingPaths,
      inArchive: false,
      isSearchMode: false,
      isAdmin: isAdmin,
      onDispatchMenuAction: onDispatchMenuAction,
      onVersionHistory: onVersionHistory,
    );
    final indent = tokens.spacingSm + math.min(depth, 8) * 16.0;

    return GestureDetector(
      excludeFromSemantics: true,
      onLongPressStart: (details) =>
          menu.showAt(context, details.globalPosition),
      onSecondaryTapUp: (details) =>
          menu.showAt(context, details.globalPosition),
      child: Material(
        color: isSelected
            ? tokens.primary.withValues(alpha: 0.12)
            : Colors.transparent,
        child: DecoratedBox(
          decoration: BoxDecoration(
            border: isSelected
                ? Border(left: BorderSide(color: tokens.primary, width: 2))
                : null,
          ),
          child: Row(
            children: [
              Expanded(
                child: Semantics(
                  key: ValueKey(
                    'file_tree_row_${item.deviceSerial}:${item.apiPath}',
                  ),
                  selected: isSelected,
                  expanded: item.isDir ? isExpanded : null,
                  child: InkWell(
                    onTap: onTap,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(
                        minHeight: kMinInteractiveDimension,
                      ),
                      child: Padding(
                        padding: EdgeInsets.only(
                          left: indent,
                          right: tokens.spacingXs,
                        ),
                        child: Row(
                          children: [
                            SizedBox(
                              width: 20,
                              child: Center(
                                child: item.isDir
                                    ? (isLoading
                                          ? const QuarkLoader(size: 14)
                                          : Icon(
                                              isExpanded
                                                  ? QuarkIcons.expand_more
                                                  : QuarkIcons.chevron_right,
                                              size: 18,
                                              color: tokens.mutedForeground,
                                            ))
                                    : const SizedBox.shrink(),
                              ),
                            ),
                            SizedBox(width: tokens.spacingXs),
                            QuarkFileIcon(
                              kind: fileIconKindForName(
                                item.name,
                                isDir: item.isDir,
                              ),
                              size: 18,
                            ),
                            SizedBox(width: tokens.spacingSm),
                            Expanded(
                              child: Text(
                                item.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.bodyMedium?.copyWith(
                                  color: isSelected
                                      ? tokens.primary
                                      : tokens.foreground,
                                  fontWeight: isSelected
                                      ? FontWeight.w600
                                      : FontWeight.w400,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              FileMenuButton(menu: menu),
            ],
          ),
        ),
      ),
    );
  }
}
