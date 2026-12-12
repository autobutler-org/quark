import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../theme/quark_tokens.dart';
import 'quark_drawer_unread_dot.dart';

/// The "More apps" row in `QuarkDrawer`: it shows or hides the apps an
/// account has not put first (#4153).
///
/// It ends in a chevron that points down while the list is closed and up
/// while it is open, and a screen reader hears whether it is expanded. With
/// [unread] set it carries an unread dot too, so a message in an app hidden
/// below it is not missed.
///
/// A part of `QuarkDrawer`, which keys it `drawer_more_apps` and keys its dot,
/// and tested through it.
class QuarkDrawerMoreRow extends StatelessWidget {
  /// Creates the row, open or closed as [expanded] says.
  const QuarkDrawerMoreRow({
    required this.expanded,
    this.unread = false,
    this.unreadKey,
    this.onTap,
    super.key,
  });

  /// The row's label.
  static const String label = 'More apps';

  /// Whether the apps below it are shown.
  final bool expanded;

  /// Whether an app it hides has something unread.
  final bool unread;

  /// The key on the unread dot.
  final Key? unreadKey;

  /// Called when the row is tapped. Null draws it disabled.
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    return Semantics(
      expanded: expanded,
      child: ListTile(
        leading: const Icon(QuarkIcons.apps),
        title: unread
            ? Row(
                children: [
                  const Flexible(child: Text(label)),
                  SizedBox(width: tokens.spacingSm),
                  QuarkDrawerUnreadDot(key: unreadKey),
                ],
              )
            : const Text(label),
        trailing: Icon(
          expanded ? QuarkIcons.expand_less : QuarkIcons.expand_more,
        ),
        onTap: onTap,
      ),
    );
  }
}
