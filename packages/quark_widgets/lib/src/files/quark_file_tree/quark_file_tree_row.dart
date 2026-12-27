import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../core/quark_file_icon.dart';
import '../../core/quark_loader.dart';
import '../../models/quark_file_tree_item.dart';
import '../../theme/quark_tokens.dart';

/// One file or folder row of a `QuarkFileTree`.
///
/// A folder leads with a chevron, or a small [QuarkLoader] while its children
/// load; a file leads with a spacer so names line up. One dot per storage
/// device follows the name, then [trailing]. The row takes no keyboard focus
/// of its own: the tree moves a single focus between rows and draws it here
/// through [isFocused].
class QuarkFileTreeRow extends StatelessWidget {
  /// Creates the row for [node].
  const QuarkFileTreeRow({
    required this.node,
    required this.isSelected,
    required this.isFocused,
    required this.onTap,
    this.onContextMenu,
    this.trailing,
    super.key,
  });

  /// Width of one indentation level.
  static const double indentStep = 16;

  /// Indentation stops growing past this depth so deep paths keep room for
  /// their names in a narrow sidebar.
  static const int maxIndentDepth = 8;

  /// The leading inset of a row at [depth], before its chevron.
  static double indentFor(QuarkTokens tokens, int depth) =>
      tokens.spacingSm + math.min(depth, maxIndentDepth) * indentStep;

  /// The file or folder this row shows.
  final QuarkFileTreeNode node;

  /// Whether this row is the file open beside the tree.
  final bool isSelected;

  /// Whether the tree's keyboard focus is on this row.
  final bool isFocused;

  /// Toggles a folder or opens a file.
  final VoidCallback onTap;

  /// Opens the row's context menu at a global position: a long press or a
  /// secondary click.
  final ValueChanged<Offset>? onContextMenu;

  /// Drawn at the end of the row, outside the tap target (a menu button).
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = QuarkTokens.of(context);
    final devices = node.devices;

    return GestureDetector(
      excludeFromSemantics: true,
      onLongPressStart: onContextMenu == null
          ? null
          : (details) => onContextMenu!(details.globalPosition),
      onSecondaryTapUp: onContextMenu == null
          ? null
          : (details) => onContextMenu!(details.globalPosition),
      child: Material(
        color: isSelected
            ? tokens.primary.withValues(alpha: 0.12)
            : Colors.transparent,
        child: DecoratedBox(
          position: DecorationPosition.foreground,
          decoration: BoxDecoration(
            border: isFocused
                ? Border.all(color: tokens.focus, width: 2)
                : isSelected
                ? Border(left: BorderSide(color: tokens.primary, width: 2))
                : null,
          ),
          child: Row(
            children: [
              Expanded(
                child: Semantics(
                  key: ValueKey('file_tree_row_${node.id}'),
                  selected: isSelected,
                  expanded: node.isFolder ? node.isExpanded : null,
                  focused: isFocused,
                  child: InkWell(
                    mouseCursor: WidgetStateMouseCursor.clickable,
                    canRequestFocus: false,
                    onTap: onTap,
                    child: Padding(
                      padding: EdgeInsetsDirectional.only(
                        start: indentFor(tokens, node.depth),
                        end: tokens.spacingXs,
                      ),
                      child: Row(
                        children: [
                          SizedBox(
                            width: 20,
                            child: Center(
                              child: !node.isFolder
                                  ? null
                                  : node.isLoading
                                  ? const QuarkLoader(size: 14)
                                  : Icon(
                                      node.isExpanded
                                          ? QuarkIcons.expand_more
                                          : QuarkIcons.chevron_right,
                                      size: 18,
                                      color: tokens.mutedForeground,
                                    ),
                            ),
                          ),
                          SizedBox(width: tokens.spacingXs),
                          QuarkFileIcon(kind: node.kind, size: 18),
                          SizedBox(width: tokens.spacingSm),
                          Expanded(
                            child: Text(
                              node.name,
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
                          if (devices.isNotEmpty)
                            Semantics(
                              label:
                                  'On ${devices.map((d) => d.name).join(', ')}',
                              child: ExcludeSemantics(
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    for (final device in devices)
                                      Padding(
                                        padding: EdgeInsetsDirectional.only(
                                          start: tokens.spacingXs,
                                        ),
                                        child: DecoratedBox(
                                          decoration: BoxDecoration(
                                            color: device.color,
                                            shape: BoxShape.circle,
                                          ),
                                          child: const SizedBox.square(
                                            dimension: 8,
                                          ),
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              if (trailing != null) ExcludeFocus(child: trailing!),
            ],
          ),
        ),
      ),
    );
  }
}
