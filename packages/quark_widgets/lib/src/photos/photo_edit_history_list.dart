import 'package:material_ui/material_ui.dart';

import '../theme/quark_tokens.dart';

/// The steps of a photo editing session, by name (#4205): the state the
/// session opened with first, then each change, such as "Shadows +30" or
/// "Preset Warm". Tapping a step goes back, or forward, to it.
///
/// [steps] is every step's name, the opening state's included, and
/// [currentIndex] the one the photo shows. Steps after it are the ones Redo
/// would replay; they show muted until a new change replaces them. The
/// widget lays its rows out in a column and does not scroll.
///
/// Key prefix: `photo_edit_history_step_<index>`, from 0 for the opening
/// state.
///
/// ```dart
/// PhotoEditHistoryList(
///   steps: controller.historyLabels,
///   currentIndex: controller.historyIndex,
///   onSelect: controller.goToStep,
/// );
/// ```
class PhotoEditHistoryList extends StatelessWidget {
  /// Creates the list of [steps] with [currentIndex] showing.
  const PhotoEditHistoryList({
    required this.steps,
    required this.currentIndex,
    required this.onSelect,
    super.key,
  });

  /// Each step's name, oldest first, the opening state at 0.
  final List<String> steps;

  /// The index of the step the photo shows.
  final int currentIndex;

  /// Called with the index of the step tapped. Not called for the step
  /// already showing.
  final ValueChanged<int> onSelect;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurfaceVariant;
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: tokens.spacingMd),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: EdgeInsets.only(top: tokens.spacingSm),
            child: Text('History', style: theme.textTheme.titleSmall),
          ),
          for (final (index, step) in steps.indexed)
            ListTile(
              key: ValueKey('photo_edit_history_step_$index'),
              dense: true,
              contentPadding: EdgeInsets.zero,
              selected: index == currentIndex,
              title: Text(
                step,
                style: index > currentIndex ? TextStyle(color: muted) : null,
              ),
              onTap: index == currentIndex ? null : () => onSelect(index),
            ),
        ],
      ),
    );
  }
}
