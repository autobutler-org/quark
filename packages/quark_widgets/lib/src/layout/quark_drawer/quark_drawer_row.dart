import 'package:material_ui/material_ui.dart';

import '../../models/quark_menu_entry.dart';
import '../../core/show_quark_menu.dart';
import '../../theme/quark_tokens.dart';
import 'quark_drawer_drag_listener.dart';
import 'quark_drawer_unread_dot.dart';

/// One destination in `QuarkDrawer`: an icon, a label, an optional trailing
/// [QuarkDrawerUnreadDot] when [unread] is set, and an optional menu of
/// [menuEntries] on right-click or a long press (#5731). With a [dragIndex],
/// holding the row lifts it for reordering instead (#5264).
///
/// A part of `QuarkDrawer`, which keys it `drawer_<section>` and keys its dot
/// and menu items, and tested through it.
class QuarkDrawerRow extends StatelessWidget {
  /// Creates the row for [label].
  const QuarkDrawerRow({
    required this.icon,
    required this.label,
    this.selected = false,
    this.unread = false,
    this.unreadKey,
    this.menuEntries = const [],
    this.dragIndex,
    this.onTap,
    super.key,
  });

  /// The row's leading icon.
  final IconData icon;

  /// The destination's name, such as "Photos".
  final String label;

  /// Whether this is the page the drawer was opened from.
  final bool selected;

  /// Whether to end the label in an unread dot.
  final bool unread;

  /// The key on the unread dot, so a test or a `.probe` script can find it.
  final Key? unreadKey;

  /// Optional menu actions offered on right-click, and on a long press when
  /// there is no [dragIndex]. Empty offers no menu.
  final List<QuarkMenuEntry> menuEntries;

  /// The row's place in the reorderable list it sits in. Null, for a row
  /// outside one, leaves it fixed.
  final int? dragIndex;

  /// Called when the row is tapped. Null draws it disabled.
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final dragIndex = this.dragIndex;
    final tile = ListTile(
      leading: Icon(icon),
      titleTextStyle: Theme.of(context).textTheme.bodyMedium?.copyWith(
        fontWeight: selected ? FontWeight.w600 : null,
      ),
      title: unread
          ? Row(
              children: [
                Flexible(child: Text(label)),
                SizedBox(width: tokens.spacingSm),
                QuarkDrawerUnreadDot(key: unreadKey),
              ],
            )
          : Text(label),
      selected: selected,
      onTap: onTap,
    );
    final row = dragIndex == null
        ? tile
        : QuarkDrawerDragListener(index: dragIndex, child: tile);
    if (menuEntries.isEmpty) return row;
    void openMenu(Offset position) =>
        showQuarkMenu(context, position: position, entries: menuEntries);
    // Kept out of the semantics tree so it does not split ListTile into an
    // unlabeled node (#2605): the menu is a pointer shortcut, and Settings
    // offers the same actions to a screen reader.
    return GestureDetector(
      excludeFromSemantics: true,
      // The menu would open before the hold that lifts a row is up, so a row
      // that can be dragged keeps its hold for that.
      onLongPressStart: dragIndex == null
          ? (details) => openMenu(details.globalPosition)
          : null,
      onSecondaryTapUp: (details) => openMenu(details.globalPosition),
      child: row,
    );
  }
}
