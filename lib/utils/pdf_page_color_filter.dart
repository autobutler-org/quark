import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

// Rec. 709 sRGB relative luminance weights (sum = 1.0).
const double _lumaR = 0.2126;
const double _lumaG = 0.7152;
const double _lumaB = 0.0722;

// Dark-mode output tone range: maps white paper (1.0) to #1C1C1C (0.11) and
// black ink (0.0) to #E3E3E3 (0.89), matching the dark reader palette without
// harsh pure-white-on-pure-black glare while keeping >12:1 contrast.
const double _darkFloor = 0.11;
const double _darkSpan = 0.78;

/// Hue-preserving lightness inversion color matrix for [PdfPageColor.dark]
/// (#4904).
///
/// Pure RGB inversion (`1 - C`) turns photographs and colored diagrams into
/// negatives by flipping every hue by 180°. Composing RGB inversion with a
/// 180° hue rotation around the neutral luminance axis `L = wR*R + wG*G + wB*B`
/// (which reflects each color across its gray point, `H_180(C) = 2*L - C`)
/// yields a single linear transform:
///
/// ```text
/// C_inv = 1 - C,  L(C_inv) = 1 - L(C)
/// C'    = H_180(1 - C) = 2*(1 - L(C)) - (1 - C) = C + (1 - 2*L(C))
/// ```
///
/// Notice `R' - G' = R - G`, `G' - B' = G - B`, and `R' - B' = R - B`: every
/// unclamped color keeps its exact HSV/HSL hue angle while its luminance is
/// inverted (`L' = 1 - L`). Scaling into `[_darkFloor, _darkFloor + _darkSpan]`
/// (`C_dark = b + s * C'`) preserves all pairwise channel ratios (`s > 0`)
/// while softening black ink to light gray (`#E3E3E3`) on dark charcoal paper
/// (`#1C1C1C`).
const List<double> pdfDarkPageColorMatrix = <double>[
  _darkSpan * (1 - 2 * _lumaR),
  _darkSpan * (-2 * _lumaG),
  _darkSpan * (-2 * _lumaB),
  0,
  (_darkSpan + _darkFloor) * 255,
  _darkSpan * (-2 * _lumaR),
  _darkSpan * (1 - 2 * _lumaG),
  _darkSpan * (-2 * _lumaB),
  0,
  (_darkSpan + _darkFloor) * 255,
  _darkSpan * (-2 * _lumaR),
  _darkSpan * (-2 * _lumaG),
  _darkSpan * (1 - 2 * _lumaB),
  0,
  (_darkSpan + _darkFloor) * 255,
  0,
  0,
  0,
  1,
  0,
];

// Sepia endpoints: white paper maps to QuarkReaderPalettes.standard.sepia.page
// (#F4E6C9) and black ink maps to deep warm espresso (#241A0F), preserving
// color diagrams gently warmed with >13:1 text contrast.
const double _sepiaPaperR = 0xF4 / 255.0;
const double _sepiaPaperG = 0xE6 / 255.0;
const double _sepiaPaperB = 0xC9 / 255.0;
const double _sepiaInkR = 0x24 / 255.0;
const double _sepiaInkG = 0x1A / 255.0;
const double _sepiaInkB = 0x0F / 255.0;

/// Warm sepia parchment tint color matrix for [PdfPageColor.sepia] (#4904).
///
/// Linearly maps each channel `C` from `[0, 1]` into `[ink, paper]`, turning
/// white paper into warm parchment (`#F4E6C9`) and black text into dark brown
/// ink (`#241A0F`) while keeping color figures recognizable and warmly tinted.
const List<double> pdfSepiaPageColorMatrix = <double>[
  _sepiaPaperR - _sepiaInkR,
  0,
  0,
  0,
  _sepiaInkR * 255,
  0,
  _sepiaPaperG - _sepiaInkG,
  0,
  0,
  _sepiaInkG * 255,
  0,
  0,
  _sepiaPaperB - _sepiaInkB,
  0,
  _sepiaInkB * 255,
  0,
  0,
  0,
  1,
  0,
];

const ColorFilter _darkFilter = ColorFilter.matrix(pdfDarkPageColorMatrix);
const ColorFilter _sepiaFilter = ColorFilter.matrix(pdfSepiaPageColorMatrix);

/// The [ColorFilter] drawn over pdfrx's pages for [color], or null for
/// [PdfPageColor.original] (#4904).
ColorFilter? pdfPageColorFilter(PdfPageColor color) => switch (color) {
  PdfPageColor.original => null,
  PdfPageColor.sepia => _sepiaFilter,
  PdfPageColor.dark => _darkFilter,
};

/// The viewer backdrop color behind the PDF pages for [color] (#4904), so the
/// gutters around pages match a dark or sepia page instead of glaring gray.
Color pdfPageBackdropColor(PdfPageColor color) => switch (color) {
  PdfPageColor.original => Colors.grey,
  PdfPageColor.sepia => const Color(0xFFE3D4B7),
  PdfPageColor.dark => const Color(0xFF121213),
};

/// Applies a 4x5 Flutter color [matrix] to [color], matching GPU
/// [ColorFilter.matrix] math with channel clamping to `[0, 255]`.
Color applyColorMatrix(List<double> matrix, Color color) {
  final r = (color.r * 255.0).roundToDouble();
  final g = (color.g * 255.0).roundToDouble();
  final b = (color.b * 255.0).roundToDouble();
  final a = (color.a * 255.0).roundToDouble();
  int channel(int row) {
    final i = row * 5;
    final value =
        matrix[i] * r +
        matrix[i + 1] * g +
        matrix[i + 2] * b +
        matrix[i + 3] * a +
        matrix[i + 4];
    return value.round().clamp(0, 255);
  }

  return Color.fromARGB(channel(3), channel(0), channel(1), channel(2));
}
