import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../theme/quark_tokens.dart';

/// One tab of a [SheetTabStrip]: the sheet's name, and the menu of actions
/// on it.
///
/// Tapping an unselected tab calls [onSelect]. Tapping the selected tab, or
/// long-pressing any tab, opens the menu anchored to the tab. Every tab also
/// has a menu button (a ⋮, "Sheet options") pinned to its right edge that
/// opens the same menu without selecting the tab, so keyboard and
/// screen-reader users can reach it. Every tab is 160 wide; a long name is
/// cut short with an ellipsis before the button. A menu entry whose callback is null is
/// shown disabled.
///
/// A tab without [hasMenu] has no menu button and no menu: a tap selects it
/// and a long press does nothing.
///
/// A [compact] tab, on a phone, is a chip as wide as its name, with no menu
/// button: tapping it selects it and long-pressing it opens the menu.
///
/// A part of `SheetTabStrip`, tested through it.
///
/// Key prefixes: `sheet_tab_<index>` on the tab, `sheet_tab_menu_button_<index>`
/// on each tab's menu button, and `sheet_tab_menu_<action>` on each menu
/// entry (`rename`, `duplicate`, `move_left`, `move_right`,
/// `delete`).
class SheetTab extends StatelessWidget {
  /// Creates the tab at [index], labeled [name].
  const SheetTab({
    required this.index,
    required this.name,
    required this.isSelected,
    required this.onSelect,
    required this.onRename,
    required this.onDuplicate,
    required this.onMoveLeft,
    required this.onMoveRight,
    required this.onDelete,
    this.compact = false,
    this.hasMenu = true,
    super.key,
  });

  /// Where this tab sits in the strip. Also the source of its key.
  final int index;

  /// The sheet's name, shown on the tab.
  final String name;

  /// Whether this is the sheet the editor is showing.
  final bool isSelected;

  /// Selects this tab. Called on a tap while it is not selected.
  final VoidCallback onSelect;

  /// Renames this sheet, from the menu.
  final VoidCallback onRename;

  /// Duplicates this sheet, from the menu.
  final VoidCallback onDuplicate;

  /// Moves this sheet one place left, from the menu. Null disables the entry.
  final VoidCallback? onMoveLeft;

  /// Moves this sheet one place right, from the menu. Null disables the
  /// entry.
  final VoidCallback? onMoveRight;

  /// Deletes this sheet, from the menu. Null disables the entry.
  final VoidCallback? onDelete;

  /// Whether to draw the tab as a phone's chip.
  final bool compact;

  /// Whether the tab offers its menu; false on a read-only strip.
  final bool hasMenu;

  Future<void> _openMenu(BuildContext context) async {
    final tokens = QuarkTokens.of(context);
    final tab = context.findRenderObject()! as RenderBox;
    final overlay =
        Overlay.of(context).context.findRenderObject()! as RenderBox;
    final topLeft = tab.localToGlobal(Offset.zero, ancestor: overlay);
    final entries = <(String, String, VoidCallback?)>[
      ('rename', 'Rename', onRename),
      ('duplicate', 'Duplicate', onDuplicate),
      ('move_left', 'Move left', onMoveLeft),
      ('move_right', 'Move right', onMoveRight),
      ('delete', 'Delete', onDelete),
    ];

    final chosen = await showMenu<VoidCallback>(
      context: context,
      position: RelativeRect.fromRect(
        topLeft & tab.size,
        Offset.zero & overlay.size,
      ),
      items: [
        for (final (action, label, callback) in entries)
          PopupMenuItem(
            key: ValueKey('sheet_tab_menu_$action'),
            value: callback,
            enabled: callback != null,
            child: Text(
              label,
              style: action == 'delete' && callback != null
                  ? TextStyle(color: tokens.error)
                  : null,
            ),
          ),
      ],
    );
    chosen?.call();
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final label = Text(
      name,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        color: isSelected ? tokens.foreground : tokens.mutedForeground,
        fontWeight: isSelected ? FontWeight.w600 : null,
      ),
    );

    if (compact) {
      final shape = StadiumBorder(
        side: BorderSide(color: isSelected ? tokens.primary : tokens.border),
      );
      // The chip is drawn inside the strip's 48dp height, which stays its
      // touch target.
      return Semantics(
        button: true,
        selected: isSelected,
        onLongPressHint: hasMenu ? 'Sheet options' : null,
        child: InkWell(
          mouseCursor: WidgetStateMouseCursor.clickable,
          key: ValueKey('sheet_tab_$index'),
          customBorder: shape,
          onTap: onSelect,
          onLongPress: hasMenu ? () => _openMenu(context) : null,
          child: Center(
            // Grows past 32 with large text, up to the strip's height.
            child: Container(
              constraints: const BoxConstraints(minHeight: 32, maxWidth: 200),
              padding: EdgeInsets.symmetric(horizontal: tokens.spacingMd),
              decoration: ShapeDecoration(
                shape: shape,
                color: isSelected ? tokens.card : null,
              ),
              child: Center(widthFactor: 1, heightFactor: 1, child: label),
            ),
          ),
        ),
      );
    }

    // A screen reader announces the tab as a button named for its sheet, and
    // says which one the editor is showing.
    return Semantics(
      button: true,
      selected: isSelected,
      child: InkWell(
        mouseCursor: WidgetStateMouseCursor.clickable,
        key: ValueKey('sheet_tab_$index'),
        onTap: hasMenu && isSelected ? () => _openMenu(context) : onSelect,
        onLongPress: hasMenu ? () => _openMenu(context) : null,
        child: Container(
          width: 160,
          padding: EdgeInsets.only(
            left: tokens.spacingMd,
            right: tokens.spacingXs,
          ),
          color: isSelected ? tokens.card : null,
          // Painted over the tab rather than inset from it, so the borders
          // take nothing from the menu button's 48dp touch target (#2605).
          foregroundDecoration: BoxDecoration(
            border: Border(
              top: BorderSide(
                color: isSelected ? tokens.primary : tokens.border,
                width: 2,
              ),
              right: BorderSide(color: tokens.border),
            ),
          ),
          child: Row(
            children: [
              Expanded(child: label),
              if (hasMenu)
                IconButton(
                  key: ValueKey('sheet_tab_menu_button_$index'),
                  tooltip: 'Sheet options',
                  icon: const Icon(QuarkIcons.more_vert),
                  iconSize: 16,
                  color: tokens.secondaryForeground,
                  padding: EdgeInsets.zero,
                  // A 24px glyph box inside the 48dp touch target Material pads
                  // it to (#2605).
                  constraints: const BoxConstraints.tightFor(
                    width: 24,
                    height: 24,
                  ),
                  onPressed: () => _openMenu(context),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
