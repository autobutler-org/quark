import 'package:flutter/widgets.dart';

/// One row of an item's menu, as `showQuarkMenu` and `QuarkMenuButton` draw
/// it, a divider between rows, or a heading over a group of them.
///
/// The row runs [onSelected] after the menu has closed, so a dialog or sheet
/// it opens lands over the page rather than over the menu. Leave
/// [onSelected] null to show the row disabled.
@immutable
class QuarkMenuEntry {
  /// Creates a row reading [label].
  const QuarkMenuEntry({
    required this.label,
    required this.onSelected,
    this.icon,
    this.key,
    this.destructive = false,
    this.busy = false,
    this.tooltip,
  }) : isDivider = false,
       isHeader = false;

  /// Creates a thin line between two groups of rows.
  const QuarkMenuEntry.divider()
    : label = '',
      onSelected = null,
      icon = null,
      key = null,
      destructive = false,
      busy = false,
      tooltip = null,
      isDivider = true,
      isHeader = false;

  /// Creates a small heading reading [label] over the group of rows that
  /// follows it, such as "Save" over the downloads. It cannot be picked.
  const QuarkMenuEntry.header(this.label)
    : onSelected = null,
      icon = null,
      key = null,
      destructive = false,
      busy = false,
      tooltip = null,
      isDivider = false,
      isHeader = true;

  /// The row's text.
  final String label;

  /// Runs once the menu has closed. Null disables the row.
  final VoidCallback? onSelected;

  /// A glyph before [label], or null for none.
  final IconData? icon;

  /// Set on the row, so a `.probe` script or a test can pick it.
  final Key? key;

  /// Draws the row in the error color, for an action that removes something.
  final bool destructive;

  /// Shows a small loader in place of [icon], for an action already running.
  final bool busy;

  /// Said on hover or a long press over the row, for an action whose label
  /// alone may not say what it does. Null shows none.
  final String? tooltip;

  /// Whether this is a divider rather than a row.
  final bool isDivider;

  /// Whether this is a group heading rather than a row.
  final bool isHeader;

  /// Whether this is a row a person can pick, not a divider or a heading.
  bool get isRow => !isDivider && !isHeader;
}
