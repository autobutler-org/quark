import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../core/quark_menu_button.dart';
import '../../core/show_quark_menu.dart';
import '../../models/book_reader_style_item.dart';
import '../../models/quark_menu_entry.dart';
import '../../theme/quark_tokens.dart';
import 'reader_style_preview.dart';

/// One selectable style chip inside `QuarkReaderStylesSection`: a miniature
/// page preview, the style's name, an optional "Edited" label when the style
/// is active and modified, and an action menu for user-saved styles.
///
/// Key prefixes: `reader_style_<id>` on the chip, `reader_style_menu_<id>` on
/// the menu button, `reader_style_rename_<id>` and `reader_style_delete_<id>`
/// on its entries, and `reader_style_edited` on the edited indicator.
class ReaderStyleChip extends StatelessWidget {
  /// Creates a chip for [item].
  const ReaderStyleChip({
    required this.item,
    required this.selected,
    required this.edited,
    required this.onSelect,
    this.onRename,
    this.onDelete,
    this.enabled = true,
    super.key,
  });

  /// Minimum height so every chip meets touch-target guidelines.
  static const double minHeight = 48;

  /// Maximum width of a chip in the horizontal styles row so long names
  /// truncate cleanly instead of stretching across the panel.
  static const double maxWidth = 220;

  /// The style this chip represents.
  final BookReaderStyleItem item;

  /// Whether this style is currently selected.
  final bool selected;

  /// Whether this style is selected and the reader changed a control since
  /// picking it.
  final bool edited;

  /// Called when the chip is tapped.
  final VoidCallback onSelect;

  /// Called when Rename is chosen from a saved style's menu.
  final VoidCallback? onRename;

  /// Called when Delete is chosen from a saved style's menu.
  final VoidCallback? onDelete;

  /// Whether interactions are currently allowed.
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = QuarkTokens.of(context);
    final radius = BorderRadius.circular(tokens.radiusMd);
    final menuEntries = [
      if (!item.isBuiltIn && onRename != null)
        QuarkMenuEntry(
          key: ValueKey('reader_style_rename_${item.id}'),
          icon: QuarkIcons.edit_outlined,
          label: 'Rename',
          onSelected: onRename!,
        ),
      if (!item.isBuiltIn && onDelete != null)
        QuarkMenuEntry(
          key: ValueKey('reader_style_delete_${item.id}'),
          icon: QuarkIcons.delete_outline,
          label: 'Delete',
          destructive: true,
          onSelected: onDelete!,
        ),
    ];
    final hasMenu = menuEntries.isNotEmpty;
    final semanticsLabel = edited ? '${item.name}, edited' : item.name;

    return DecoratedBox(
      key: ValueKey('reader_style_${item.id}'),
      decoration: BoxDecoration(
        color: selected ? tokens.primary.withValues(alpha: 0.12) : tokens.card,
        borderRadius: radius,
        border: Border.all(
          color: selected ? tokens.primary : tokens.outline,
          width: selected ? 2 : 1,
        ),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(
          minHeight: minHeight,
          maxWidth: maxWidth,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: Semantics(
                button: true,
                selected: selected,
                label: semanticsLabel,
                excludeSemantics: true,
                onTap: enabled ? onSelect : null,
                child: InkWell(
                  mouseCursor: WidgetStateMouseCursor.clickable,
                  borderRadius: radius,
                  onTap: enabled ? onSelect : null,
                  onLongPress: enabled && hasMenu
                      ? () => showQuarkMenu(
                          context,
                          position: quarkMenuAnchor(context),
                          entries: menuEntries,
                        )
                      : null,
                  child: Padding(
                    padding: EdgeInsets.only(
                      left: tokens.spacingSm,
                      right: hasMenu ? tokens.spacingXs : tokens.spacingMd,
                      top: tokens.spacingXs,
                      bottom: tokens.spacingXs,
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      spacing: tokens.spacingSm,
                      children: [
                        ReaderStylePreview(
                          faces: item.previewFaces,
                          fontFamily: item.fontFamily,
                          fontWeight: item.fontWeight,
                        ),
                        Flexible(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                item.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.bodyMedium?.copyWith(
                                  color: selected
                                      ? tokens.primary
                                      : tokens.foreground,
                                  fontWeight: selected
                                      ? FontWeight.w600
                                      : FontWeight.w500,
                                ),
                              ),
                              if (edited)
                                Text(
                                  'Edited',
                                  key: const ValueKey('reader_style_edited'),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.labelSmall?.copyWith(
                                    color: tokens.mutedForeground,
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            if (hasMenu)
              QuarkMenuButton(
                key: ValueKey('reader_style_menu_${item.id}'),
                tooltip: 'Actions for ${item.name}',
                iconSize: 18,
                visualDensity: VisualDensity.compact,
                entries: enabled ? menuEntries : const [],
              ),
          ],
        ),
      ),
    );
  }
}
