import 'package:material_ui/material_ui.dart';

import '../../models/quark_menu_entry.dart';
import '../../core/quark_menu_button.dart';
import '../../core/show_quark_menu.dart';
import '../../theme/quark_tokens.dart';
import 'quark_drawer_unread_dot.dart';

/// One destination in `QuarkDrawer`: an icon, a label, an optional trailing
/// [QuarkDrawerUnreadDot] when [unread] is set, and an optional contextual menu
/// opened from [menuEntries] via the trailing button, long press, or
/// right-click.
///
/// A part of `QuarkDrawer`, which keys it `drawer_<section>` and keys its dot
/// and menu, and tested through it.
class QuarkDrawerRow extends StatelessWidget {
  /// Creates the row for [label].
  const QuarkDrawerRow({
    required this.icon,
    required this.label,
    this.selected = false,
    this.unread = false,
    this.unreadKey,
    this.menuEntries = const [],
    this.menuKey,
    this.menuTooltip,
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

  /// Optional menu actions offered on the trailing button, long press, and
  /// right-click. Empty omits the trailing button and menu gestures.
  final List<QuarkMenuEntry> menuEntries;

  /// The key on the trailing [QuarkMenuButton] when [menuEntries] is non-empty.
  final Key? menuKey;

  /// Tooltip for the trailing [QuarkMenuButton]. Defaults to
  /// `'Options for <label>'`.
  final String? menuTooltip;

  /// Called when the row is tapped. Null draws it disabled.
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final hasMenu = menuEntries.any((entry) => !entry.isDivider);
    final tile = ListTile(
      contentPadding: hasMenu
          ? const EdgeInsetsDirectional.only(start: 16, end: 4)
          : null,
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
      trailing: hasMenu
          ? IconButtonTheme(
              data: IconButtonThemeData(
                style: IconButton.styleFrom(
                  foregroundColor: tokens.secondaryForeground,
                ),
              ),
              child: QuarkMenuButton(
                key: menuKey,
                tooltip: menuTooltip ?? 'Options for $label',
                entries: menuEntries,
              ),
            )
          : null,
      selected: selected,
      onTap: onTap,
    );
    if (!hasMenu) return tile;
    // Keep pointer-only menu gestures out of the semantics tree so they do
    // not split ListTile into an unlabeled node; screen readers reach the same
    // menu through the labeled trailing QuarkMenuButton (#2605, #4662).
    return GestureDetector(
      excludeFromSemantics: true,
      onLongPressStart: (details) => showQuarkMenu(
        context,
        position: details.globalPosition,
        entries: menuEntries,
      ),
      onSecondaryTapUp: (details) => showQuarkMenu(
        context,
        position: details.globalPosition,
        entries: menuEntries,
      ),
      child: tile,
    );
  }
}
