import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart'
    show Brightness, Color, FontWeight;
import 'package:quark/models/reader_settings.dart';
import 'package:quark/models/reader_style.dart';
import 'package:quark/utils/reader_config.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Tests `ReaderStyle` (#4863): built-in presets, mapping to/from
/// `ReaderSettings`, `matches`, and JSON round-tripping for `/settings/me`.
void main() {
  test(
    'built-in styles cover Standard, Large print, High contrast, Compact and Night',
    () {
      final darkBuiltIns = ReaderStyle.builtIns(brightness: Brightness.dark);
      final lightBuiltIns = ReaderStyle.builtIns(brightness: Brightness.light);

      expect(darkBuiltIns.map((s) => s.name), [
        'Standard',
        'Large print',
        'High contrast',
        'Compact',
        'Night',
      ]);

      final standard = darkBuiltIns[0];
      expect(standard.matches(const ReaderSettings()), isTrue);

      final largePrint = darkBuiltIns[1];
      expect(largePrint.font, BookFont.atkinsonHyperlegible);
      expect(largePrint.textSize, greaterThan(ReaderConfig.defaultTextSize));
      expect(
        largePrint.lineHeight,
        greaterThan(ReaderConfig.defaultLineHeight),
      );
      expect(largePrint.weight, FontWeight.w500);
      expect(ReaderConfig.textSizes, contains(largePrint.textSize));
      expect(ReaderConfig.lineHeights, contains(largePrint.lineHeight));

      final hcDark = darkBuiltIns[2];
      expect(hcDark.weight, FontWeight.w700);
      expect(hcDark.pageColor, QuarkReaderPalette.customId);
      expect(hcDark.customPage, const Color(0xFF000000));
      expect(hcDark.customText, const Color(0xFFFFFFFF));

      final hcLight = lightBuiltIns[2];
      expect(hcLight.weight, FontWeight.w700);
      expect(hcLight.pageColor, QuarkReaderPalette.customId);
      expect(hcLight.customPage, const Color(0xFFFFFFFF));
      expect(hcLight.customText, const Color(0xFF000000));

      final compact = darkBuiltIns[3];
      expect(compact.textSize, lessThan(ReaderConfig.defaultTextSize));
      expect(compact.lineHeight, lessThan(ReaderConfig.defaultLineHeight));
      expect(compact.sideMargin, lessThan(ReaderConfig.defaultSideMargin));
      expect(compact.paragraphStyle, BookParagraphStyle.indent);

      final night = darkBuiltIns[4];
      expect(night.pageColor, QuarkReaderPalette.customId);
      expect(night.customPage, const Color(0xFF000000));
      expect(
        contrastRatio(night.customText, night.customPage),
        greaterThanOrEqualTo(QuarkReaderPalette.minimumContrast),
      );
    },
  );

  test(
    'applyTo updates style fields and keeps device night schedule intact',
    () {
      const initial = ReaderSettings(
        darkAtNight: true,
        nightStart: 22 * 60,
        nightEnd: 6 * 60,
        nightColor: 'dark',
      );
      const style = ReaderStyle(
        id: 'evening',
        name: 'Evening',
        font: BookFont.literata,
        textSize: 24,
        weight: FontWeight.w600,
        lineHeight: 1.8,
        sideMargin: 36,
        paragraphStyle: BookParagraphStyle.indent,
        textAlign: BookTextAlign.justify,
        letterSpacing: 0.5,
        wordSpacing: 1.5,
        pageColor: 'sepia',
        dimPictures: false,
      );

      final applied = style.applyTo(initial);
      expect(style.matches(applied), isTrue);
      expect(applied.darkAtNight, isTrue);
      expect(applied.nightStart, 22 * 60);
      expect(applied.nightEnd, 6 * 60);
      expect(applied.nightColor, 'dark');

      expect(style.matches(applied.copyWith(textSize: 27)), isFalse);
    },
  );

  test(
    'JSON round-trip preserves all fields including custom #rrggbb colors',
    () {
      const styles = [
        ReaderStyle(
          id: 'match-app',
          name: 'Match',
          font: BookFont.geist,
          textSize: 18,
          weight: FontWeight.w500,
          lineHeight: 1.4,
          sideMargin: 16,
          paragraphStyle: BookParagraphStyle.indent,
          textAlign: BookTextAlign.justify,
          letterSpacing: 1.2,
          wordSpacing: 3.5,
        ),
        ReaderStyle(
          id: 'warm-night',
          name: 'Warm Night',
          font: BookFont.atkinsonHyperlegible,
          textSize: 27,
          weight: FontWeight.w700,
          lineHeight: 2.0,
          sideMargin: 8,
          paragraphStyle: BookParagraphStyle.gap,
          textAlign: BookTextAlign.left,
          letterSpacing: 0.5,
          wordSpacing: 1.5,
          pageColor: QuarkReaderPalette.customId,
          customPage: Color(0xFF000000),
          customText: Color(0xFFC8A97E),
          dimPictures: false,
        ),
      ];

      final encoded = [for (final s in styles) s.toJson()];
      expect(encoded[0].containsKey('pageColor'), isFalse);
      expect(encoded[0].containsKey('customPage'), isFalse);
      expect(encoded[1]['customPage'], '#000000');
      expect(encoded[1]['customText'], '#c8a97e');

      final decoded = ReaderStyle.listFromJson(encoded);
      expect(decoded, styles);

      // Skips malformed entries without throwing.
      expect(
        ReaderStyle.listFromJson([
          {'id': '', 'name': 'Missing id'},
          {'id': 'no-name', 'name': '   '},
          'not-a-map',
          encoded[0],
        ]),
        [styles[0]],
      );
    },
  );
}
