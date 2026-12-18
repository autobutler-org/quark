import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The Insights tab's top-bar settings menu (#4918, #4919): opens reading
/// goals, toggles `"Keep my reading history"`, and offers `"Clear my reading
/// history"`.
///
/// Key prefixes: `books_insights_menu` on the bar button,
/// `books_insights_goals_menu_item` on the goals action,
/// `books_insights_keep_history` on the toggle, and
/// `books_insights_clear_history` on the clear action.
class BooksInsightsMenu extends StatelessWidget {
  /// Creates the Insights settings menu.
  const BooksInsightsMenu({
    required this.keepHistory,
    required this.onToggleKeepHistory,
    required this.onClearHistory,
    this.onEditGoals,
    this.isBusy = false,
    super.key,
  });

  /// Whether daily reading history recording is currently enabled.
  final bool keepHistory;

  /// Called with the new value when `"Keep my reading history"` is toggled.
  final ValueChanged<bool> onToggleKeepHistory;

  /// Called when `"Clear my reading history"` is chosen.
  final VoidCallback onClearHistory;

  /// Called when `"Reading goals"` is chosen; omitted when null.
  final VoidCallback? onEditGoals;

  /// Disables actions while a setting save or clear request is in flight.
  final bool isBusy;

  @override
  Widget build(BuildContext context) {
    return QuarkBarMenuButton(
      buttonKey: const ValueKey('books_insights_menu'),
      icon: QuarkIcons.settings_outlined,
      label: 'Settings',
      tooltip: 'Reading insights settings',
      enabled: !isBusy,
      menuChildren: [
        if (onEditGoals != null)
          MenuItemButton(
            key: const ValueKey('books_insights_goals_menu_item'),
            leadingIcon: const Icon(QuarkIcons.edit_outlined),
            onPressed: isBusy ? null : onEditGoals,
            child: const Text('Reading goals'),
          ),
        CheckboxMenuButton(
          key: const ValueKey('books_insights_keep_history'),
          value: keepHistory,
          onChanged: isBusy
              ? null
              : (value) => onToggleKeepHistory(value ?? false),
          child: const Text('Keep my reading history'),
        ),
        MenuItemButton(
          key: const ValueKey('books_insights_clear_history'),
          leadingIcon: const Icon(QuarkIcons.delete_outline),
          onPressed: isBusy ? null : onClearHistory,
          child: const Text('Clear my reading history'),
        ),
      ],
    );
  }
}
