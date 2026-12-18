import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The reader palette for a PDF [color] (#4904): null for [PdfPageColor.original]
/// so the reader keeps the app's own theme, or the matching palette from
/// [palettes] so the top bar, panel and scrubber match a sepia or dark page.
QuarkReaderPalette? pdfReaderPaletteFor(
  PdfPageColor color,
  QuarkReaderPalettes palettes,
) => switch (color) {
  PdfPageColor.original => null,
  PdfPageColor.sepia => palettes.sepia,
  PdfPageColor.dark => palettes.dark,
};

/// The `ColorFilter` pdfrx applies to PDF pages for [color] (#4904): null
/// for [PdfPageColor.original], a warm tint for [PdfPageColor.sepia], and a
/// lightness-inverting, hue-preserving filter for [PdfPageColor.dark].
ColorFilter? pdfPageColorFilterFor(
  PdfPageColor color,
  QuarkReaderPalettes palettes,
) => switch (color) {
  PdfPageColor.original => null,
  PdfPageColor.sepia => ColorFilter.matrix(pdfSepiaColorMatrix(palettes.sepia)),
  PdfPageColor.dark => ColorFilter.matrix(pdfDarkColorMatrix(palettes.dark)),
};

/// The viewer surface behind PDF pages for [color]: pdfrx's default gray for
/// [PdfPageColor.original], or a quiet gutter derived from the chosen palette.
Color pdfViewerBackgroundFor(
  PdfPageColor color,
  QuarkReaderPalettes palettes,
) => switch (color) {
  PdfPageColor.original => Colors.grey,
  PdfPageColor.sepia => Color.lerp(
    palettes.sepia.page,
    palettes.sepia.text,
    0.10,
  )!,
  PdfPageColor.dark => Color.lerp(
    palettes.dark.page,
    palettes.dark.text,
    0.08,
  )!,
};

/// A 4×5 color matrix that inverts lightness while keeping hues (#4904),
/// mapping white paper to [palette.page] and black ink to [palette.text].
///
/// Mathematically this composes RGB inversion with a 180° BT.709 hue
/// rotation (`C' = 1 - 2Y + C`, where `Y = 0.2126 R + 0.7152 G + 0.0722 B`)
/// and rescales each channel into `[palette.page, palette.text]`, so text
/// reads light on dark without turning photographs into color negatives.
List<double> pdfDarkColorMatrix(QuarkReaderPalette palette) {
  const wR = 0.2126;
  const wG = 0.7152;
  const wB = 0.0722;
  final bg = palette.page;
  final fg = palette.text;
  final sR = fg.r - bg.r;
  final sG = fg.g - bg.g;
  final sB = fg.b - bg.b;
  return [
    sR * (1 - 2 * wR),
    sR * (-2 * wG),
    sR * (-2 * wB),
    0,
    fg.r * 255,
    sG * (-2 * wR),
    sG * (1 - 2 * wG),
    sG * (-2 * wB),
    0,
    fg.g * 255,
    sB * (-2 * wR),
    sB * (-2 * wG),
    sB * (1 - 2 * wB),
    0,
    fg.b * 255,
    0,
    0,
    0,
    1,
    0,
  ];
}

/// A 4×5 color matrix that tints a PDF page to warm sepia (#4904), mapping
/// white paper to [palette.page] and black ink to [palette.text].
List<double> pdfSepiaColorMatrix(QuarkReaderPalette palette) {
  final bg = palette.page;
  final fg = palette.text;
  return [
    bg.r - fg.r,
    0,
    0,
    0,
    fg.r * 255,
    0,
    bg.g - fg.g,
    0,
    0,
    fg.g * 255,
    0,
    0,
    bg.b - fg.b,
    0,
    fg.b * 255,
    0,
    0,
    0,
    1,
    0,
  ];
}
