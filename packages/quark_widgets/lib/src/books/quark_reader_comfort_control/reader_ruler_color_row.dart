import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../models/reading_ruler.dart';
import '../../theme/quark_contrast.dart';
import '../../theme/quark_reader_palette.dart';
import '../../theme/quark_tokens.dart';

/// A row of 48dp circular color swatches inside `QuarkReaderComfortControl`,
/// each previewing a [ReadingRulerColor] resolved against [palette].
///
/// Key prefix: `reader_ruler_color_<name>`.
class ReaderRulerColorRow extends StatelessWidget {
  /// Creates the color row with [value] selected.
  const ReaderRulerColorRow({
    required this.palette,
    required this.value,
    required this.onChanged,
    this.label = 'Color',
    super.key,
  });

  /// The diameter of each circular swatch, meeting the 48dp touch guideline.
  static const double size = 48;

  /// The active reader palette from which swatch colors are derived.
  final QuarkReaderPalette palette;

  /// The selected color choice.
  final ReadingRulerColor value;

  /// Called with the color choice tapped.
  final ValueChanged<ReadingRulerColor> onChanged;

  /// The label shown above the swatches.
  final String label;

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
            for (final choice in ReadingRulerColor.values)
              Semantics(
                button: true,
                selected: choice == value,
                label: '$label: ${choice.label}',
                excludeSemantics: true,
                onTap: () => onChanged(choice),
                child: InkWell(
                  mouseCursor: WidgetStateMouseCursor.clickable,
                  key: ValueKey('reader_ruler_color_${choice.name}'),
                  customBorder: const CircleBorder(),
                  onTap: () => onChanged(choice),
                  child: Container(
                    width: size,
                    height: size,
                    decoration: BoxDecoration(
                      color: palette.rulerSwatchColor(choice),
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: choice == value
                            ? tokens.primary
                            : tokens.outline,
                        width: choice == value ? 3 : 1,
                      ),
                    ),
                    child: choice == value
                        ? Icon(
                            QuarkIcons.check,
                            color: moreLegibleOn(
                              palette.rulerSwatchColor(choice),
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
