import 'package:material_ui/material_ui.dart';

import '../../theme/quark_tokens.dart';

/// One selectable option rendered by [ReaderLayoutChoiceGroup].
@immutable
class ReaderLayoutChoice {
  /// Creates a choice button description.
  const ReaderLayoutChoice({
    required this.buttonKey,
    required this.semanticsLabel,
    required this.selected,
    required this.onTap,
    required this.child,
  });

  /// Deterministic key placed on the button itself.
  final ValueKey<String> buttonKey;

  /// Label read by screen readers and shown on hover.
  final String semanticsLabel;

  /// Whether this option is currently active.
  final bool selected;

  /// Called when the option is tapped; null shows it disabled.
  final VoidCallback? onTap;

  /// Visual sample or icon drawn inside the button.
  final Widget child;
}

/// A labeled row of equal-width selectable layout buttons in
/// `QuarkReaderLayoutSection`: filled when selected, outlined otherwise, each
/// at least [buttonHeight] tall for easy tapping.
class ReaderLayoutChoiceGroup extends StatelessWidget {
  /// Creates a labeled row of [choices].
  const ReaderLayoutChoiceGroup({
    required this.label,
    required this.choices,
    super.key,
  });

  /// The minimum height of every button, matching `QuarkReaderBoldnessControl`.
  static const double buttonHeight = 56;

  /// The sub-heading above the buttons.
  final String label;

  /// The options drawn left to right.
  final List<ReaderLayoutChoice> choices;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = QuarkTokens.of(context);
    final style = ButtonStyle(
      minimumSize: const WidgetStatePropertyAll(Size.fromHeight(buttonHeight)),
      padding: WidgetStatePropertyAll(
        EdgeInsets.symmetric(
          horizontal: tokens.spacingXs,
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
        Row(
          spacing: tokens.spacingSm,
          children: [
            for (final choice in choices)
              Expanded(
                child: Semantics(
                  selected: choice.selected,
                  label: choice.semanticsLabel,
                  excludeSemantics: true,
                  button: true,
                  onTap: choice.onTap,
                  child: Tooltip(
                    message: choice.semanticsLabel,
                    child: choice.selected
                        ? FilledButton(
                            key: choice.buttonKey,
                            style: style,
                            onPressed: choice.onTap,
                            child: choice.child,
                          )
                        : OutlinedButton(
                            key: choice.buttonKey,
                            style: style,
                            onPressed: choice.onTap,
                            child: choice.child,
                          ),
                  ),
                ),
              ),
          ],
        ),
      ],
    );
  }
}
