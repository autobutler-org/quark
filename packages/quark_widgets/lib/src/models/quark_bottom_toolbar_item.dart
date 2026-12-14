import 'package:flutter/widgets.dart';

/// One control on a `QuarkBottomToolbar`: a glyph over a short word, and
/// either an action or a menu.
///
/// ```dart
/// QuarkBottomToolbarItem(
///   id: 'text',
///   icon: QuarkIcons.text_box,
///   label: 'Text',
///   onPressed: armTextTool,
/// );
/// ```
@immutable
class QuarkBottomToolbarItem {
  /// A control called [label], keyed by [id].
  const QuarkBottomToolbarItem({
    required this.id,
    required this.icon,
    required this.label,
    this.tooltip,
    this.onPressed,
    this.menuChildren = const [],
    this.selected = false,
  });

  /// What the control's key is built from: `bottom_toolbar_<id>`.
  final String id;

  /// The glyph, from `QuarkIcons`.
  final IconData icon;

  /// The word under the glyph; short, one line.
  final String label;

  /// What the control does, for hover and screen readers; null reads
  /// [label].
  final String? tooltip;

  /// What a tap does when there is no menu; null with no [menuChildren]
  /// renders the control disabled.
  final VoidCallback? onPressed;

  /// The menu a tap opens: `MenuItemButton`s and `QuarkSubmenuButton`s.
  /// Empty for a plain action.
  final List<Widget> menuChildren;

  /// Whether the control shows as on, such as an armed drawing tool.
  final bool selected;

  /// Whether a tap does anything.
  bool get enabled => menuChildren.isNotEmpty || onPressed != null;
}
