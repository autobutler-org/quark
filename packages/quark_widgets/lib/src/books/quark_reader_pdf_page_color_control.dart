import 'package:material_ui/material_ui.dart';

import '../models/pdf_page_color.dart';
import '../theme/quark_reader_palette.dart';
import '../theme/quark_tokens.dart';
import 'quark_reader_page_color_control/reader_page_swatch.dart';

/// The "Page color" section of a PDF reader's panel (#4904): one swatch per
/// [PdfPageColor] (Original, Sepia, Dark), each a small page with "Aa" on it,
/// picked with one tap.
///
/// Uses the same swatch style as `QuarkReaderPageColorControl` (#4859) and the
/// reader palettes from [QuarkReaderPalettes.of], limited to the three modes
/// that apply cleanly as filters over rendered PDF pages.
///
/// It holds no choice of its own: [selected] comes from the caller, and a tap
/// calls [onChanged]. Nothing in it moves, so it needs nothing for reduced
/// motion.
///
/// Key prefixes: `reader_pdf_color_<color>` on each swatch (the enum names:
/// `reader_pdf_color_original`, `reader_pdf_color_sepia`,
/// `reader_pdf_color_dark`).
///
/// ```dart
/// QuarkReaderPdfPageColorControl(
///   selected: view.pageColor,
///   onChanged: controller.setPageColor,
/// );
/// ```
class QuarkReaderPdfPageColorControl extends StatelessWidget {
  /// Creates the section with [selected] chosen.
  const QuarkReaderPdfPageColorControl({
    required this.selected,
    required this.onChanged,
    this.label = 'Page color',
    super.key,
  });

  /// The chosen page color.
  final PdfPageColor selected;

  /// Called with the page color tapped.
  final ValueChanged<PdfPageColor> onChanged;

  /// The heading over the swatches.
  final String label;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = QuarkTokens.of(context);
    final palettes = QuarkReaderPalettes.of(context);
    (Color, Color) faceFor(PdfPageColor color) => switch (color) {
      PdfPageColor.original => (palettes.white.page, palettes.white.text),
      PdfPageColor.sepia => (palettes.sepia.page, palettes.sepia.text),
      PdfPageColor.dark => (palettes.dark.page, palettes.dark.text),
    };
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
            for (final color in PdfPageColor.values)
              ReaderPageSwatch(
                key: ValueKey('reader_pdf_color_${color.name}'),
                label: color.label,
                faces: [faceFor(color)],
                selected: color == selected,
                onTap: () => onChanged(color),
              ),
          ],
        ),
      ],
    );
  }
}
