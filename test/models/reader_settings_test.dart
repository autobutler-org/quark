import 'package:flutter/painting.dart' show Color, FontWeight;
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/models/reader_settings.dart';
import 'package:quark/utils/reader_config.dart';
import 'package:quark_widgets/quark_widgets.dart'
    show
        BookFont,
        BookPageAnimation,
        BookParagraphStyle,
        BookProgressDisplay,
        BookReadingMode,
        BookTextAlign,
        QuarkReaderPalette,
        QuarkReaderPalettes,
        ReaderRotationLock,
        ReaderTapLayout,
        ReadingRulerColor,
        ReadingRulerSettings,
        ReadingRulerStrength,
        ReadingRulerStyle;

/// #4853, #4856, #4859: the reader's settings, their steps, what they read back from
/// storage, and the page style they map to.
void main() {
  test('step tables cover the promised steps and include every default', () {
    expect(ReaderConfig.textSizes.length, greaterThanOrEqualTo(12));
    expect(ReaderConfig.textSizes.last, greaterThanOrEqualTo(48));
    expect(ReaderConfig.textSizes, contains(ReaderConfig.defaultTextSize));
    expect(ReaderConfig.weights, contains(ReaderConfig.defaultWeight));
    expect(ReaderConfig.fonts, contains(ReaderConfig.defaultFont));

    expect(ReaderConfig.lineHeights, hasLength(5));
    expect(ReaderConfig.lineHeights.first, lessThan(1.4));
    expect(ReaderConfig.lineHeights.last, 2.0);
    expect(ReaderConfig.lineHeights, contains(ReaderConfig.defaultLineHeight));

    expect(ReaderConfig.sideMargins, hasLength(5));
    expect(ReaderConfig.sideMargins, contains(ReaderConfig.defaultSideMargin));

    expect(ReaderConfig.letterSpacings.length, greaterThanOrEqualTo(3));
    expect(
      ReaderConfig.letterSpacings,
      contains(ReaderConfig.defaultLetterSpacing),
    );
    expect(ReaderConfig.wordSpacings.length, greaterThanOrEqualTo(3));
    expect(
      ReaderConfig.wordSpacings,
      contains(ReaderConfig.defaultWordSpacing),
    );
    expect(ReaderConfig.defaultTextAlign, BookTextAlign.left);
    expect(ReaderConfig.defaultParagraphStyle, BookParagraphStyle.gap);
  });

  test('the first size follows the device text size', () {
    expect(ReaderSettings.startingAt(1).textSize, ReaderConfig.defaultTextSize);
    expect(ReaderSettings.startingAt(1.5).textSize, 30);
    expect(ReaderSettings.startingAt(10).textSize, ReaderConfig.textSizes.last);
    expect(ReaderSettings.startingAt(0.1).textSize, ReaderConfig.textSizes[0]);
  });

  test('reads back what it stores', () {
    const settings = ReaderSettings(
      textSize: 43,
      weight: FontWeight.w700,
      font: BookFont.atkinsonHyperlegible,
      lineHeight: 2.0,
      sideMargin: 48,
      paragraphStyle: BookParagraphStyle.indent,
      textAlign: BookTextAlign.justify,
      letterSpacing: 1.2,
      wordSpacing: 3.5,
      tapLayout: ReaderTapLayout.leftHanded,
    );
    expect(ReaderSettings.fromJson(settings.toJson()), settings);
    expect(settings.textSizeStep, ReaderConfig.textSizes.indexOf(43));
    expect(settings.weightStep, 3);
    expect(settings.lineHeightStep, 4);
    expect(settings.sideMarginStep, 4);
    expect(settings.letterSpacingStep, 2);
    expect(settings.wordSpacingStep, 2);
  });

  test('a missing or unknown value takes its default or nearest step', () {
    expect(ReaderSettings.fromJson(const {}), const ReaderSettings());
    // Stored payload written before #4856 only had textSize and weight.
    expect(
      ReaderSettings.fromJson(const {'textSize': 24, 'weight': 600}),
      const ReaderSettings(textSize: 24, weight: FontWeight.w600),
    );
    expect(
      ReaderSettings.fromJson(const {
        'textSize': 'big',
        'weight': 650,
        'lineHeight': 9.0,
        'sideMargin': -4,
        'paragraphStyle': 'unknown',
        'textAlign': 'center',
        'letterSpacing': 10,
        'wordSpacing': 1.8,
      }),
      const ReaderSettings(
        weight: FontWeight.w600,
        lineHeight: 2.0,
        sideMargin: 8,
        letterSpacing: 2.4,
        wordSpacing: 1.5,
      ),
    );
    expect(ReaderSettings.fromJson(const {'textSize': 500}).textSize, 54);
    // #4854: settings kept before there was a font, or naming one since
    // removed, open in the default.
    expect(
      ReaderSettings.fromJson(const {'textSize': 22, 'weight': 400}).font,
      ReaderConfig.defaultFont,
    );
    expect(
      ReaderSettings.fromJson(const {'font': 'comicSans'}).font,
      ReaderConfig.defaultFont,
    );
    expect(
      ReaderSettings.fromJson(const {'tapLayout': 'unknown'}).tapLayout,
      ReaderConfig.defaultTapLayout,
    );
  });

  test('maps to the page style for both paragraph conventions', () {
    final gapStyle = bookReaderStyleFor(
      const ReaderSettings(
        textSize: 27,
        weight: FontWeight.w500,
        font: BookFont.literata,
        lineHeight: 1.8,
        sideMargin: 36,
        paragraphStyle: BookParagraphStyle.gap,
        textAlign: BookTextAlign.left,
        letterSpacing: 0.5,
        wordSpacing: 1.5,
      ),
    );
    expect(gapStyle.fontFamily, BookFont.literata.fontFamily);
    expect(gapStyle.fontSize, 27);
    expect(gapStyle.fontWeight, FontWeight.w500);
    expect(gapStyle.lineHeight, 1.8);
    expect(gapStyle.sideMargin, 36);
    expect(gapStyle.paragraphSpacing, ReaderConfig.paragraphGapSpacing);
    expect(gapStyle.paragraphIndent, 0);
    expect(gapStyle.textAlign, BookTextAlign.left);
    expect(gapStyle.letterSpacing, 0.5);
    expect(gapStyle.wordSpacing, 1.5);

    final indentStyle = bookReaderStyleFor(
      const ReaderSettings(
        paragraphStyle: BookParagraphStyle.indent,
        textAlign: BookTextAlign.justify,
      ),
    );
    expect(indentStyle.paragraphSpacing, 0);
    expect(indentStyle.paragraphIndent, ReaderConfig.paragraphFirstLineIndent);
    expect(indentStyle.textAlign, BookTextAlign.justify);
  });

  group('page color (#4859)', () {
    final palettes = QuarkReaderPalettes.standard;
    final noon = DateTime(2026, 12, 17, 12);

    test('reads back the colors and the night it stores', () {
      const settings = ReaderSettings(
        pageColor: QuarkReaderPalette.customId,
        customPage: Color(0xFF0D1B2A),
        customText: Color(0xFFFFE082),
        darkAtNight: true,
        nightStart: 20 * 60,
        nightEnd: 6 * 60 + 30,
        nightColor: 'black',
        dimPictures: false,
      );
      expect(ReaderSettings.fromJson(settings.toJson()), settings);
      expect(
        ReaderSettings.fromJson({...const ReaderSettings().toJson()}),
        const ReaderSettings(),
      );
    });

    test('an unknown or unreadable value takes its default', () {
      expect(
        ReaderSettings.fromJson(const {
          'pageColor': 'purple',
          'nightColor': 'sepia',
          'nightStart': 99999,
          'customPage': 'red',
          'darkAtNight': 'yes',
        }),
        const ReaderSettings(),
      );
      expect(ReaderSettings.fromJson(const {'pageColor': 7}).pageColor, isNull);
    });

    test('a palette, your own, or the app', () {
      expect(const ReaderSettings().paletteAt(noon, palettes), isNull);
      expect(
        const ReaderSettings(pageColor: 'paper').paletteAt(noon, palettes),
        palettes.paper,
      );
      final own = const ReaderSettings(
        pageColor: QuarkReaderPalette.customId,
        customPage: Color(0xFF000000),
        customText: Color(0xFFFFFFFF),
      ).paletteAt(noon, palettes)!;
      expect(own.page, const Color(0xFF000000));
      expect(own.text, const Color(0xFFFFFFFF));
    });

    test('the night runs past midnight and uses the night color', () {
      const settings = ReaderSettings(
        pageColor: 'white',
        darkAtNight: true,
        nightStart: 21 * 60,
        nightEnd: 7 * 60,
      );
      DateTime at(int hour, [int minute = 0]) =>
          DateTime(2026, 12, 17, hour, minute);
      expect(settings.isNightAt(at(20, 59)), isFalse);
      expect(settings.isNightAt(at(21)), isTrue);
      expect(settings.isNightAt(at(2)), isTrue);
      expect(settings.isNightAt(at(7)), isFalse);
      expect(settings.paletteAt(at(23), palettes), palettes.dark);
      expect(settings.paletteAt(at(12), palettes), palettes.white);
      expect(settings.copyWith(darkAtNight: false).isNightAt(at(23)), isFalse);
    });

    test('a night inside one day, and one that never comes', () {
      const day = ReaderSettings(
        darkAtNight: true,
        nightStart: 13 * 60,
        nightEnd: 14 * 60,
      );
      expect(day.isNightAt(DateTime(2026, 1, 1, 13, 30)), isTrue);
      expect(day.isNightAt(DateTime(2026, 1, 1, 14, 30)), isFalse);
      const never = ReaderSettings(
        darkAtNight: true,
        nightStart: 600,
        nightEnd: 600,
      );
      expect(never.isNightAt(DateTime(2026, 1, 1, 10)), isFalse);
      expect(never.nextChangeAfter(DateTime(2026, 1, 1, 10)), isNull);
    });

    test('the next change is the nearer of the start and the end', () {
      const settings = ReaderSettings(
        darkAtNight: true,
        nightStart: 21 * 60,
        nightEnd: 7 * 60,
      );
      expect(
        settings.nextChangeAfter(DateTime(2026, 12, 17, 12)),
        DateTime(2026, 12, 17, 21),
      );
      expect(
        settings.nextChangeAfter(DateTime(2026, 12, 17, 21)),
        DateTime(2026, 12, 18, 7),
      );
      expect(
        settings.nextChangeAfter(DateTime(2026, 12, 31, 23)),
        DateTime(2027, 1, 1, 7),
      );
      expect(const ReaderSettings().nextChangeAfter(noon), isNull);
    });
  });

  group('progress footer (#4851)', () {
    test('defaults to page in book and round-trips every choice', () {
      expect(
        const ReaderSettings().progressDisplay,
        ReaderConfig.defaultProgressDisplay,
      );
      for (final choice in BookProgressDisplay.values) {
        final settings = ReaderSettings(progressDisplay: choice);
        expect(ReaderSettings.fromJson(settings.toJson()), settings);
        expect(
          const ReaderSettings().copyWith(progressDisplay: choice),
          settings,
        );
      }
    });

    test('falls back to default for missing or unknown progressDisplay', () {
      expect(
        ReaderSettings.fromJson(const {
          'progressDisplay': 'unknown',
        }).progressDisplay,
        ReaderConfig.defaultProgressDisplay,
      );
      expect(
        ReaderSettings.fromJson(const {'progressDisplay': 42}).progressDisplay,
        ReaderConfig.defaultProgressDisplay,
      );
    });
  });

  group('page turning (#4915)', () {
    test('defaults stopAtChapterEnd to false and round-trips through JSON', () {
      expect(
        const ReaderSettings().stopAtChapterEnd,
        ReaderConfig.defaultStopAtChapterEnd,
      );
      const enabled = ReaderSettings(stopAtChapterEnd: true);
      expect(ReaderSettings.fromJson(enabled.toJson()), enabled);
      expect(const ReaderSettings().copyWith(stopAtChapterEnd: true), enabled);
      expect(enabled == const ReaderSettings(), isFalse);
    });

    test('falls back to default for missing or invalid stopAtChapterEnd', () {
      expect(
        ReaderSettings.fromJson(const {}).stopAtChapterEnd,
        ReaderConfig.defaultStopAtChapterEnd,
      );
      expect(
        ReaderSettings.fromJson(const {
          'stopAtChapterEnd': 'yes',
        }).stopAtChapterEnd,
        ReaderConfig.defaultStopAtChapterEnd,
      );
    });
  });

  group('page-turning choices (#4864)', () {
    test('new settings start at their defaults and read back what was '
        'stored', () {
      const fresh = ReaderSettings();
      expect(fresh.readingMode, BookReadingMode.paged);
      expect(fresh.pageAnimation, BookPageAnimation.slide);
      expect(fresh.volumeKeysTurnPages, isFalse);
      expect(fresh.keepScreenOn, isTrue);
      expect(fresh.rotationLock, ReaderRotationLock.followDevice);

      const picked = ReaderSettings(
        readingMode: BookReadingMode.scrolling,
        pageAnimation: BookPageAnimation.fade,
        volumeKeysTurnPages: true,
        keepScreenOn: false,
        rotationLock: ReaderRotationLock.landscape,
      );
      expect(ReaderSettings.fromJson(picked.toJson()), picked);
      expect(
        ReaderSettings.fromJson(const {
          'readingMode': 'sideways',
          'pageAnimation': 7,
          'keepScreenOn': 'yes',
          'rotationLock': 'upsideDown',
        }),
        fresh,
      );
    });
  });

  group('reading ruler (#4913)', () {
    test('reads back what it stores', () {
      const settings = ReaderSettings(
        readingRuler: ReadingRulerSettings(
          enabled: true,
          style: ReadingRulerStyle.dimmed,
          lines: 3,
          color: ReadingRulerColor.green,
          strength: ReadingRulerStrength.strong,
        ),
      );
      expect(ReaderSettings.fromJson(settings.toJson()), settings);
    });

    test('missing or unknown ruler fields take defaults', () {
      expect(
        ReaderSettings.fromJson(const {
          'readingRulerEnabled': 'yes',
          'readingRulerStyle': 'spotlight',
          'readingRulerLines': 9,
          'readingRulerColor': 'neon',
          'readingRulerStrength': 'max',
        }).readingRuler,
        ReaderConfig.defaultReadingRuler,
      );
      expect(
        ReaderSettings.fromJson(const {'textSize': 20}).readingRuler,
        ReadingRulerSettings.off,
      );
    });
  });
}
