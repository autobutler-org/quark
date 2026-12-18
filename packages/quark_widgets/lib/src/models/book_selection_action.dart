import 'package:material_ui/material_ui.dart';

/// One action shown in a `QuarkBookSelectionMenu`, such as Copy, Search the
/// web, or Share.
///
/// The page supplies the list of actions appropriate to the platform and the
/// features enabled, and handles [onPressed] itself.
@immutable
class BookSelectionAction {
  /// Creates a selection-menu action with a stable [id] for its `ValueKey`.
  const BookSelectionAction({
    required this.id,
    required this.label,
    required this.icon,
    required this.onPressed,
  });

  /// Stable identifier used for the button's `ValueKey`
  /// (`book_selection_action_<id>`).
  final String id;

  /// Short label shown to the reader, such as `Copy` or `Search the web`.
  final String label;

  /// Icon from `QuarkIcons` drawn beside [label].
  final IconData icon;

  /// Called when the reader taps this action.
  final VoidCallback onPressed;
}
