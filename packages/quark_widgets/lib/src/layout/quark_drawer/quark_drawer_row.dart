import 'package:material_ui/material_ui.dart';

import '../../theme/quark_tokens.dart';
import 'quark_drawer_unread_dot.dart';

/// One destination in `QuarkDrawer`: an icon, a label, and a trailing
/// [QuarkDrawerUnreadDot] when [unread] is set.
///
/// A part of `QuarkDrawer`, which keys it `drawer_<section>` and keys its dot,
/// and tested through it.
class QuarkDrawerRow extends StatelessWidget {
  /// Creates the row for [label].
  const QuarkDrawerRow({
    required this.icon,
    required this.label,
    this.selected = false,
    this.unread = false,
    this.unreadKey,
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

  /// Called when the row is tapped. Null draws it disabled.
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    return ListTile(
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
  }
}
