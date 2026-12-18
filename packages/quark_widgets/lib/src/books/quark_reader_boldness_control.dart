import 'package:material_ui/material_ui.dart';

import '../theme/quark_tokens.dart';

/// The boldness control in a book reader's "Text and page" panel: a
/// "Boldness" heading over one large button per weight, each showing "Aa"
/// drawn in that weight, the chosen one filled.
///
/// It holds no weight of its own. [selected] is the caller's step in
/// [weights], and tapping a button calls [onChanged] with its step.
///
/// Key prefix: `reader_bold_<n>` on the button for step `n`, from 0.
///
/// ```dart
/// QuarkReaderBoldnessControl(
///   weights: ReaderConfig.weights,
///   selected: settings.weightStep,
///   onChanged: controller.setWeightStep,
/// );
/// ```
class QuarkReaderBoldnessControl extends StatelessWidget {
  /// Creates the control with [selected] of [weights] chosen.
  const QuarkReaderBoldnessControl({
    required this.weights,
    required this.selected,
    required this.onChanged,
    this.label = 'Boldness',
    super.key,
  }) : assert(
         selected >= 0 && selected < weights.length,
         'selected must be one of the weights',
       );

  /// The height of every button, larger than the 48dp minimum.
  static const double buttonHeight = 56;

  /// The weights to choose from, lightest first.
  final List<FontWeight> weights;

  /// The step of the chosen weight.
  final int selected;

  /// Called with the step of the weight tapped.
  final ValueChanged<int> onChanged;

  /// The heading over the buttons.
  final String label;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = QuarkTokens.of(context);
    final count = weights.length;
    const style = ButtonStyle(
      minimumSize: WidgetStatePropertyAll(Size.fromHeight(buttonHeight)),
      padding: WidgetStatePropertyAll(EdgeInsets.zero),
    );
    TextStyle glyph(FontWeight weight) =>
        TextStyle(fontSize: 20, fontWeight: weight);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: tokens.spacingSm,
      children: [
        Semantics(
          header: true,
          child: Text(
            label,
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        Row(
          spacing: tokens.spacingSm,
          children: [
            for (final (step, weight) in weights.indexed)
              Expanded(
                child: Semantics(
                  selected: step == selected,
                  label: 'Boldness ${step + 1} of $count',
                  excludeSemantics: true,
                  button: true,
                  onTap: () => onChanged(step),
                  child: step == selected
                      ? FilledButton(
                          key: ValueKey('reader_bold_$step'),
                          style: style,
                          onPressed: () => onChanged(step),
                          child: Text('Aa', style: glyph(weight)),
                        )
                      : OutlinedButton(
                          key: ValueKey('reader_bold_$step'),
                          style: style,
                          onPressed: () => onChanged(step),
                          child: Text('Aa', style: glyph(weight)),
                        ),
                ),
              ),
          ],
        ),
      ],
    );
  }
}
