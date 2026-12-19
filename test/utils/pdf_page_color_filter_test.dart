import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/utils/pdf_page_color_filter.dart';
import 'package:quark_widgets/quark_widgets.dart';

void main() {
  group('pdfPageColorFilter', () {
    test('original applies no filter', () {
      expect(pdfPageColorFilter(PdfPageColor.original), isNull);
      expect(pdfPageBackdropColor(PdfPageColor.original), Colors.grey);
    });

    test('dark inverts white/black with high contrast while preserving hues', () {
      expect(pdfPageColorFilter(PdfPageColor.dark), isNotNull);

      final darkWhite = applyColorMatrix(pdfDarkPageColorMatrix, Colors.white);
      final darkBlack = applyColorMatrix(pdfDarkPageColorMatrix, Colors.black);

      // White paper becomes dark charcoal; black ink becomes light gray.
      expect(darkWhite.computeLuminance(), lessThan(0.05));
      expect(darkBlack.computeLuminance(), greaterThan(0.65));
      expect(contrastRatio(darkBlack, darkWhite), greaterThan(10.0));

      // Chromatic hues stay intact rather than inverting to their 180° opposite.
      for (final sample in const [
        Color(0xFFCC3333), // red
        Color(0xFF2E7D32), // green
        Color(0xFF1E40AF), // blue
        Color(0xFFD97706), // amber/orange
      ]) {
        final inverted = applyColorMatrix(pdfDarkPageColorMatrix, sample);
        final beforeHue = HSVColor.fromColor(sample).hue;
        final afterHue = HSVColor.fromColor(inverted).hue;
        final diff = ((beforeHue - afterHue).abs() % 360);
        final shortest = diff > 180 ? 360 - diff : diff;
        expect(
          shortest,
          lessThan(5.0),
          reason: '$sample hue $beforeHue shifted to $afterHue',
        );
      }
    });

    test('sepia applies a warm parchment tint with readable ink contrast', () {
      expect(pdfPageColorFilter(PdfPageColor.sepia), isNotNull);

      final sepiaPaper = applyColorMatrix(
        pdfSepiaPageColorMatrix,
        Colors.white,
      );
      final sepiaInk = applyColorMatrix(pdfSepiaPageColorMatrix, Colors.black);

      // Matches the sepia reader palette's warm paper tone (R > G > B).
      expect(sepiaPaper, const Color(0xFFF4E6C9));
      expect(sepiaPaper.r, greaterThan(sepiaPaper.g));
      expect(sepiaPaper.g, greaterThan(sepiaPaper.b));
      expect(contrastRatio(sepiaInk, sepiaPaper), greaterThan(10.0));
    });
  });
}
