import 'package:material_ui/material_ui.dart';

import '../models/book_progress_display.dart';
import '../theme/quark_tokens.dart';

/// The "Progress" section in a book reader's "Text and page" panel (#4851):
/// one button per [BookProgressDisplay] choice so the reader can pick what
/// the footer shows directly (including switching back from "Nothing").
///
/// It holds no choice of its own; [selected] is the caller's choice and
/// tapping any option calls [onChanged].
///
/// Key prefix: `reader_progress_<name>` on the button for each
/// [BookProgressDisplay] value (for example `reader_progress_page` and
/// `reader_progress_none`).
///
/// ```dart
/// QuarkReaderProgressControl(
///   selected: settings.progressDisplay,
///   onChanged: controller.setProgressDisplay,
/// );
/// ```
class QuarkReaderProgressControl extends StatelessWidget {
  /// Creates the control with [selected] chosen.
  const QuarkReaderProgressControl({
    required this.selected,
    required this.onChanged,
    this.label = 'Progress',
    super.key,
  });

  /// Minimum height of each choice button, clearing the 48dp touch guideline.
  static const double minButtonHeight = 48;

  /// The currently chosen progress display.
  final BookProgressDisplay selected;

  /// Called with the choice tapped.
  final ValueChanged<BookProgressDisplay> onChanged;

  /// The heading over the choices.
  final String label;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = QuarkTokens.of(context);
    final buttonStyle = ButtonStyle(
      minimumSize: const WidgetStatePropertyAll(Size(48, minButtonHeight)),
      padding: WidgetStatePropertyAll(
        EdgeInsets.symmetric(
          horizontal: tokens.spacingMd,
          vertical: tokens.spacingSm,
        ),
      ),
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: tokens.spacingSm,
      children: [
        Text(
          label,
          style: theme.textTheme.titleSmall?.copyWith(
            fontWeight: FontWeight.w600,
          ),
        ),
        Wrap(
          spacing: tokens.spacingSm,
          runSpacing: tokens.spacingSm,
          children: [
            for (final choice in BookProgressDisplay.values)
              Semantics(
                selected: choice == selected,
                child: choice == selected
                    ? FilledButton(
                        key: ValueKey('reader_progress_${choice.name}'),
                        style: buttonStyle,
                        onPressed: () => onChanged(choice),
                        child: Text(choice.label),
                      )
                    : OutlinedButton(
                        key: ValueKey('reader_progress_${choice.name}'),
                        style: buttonStyle,
                        onPressed: () => onChanged(choice),
                        child: Text(choice.label),
                      ),
              ),
          ],
        ),
      ],
    );
  }
}
