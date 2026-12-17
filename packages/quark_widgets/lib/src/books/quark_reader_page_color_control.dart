import 'package:material_ui/material_ui.dart';

import '../theme/quark_contrast.dart';
import '../theme/quark_reader_palette.dart';
import '../theme/quark_tokens.dart';
import 'quark_reader_page_color_control/reader_color_choices.dart';
import 'quark_reader_page_color_control/reader_contrast_note.dart';
import 'quark_reader_page_color_control/reader_page_swatch.dart';

/// The "Page color" section of a book reader's "Text and page" panel
/// (#4859): one swatch per choice, each a small page with "Aa" on it, picked
/// with one tap.
///
/// The first swatch is Match the app ([selected] null), half light and half
/// dark, for a book that follows the app's theme. Then one per palette in
/// [palettes], then Your own ([QuarkReaderPalette.customId]). With Your own
/// chosen, rows of large round colors pick its [customText] and
/// [customPage], and when the two are under
/// [QuarkReaderPalette.minimumContrast] a note says the text may be hard to
/// read. It warns and does not refuse.
///
/// Under the swatches a switch, "Dim pictures on dark pages", reports
/// through [onDimPicturesChanged]. Pictures are never inverted.
///
/// It holds no choice of its own; every tap calls back.
///
/// Key prefixes: `reader_color_match`, `reader_color_<id>` for each palette
/// and `reader_color_custom` on the swatches; `reader_custom_text_<n>` and
/// `reader_custom_page_<n>` on Your own's colors; `reader_contrast_note`;
/// `reader_dim_pictures` on the switch.
///
/// ```dart
/// QuarkReaderPageColorControl(
///   palettes: QuarkReaderPalettes.of(context).all,
///   selected: settings.pageColor,
///   onChanged: controller.setPageColor,
///   customPage: settings.customPage,
///   customText: settings.customText,
///   onCustomPageChanged: controller.setCustomPage,
///   onCustomTextChanged: controller.setCustomText,
///   dimPictures: settings.dimPictures,
///   onDimPicturesChanged: controller.setDimPictures,
/// );
/// ```
class QuarkReaderPageColorControl extends StatelessWidget {
  /// Creates the section with [selected] chosen.
  const QuarkReaderPageColorControl({
    required this.palettes,
    required this.selected,
    required this.onChanged,
    required this.customPage,
    required this.customText,
    required this.onCustomPageChanged,
    required this.onCustomTextChanged,
    required this.dimPictures,
    required this.onDimPicturesChanged,
    this.customPageChoices = QuarkReaderPalette.customPageChoices,
    this.customTextChoices = QuarkReaderPalette.customTextChoices,
    this.label = 'Page color',
    super.key,
  });

  /// The built-in palettes, in the order their swatches show.
  final List<QuarkReaderPalette> palettes;

  /// The chosen palette's id, [QuarkReaderPalette.customId] for Your own, or
  /// null for Match the app.
  final String? selected;

  /// Called with the id of the swatch tapped, null for Match the app.
  final ValueChanged<String?> onChanged;

  /// Your own page color.
  final Color customPage;

  /// Your own text color.
  final Color customText;

  /// Called with the page color picked for Your own.
  final ValueChanged<Color> onCustomPageChanged;

  /// Called with the text color picked for Your own.
  final ValueChanged<Color> onCustomTextChanged;

  /// The page colors Your own offers.
  final List<QuarkReaderColor> customPageChoices;

  /// The text colors Your own offers.
  final List<QuarkReaderColor> customTextChoices;

  /// Whether pictures are dimmed on a dark page.
  final bool dimPictures;

  /// Called when the dim pictures switch is flipped.
  final ValueChanged<bool> onDimPicturesChanged;

  /// The heading over the swatches.
  final String label;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = QuarkTokens.of(context);
    final custom = selected == QuarkReaderPalette.customId;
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
        Wrap(
          spacing: tokens.spacingSm,
          runSpacing: tokens.spacingSm,
          children: [
            ReaderPageSwatch(
              key: const ValueKey('reader_color_match'),
              label: 'Match the app',
              faces: [
                (QuarkTokens.light.background, QuarkTokens.light.foreground),
                (QuarkTokens.dark.background, QuarkTokens.dark.foreground),
              ],
              selected: selected == null,
              onTap: () => onChanged(null),
            ),
            for (final palette in palettes)
              ReaderPageSwatch(
                key: ValueKey('reader_color_${palette.id}'),
                label: palette.label,
                faces: [(palette.page, palette.text)],
                selected: selected == palette.id,
                onTap: () => onChanged(palette.id),
              ),
            ReaderPageSwatch(
              key: const ValueKey('reader_color_custom'),
              label: 'Your own',
              faces: [(customPage, customText)],
              selected: custom,
              onTap: () => onChanged(QuarkReaderPalette.customId),
            ),
          ],
        ),
        if (custom) ...[
          ReaderColorChoices(
            label: 'Your text color',
            choices: customTextChoices,
            value: customText,
            onChanged: onCustomTextChanged,
            keyPrefix: 'reader_custom_text',
          ),
          ReaderColorChoices(
            label: 'Your page color',
            choices: customPageChoices,
            value: customPage,
            onChanged: onCustomPageChanged,
            keyPrefix: 'reader_custom_page',
          ),
          if (contrastRatio(customText, customPage) <
              QuarkReaderPalette.minimumContrast)
            const ReaderContrastNote(),
        ],
        SwitchListTile(
          key: const ValueKey('reader_dim_pictures'),
          contentPadding: EdgeInsets.zero,
          title: const Text('Dim pictures on dark pages'),
          subtitle: const Text('So a bright picture does not glare.'),
          value: dimPictures,
          onChanged: onDimPicturesChanged,
        ),
      ],
    );
  }
}
