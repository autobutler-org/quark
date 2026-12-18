import 'package:material_ui/material_ui.dart';

import '../../theme/quark_tokens.dart';

/// One labeled option entry in [ReaderRulerChoiceRow].
typedef RulerChoiceOption<T> = ({T value, String label, String keySuffix});

/// A labeled row of wrapping choice buttons inside `QuarkReaderComfortControl`,
/// with the selected choice drawn as a filled button and the rest outlined.
///
/// Key prefix: `<keyPrefix>_<keySuffix>` on each button.
class ReaderRulerChoiceRow<T> extends StatelessWidget {
  /// Creates a choice row under [label].
  const ReaderRulerChoiceRow({
    required this.label,
    required this.options,
    required this.selected,
    required this.onChanged,
    required this.keyPrefix,
    super.key,
  });

  /// Minimum height of each choice button, meeting the 48dp touch guideline.
  static const double buttonHeight = 48;

  /// The label shown above the options.
  final String label;

  /// The options to present in order.
  final List<RulerChoiceOption<T>> options;

  /// The currently selected option value.
  final T selected;

  /// Called with the tapped option's value.
  final ValueChanged<T> onChanged;

  /// Key prefix for each option button.
  final String keyPrefix;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final style = ButtonStyle(
      minimumSize: const WidgetStatePropertyAll(
        Size(buttonHeight, buttonHeight),
      ),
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
        Text(label, style: Theme.of(context).textTheme.bodyMedium),
        Wrap(
          spacing: tokens.spacingSm,
          runSpacing: tokens.spacingSm,
          children: [
            for (final option in options)
              Semantics(
                selected: option.value == selected,
                child: option.value == selected
                    ? FilledButton(
                        key: ValueKey('${keyPrefix}_${option.keySuffix}'),
                        style: style,
                        onPressed: () => onChanged(option.value),
                        child: Text(option.label),
                      )
                    : OutlinedButton(
                        key: ValueKey('${keyPrefix}_${option.keySuffix}'),
                        style: style,
                        onPressed: () => onChanged(option.value),
                        child: Text(option.label),
                      ),
              ),
          ],
        ),
      ],
    );
  }
}
