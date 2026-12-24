import 'package:material_ui/material_ui.dart' show Brightness, Color;
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/models/reader_settings.dart';
import 'package:quark/models/reader_style.dart';
import 'package:quark/utils/reader_config.dart';
import 'package:quark_widgets/quark_widgets.dart'
    show
        QuarkReaderPalette,
        QuarkReaderPalettes,
        QuarkReaderWarmthFilter,
        contrastRatio;

/// Pure Dart tests for reader warmth settings, persistence, style isolation,
/// multiplicative color-temperature matrix math, and WCAG contrast across all
/// built-in palettes and the Night style (#4861).
void main() {
  group('ReaderConfig warmth table', () {
    test('provides 11 even steps from 0.0 to 1.0 including the default', () {
      expect(ReaderConfig.warmthSteps, hasLength(11));
      expect(ReaderConfig.warmthSteps.first, 0.0);
      expect(ReaderConfig.warmthSteps.last, 1.0);
      expect(ReaderConfig.defaultWarmth, 0.0);
      expect(ReaderConfig.warmthSteps, contains(ReaderConfig.defaultWarmth));
      for (var i = 1; i < ReaderConfig.warmthSteps.length; i++) {
        expect(
          ReaderConfig.warmthSteps[i],
          greaterThan(ReaderConfig.warmthSteps[i - 1]),
        );
      }
    });
  });

  group('ReaderSettings warmth', () {
    test('defaults to 0.0 (step 0) and round-trips through JSON', () {
      const defaults = ReaderSettings();
      expect(defaults.warmth, 0.0);
      expect(defaults.warmthStep, 0);

      for (var i = 0; i < ReaderConfig.warmthSteps.length; i++) {
        final stepValue = ReaderConfig.warmthSteps[i];
        final settings = ReaderSettings(warmth: stepValue);
        expect(settings.warmthStep, i);
        expect(ReaderSettings.fromJson(settings.toJson()), settings);
        expect(defaults.copyWith(warmth: stepValue), settings);
      }
    });

    test(
      'snaps off-table or out-of-range JSON values and defaults missing',
      () {
        expect(ReaderSettings.fromJson(const {}).warmth, 0.0);
        expect(ReaderSettings.fromJson(const {'warmth': 'warm'}).warmth, 0.0);
        expect(ReaderSettings.fromJson(const {'warmth': -0.5}).warmth, 0.0);
        expect(ReaderSettings.fromJson(const {'warmth': 2.5}).warmth, 1.0);
        expect(ReaderSettings.fromJson(const {'warmth': 0.34}).warmth, 0.3);
        expect(ReaderSettings.fromJson(const {'warmth': 0.36}).warmth, 0.4);
      },
    );

    test('equality and hashCode include warmth', () {
      const a = ReaderSettings(warmth: 0.4);
      const b = ReaderSettings(warmth: 0.4);
      const c = ReaderSettings(warmth: 0.5);
      expect(a, b);
      expect(a.hashCode, b.hashCode);
      expect(a, isNot(c));
    });

    test(
      'ReaderStyle keeps device-local warmth intact on applyTo and matches',
      () {
        const current = ReaderSettings(warmth: 0.6, darkAtNight: true);
        for (final style in [
          ...ReaderStyle.builtIns(brightness: Brightness.light),
          ...ReaderStyle.builtIns(brightness: Brightness.dark),
        ]) {
          final applied = style.applyTo(current);
          expect(applied.warmth, 0.6, reason: 'style ${style.id}');
          expect(style.matches(applied), isTrue, reason: 'style ${style.id}');
        }
      },
    );
  });

  group('QuarkReaderWarmthFilter matrix math', () {
    test('is the identity matrix at 0.0 and clamps out-of-range inputs', () {
      final zero = QuarkReaderWarmthFilter.matrixFor(0.0);
      expect(zero, hasLength(20));
      expect(zero, [
        1.0,
        0,
        0,
        0,
        0,
        0,
        1.0,
        0,
        0,
        0,
        0,
        0,
        1.0,
        0,
        0,
        0,
        0,
        0,
        1.0,
        0,
      ]);
      expect(QuarkReaderWarmthFilter.matrixFor(-1.0), zero);
      expect(
        QuarkReaderWarmthFilter.matrixFor(2.0),
        QuarkReaderWarmthFilter.matrixFor(1.0),
      );
    });

    test(
      'scales green by 1 - 0.16*w and blue by 1 - 0.48*w while keeping red and alpha',
      () {
        final full = QuarkReaderWarmthFilter.matrixFor(1.0);
        expect(full[0], closeTo(1.0, 1e-9));
        expect(full[6], closeTo(0.84, 1e-9));
        expect(full[12], closeTo(0.52, 1e-9));
        expect(full[18], closeTo(1.0, 1e-9));
        // Zero translation offsets preserve true black.
        expect(full[4], 0);
        expect(full[9], 0);
        expect(full[14], 0);
        expect(full[19], 0);

        final half = QuarkReaderWarmthFilter.matrixFor(0.5);
        expect(half[0], closeTo(1.0, 1e-9));
        expect(half[6], closeTo(0.92, 1e-9));
        expect(half[12], closeTo(0.76, 1e-9));
      },
    );

    test(
      'applyToColor keeps pure black at #000000 and warms light colors cleanly',
      () {
        const black = Color(0xFF000000);
        const white = Color(0xFFFFFFFF);
        const blackText = Color(0xFFC8C8C6);
        const translucent = Color(0x80FFFFFF);

        for (final w in ReaderConfig.warmthSteps) {
          expect(QuarkReaderWarmthFilter.applyToColor(black, w), black);
        }

        expect(QuarkReaderWarmthFilter.applyToColor(white, 0.0), white);
        expect(
          QuarkReaderWarmthFilter.applyToColor(white, 1.0),
          const Color(0xFFFFD685),
        );
        expect(
          QuarkReaderWarmthFilter.applyToColor(blackText, 1.0),
          const Color(0xFFC8A867),
        );
        expect(
          QuarkReaderWarmthFilter.applyToColor(translucent, 1.0),
          const Color(0x80FFD685),
        );
      },
    );

    test(
      'preserves WCAG AAA body contrast (>= 7.0) and WCAG AA link contrast (>= 4.5) '
      'on all six built-in palettes and Night style at every warmth step',
      () {
        const minBody = 7.0;
        const minLink = QuarkReaderPalette.minimumContrast;

        for (final palette in QuarkReaderPalettes.standard.all) {
          for (final w in ReaderConfig.warmthSteps) {
            final page = QuarkReaderWarmthFilter.applyToColor(palette.page, w);
            final text = QuarkReaderWarmthFilter.applyToColor(palette.text, w);
            final link = QuarkReaderWarmthFilter.applyToColor(palette.link, w);

            expect(
              contrastRatio(text, page),
              greaterThanOrEqualTo(minBody),
              reason: '${palette.id} text at warmth $w',
            );
            expect(
              contrastRatio(link, page),
              greaterThanOrEqualTo(minLink),
              reason: '${palette.id} link at warmth $w',
            );
          }
        }

        // Built-in Night style (#C8A97E on #000000).
        const nightPage = Color(0xFF000000);
        const nightText = ReaderStyle.nightTextColor;
        final nightPalette = QuarkReaderPalette.custom(
          page: nightPage,
          text: nightText,
        );
        for (final w in ReaderConfig.warmthSteps) {
          final page = QuarkReaderWarmthFilter.applyToColor(
            nightPalette.page,
            w,
          );
          final text = QuarkReaderWarmthFilter.applyToColor(
            nightPalette.text,
            w,
          );
          final link = QuarkReaderWarmthFilter.applyToColor(
            nightPalette.link,
            w,
          );

          expect(page, nightPage, reason: 'Night true black at warmth $w');
          expect(
            contrastRatio(text, page),
            greaterThanOrEqualTo(minBody),
            reason: 'Night text at warmth $w',
          );
          expect(
            contrastRatio(link, page),
            greaterThanOrEqualTo(minLink),
            reason: 'Night link at warmth $w',
          );
        }
      },
    );
  });
}
