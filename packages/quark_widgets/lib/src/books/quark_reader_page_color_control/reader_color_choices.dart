import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../theme/quark_contrast.dart';
import '../../theme/quark_reader_palette.dart';
import '../../theme/quark_tokens.dart';

/// A row of large round colors under [label] in
/// `QuarkReaderPageColorControl`'s "Your own": one tap picks a color, so
/// nothing needs a steady hand to drag. The chosen one is ringed and ticked.
///
/// Key prefix: `<keyPrefix>_<n>` on the color at index `n` of [choices].
class ReaderColorChoices extends StatelessWidget {
  /// Creates the row with [value] chosen.
  const ReaderColorChoices({
    required this.label,
    required this.choices,
    required this.value,
    required this.onChanged,
    required this.keyPrefix,
    super.key,
  });

  /// The size of each color, above the 48dp minimum.
  static const double size = 48;

  /// The heading over the colors.
  final String label;

  /// The colors to pick from.
  final List<QuarkReaderColor> choices;

  /// The color chosen; none is ringed when it is not one of [choices].
  final Color value;

  /// Called with the color tapped.
  final ValueChanged<Color> onChanged;

  /// The start of each color's key.
  final String keyPrefix;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: tokens.spacingSm,
      children: [
        Text(label, style: Theme.of(context).textTheme.bodyMedium),
        Wrap(
          spacing: tokens.spacingSm,
          runSpacing: tokens.spacingSm,
          children: [
            for (final (index, choice) in choices.indexed)
              Semantics(
                button: true,
                selected: choice.color == value,
                label: '$label: ${choice.name}',
                excludeSemantics: true,
                onTap: () => onChanged(choice.color),
                child: InkWell(
                  mouseCursor: WidgetStateMouseCursor.clickable,
                  key: ValueKey('${keyPrefix}_$index'),
                  customBorder: const CircleBorder(),
                  onTap: () => onChanged(choice.color),
                  child: Container(
                    width: size,
                    height: size,
                    decoration: BoxDecoration(
                      color: choice.color,
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: choice.color == value
                            ? tokens.primary
                            : tokens.outline,
                        width: choice.color == value ? 3 : 1,
                      ),
                    ),
                    child: choice.color == value
                        ? Icon(
                            QuarkIcons.check,
                            color: moreLegibleOn(
                              choice.color,
                              QuarkTokens.light.foreground,
                              QuarkTokens.dark.foreground,
                            ),
                          )
                        : null,
                  ),
                ),
              ),
          ],
        ),
      ],
    );
  }
}
