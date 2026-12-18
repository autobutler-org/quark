import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/widgets/pdf_viewer/pdf_page_color_filter.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Applies a 4x5 Flutter color matrix to an RGB color in 0..255.
(int, int, int) _apply(List<double> m, int r, int g, int b) {
  int ch(int row) =>
      (m[row * 5] * r +
              m[row * 5 + 1] * g +
              m[row * 5 + 2] * b +
              m[row * 5 + 4])
          .round()
          .clamp(0, 255);
  return (ch(0), ch(1), ch(2));
}

void main() {
  const palettes = QuarkReaderPalettes.standard;

  test('Original uses no color filter and no reader palette override', () {
    expect(pdfPageColorFilterFor(PdfPageColor.original, palettes), isNull);
    expect(pdfReaderPaletteFor(PdfPageColor.original, palettes), isNull);
    expect(
      pdfViewerBackgroundFor(PdfPageColor.original, palettes),
      Colors.grey,
    );
  });

  test('Dark inverts lightness while keeping hues', () {
    final matrix = pdfDarkColorMatrix(palettes.dark);
    final darkPage = palettes.dark.page;
    final darkText = palettes.dark.text;

    // White paper maps to the dark palette's page color.
    final white = _apply(matrix, 255, 255, 255);
    expect(white.$1, closeTo((darkPage.r * 255).round(), 1));
    expect(white.$2, closeTo((darkPage.g * 255).round(), 1));
    expect(white.$3, closeTo((darkPage.b * 255).round(), 1));

    // Black ink maps to the dark palette's light text color.
    final black = _apply(matrix, 0, 0, 0);
    expect(black.$1, closeTo((darkText.r * 255).round(), 1));
    expect(black.$2, closeTo((darkText.g * 255).round(), 1));
    expect(black.$3, closeTo((darkText.b * 255).round(), 1));

    // Primary hues stay on their own side (not flipped to cyan/magenta/yellow).
    final red = _apply(matrix, 220, 40, 40);
    expect(red.$1, greaterThan(red.$2));
    expect(red.$1, greaterThan(red.$3));

    final green = _apply(matrix, 40, 200, 40);
    expect(green.$2, greaterThan(green.$1));
    expect(green.$2, greaterThan(green.$3));

    final blue = _apply(matrix, 40, 60, 220);
    expect(blue.$3, greaterThan(blue.$1));
    expect(blue.$3, greaterThan(blue.$2));

    expect(pdfPageColorFilterFor(PdfPageColor.dark, palettes), isNotNull);
    expect(pdfReaderPaletteFor(PdfPageColor.dark, palettes), palettes.dark);
  });

  test('Sepia tints white paper and black ink to the sepia palette', () {
    final matrix = pdfSepiaColorMatrix(palettes.sepia);
    final sepiaPage = palettes.sepia.page;
    final sepiaText = palettes.sepia.text;

    final white = _apply(matrix, 255, 255, 255);
    expect(white.$1, closeTo((sepiaPage.r * 255).round(), 1));
    expect(white.$2, closeTo((sepiaPage.g * 255).round(), 1));
    expect(white.$3, closeTo((sepiaPage.b * 255).round(), 1));

    final black = _apply(matrix, 0, 0, 0);
    expect(black.$1, closeTo((sepiaText.r * 255).round(), 1));
    expect(black.$2, closeTo((sepiaText.g * 255).round(), 1));
    expect(black.$3, closeTo((sepiaText.b * 255).round(), 1));

    // Warm tint keeps red > green > blue on neutral paper.
    expect(white.$1, greaterThan(white.$2));
    expect(white.$2, greaterThan(white.$3));

    expect(pdfPageColorFilterFor(PdfPageColor.sepia, palettes), isNotNull);
    expect(pdfReaderPaletteFor(PdfPageColor.sepia, palettes), palettes.sepia);
  });
}
