import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../token_fields.dart';
import 'hex_field.dart';
import 'number_slider.dart';

/// The right panel: the live token editor behind the gallery's theme.
class GalleryThemePanel extends StatelessWidget {
  /// Creates the editor for [tokens] at [brightness].
  const GalleryThemePanel({
    required this.tokens,
    required this.brightness,
    required this.themeColor,
    required this.onToggleBrightness,
    required this.highContrast,
    required this.onToggleHighContrast,
    required this.onThemeColorChanged,
    required this.onTokensChanged,
    required this.readerPalettes,
    required this.onReaderPalettesChanged,
    super.key,
  });

  /// The token set the panel edits.
  final QuarkTokens tokens;

  /// The brightness the gallery is showing, driving the dark switch.
  final Brightness brightness;

  /// The theme color the gallery's tokens were derived from.
  final QuarkThemeColor themeColor;

  /// Whether the high-contrast tokens are showing, driving the switch.
  final bool highContrast;

  /// Called when the high-contrast switch is flipped.
  final VoidCallback onToggleHighContrast;

  /// Called with the theme color picked. Its token set replaces [tokens].
  final ValueChanged<QuarkThemeColor> onThemeColorChanged;

  /// Called when the dark switch is flipped.
  final VoidCallback onToggleBrightness;

  /// Called with the new token set after any field is edited.
  final ValueChanged<QuarkTokens> onTokensChanged;

  /// The book reader's page colors the panel edits.
  final QuarkReaderPalettes readerPalettes;

  /// Called with the new reader palettes after any of their fields is edited.
  final ValueChanged<QuarkReaderPalettes> onReaderPalettesChanged;

  @override
  Widget build(BuildContext context) {
    final themeTokens = QuarkTokens.of(context);

    return ListView(
      padding: EdgeInsets.all(themeTokens.spacingMd),
      children: [
        Text('Theme', style: Theme.of(context).textTheme.titleSmall),
        SizedBox(height: themeTokens.spacingSm),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          dense: true,
          title: const Text('Dark'),
          value: brightness == Brightness.dark,
          onChanged: (_) => onToggleBrightness(),
        ),
        SwitchListTile(
          key: const ValueKey('gallery_high_contrast_switch'),
          contentPadding: EdgeInsets.zero,
          dense: true,
          title: const Text('High contrast'),
          value: highContrast,
          onChanged: (_) => onToggleHighContrast(),
        ),
        QuarkThemeColorPicker(
          value: themeColor,
          onChanged: onThemeColorChanged,
        ),
        SizedBox(height: themeTokens.spacingSm),
        for (final field in colorFields)
          HexField(
            // Rebuild the controllers when the token set is swapped wholesale.
            key: ValueKey(
              '${field.name}-$brightness-${themeColor.storageValue}-$highContrast',
            ),
            name: field.name,
            value: field.read(tokens),
            onSubmitted: (color) => onTokensChanged(field.write(tokens, color)),
          ),
        SizedBox(height: themeTokens.spacingMd),
        for (final field in numberFields)
          NumberSlider(
            name: field.name,
            value: field.read(tokens),
            max: field.max,
            onChanged: (value) => onTokensChanged(field.write(tokens, value)),
          ),
        SizedBox(height: themeTokens.spacingMd),
        Text('Book page colors', style: Theme.of(context).textTheme.titleSmall),
        for (final palette in readerPalettes.all)
          for (final field in readerPaletteFields)
            HexField(
              key: ValueKey('reader-${palette.id}-${field.name}'),
              name: '${palette.id} ${field.name}',
              value: field.read(palette),
              onSubmitted: (color) => onReaderPalettesChanged(
                readerPalettes.withPalette(field.write(palette, color)),
              ),
            ),
      ],
    );
  }
}
