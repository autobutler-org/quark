import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

void main() {
  // #4098: classic takes the product site's canvas, ink, and control radius.
  test('classic matches the product site palette', () {
    expect(QuarkTokens.light.background, const Color(0xFFF7F6F3));
    expect(QuarkTokens.dark.background, const Color(0xFF161615));
    expect(QuarkTokens.light.primary, const Color(0xFF111111));
    expect(QuarkTokens.dark.primary, const Color(0xFFF2F1EE));
    expect(QuarkTokens.light.primaryForeground, const Color(0xFFFFFFFF));
    expect(QuarkTokens.dark.primaryForeground, const Color(0xFF161615));
    expect(QuarkTokens.light.focus, const Color(0xFF1F6C9F));
    expect(QuarkTokens.dark.focus, const Color(0xFF8CC7EE));
    expect(QuarkTokens.light.focus, isNot(QuarkTokens.light.primary));
    expect(QuarkTokens.dark.focus, isNot(QuarkTokens.dark.primary));
    expect(QuarkTokens.light.foreground, const Color(0xFF111111));
    expect(QuarkTokens.light.secondaryForeground, const Color(0xFF2F3437));
    for (final tokens in [
      QuarkTokens.light,
      QuarkTokens.dark,
      QuarkTokens.highContrastLight,
      QuarkTokens.highContrastDark,
    ]) {
      expect(tokens.radiusSm, 4);
      expect(tokens.radiusMd, 6);
      expect(tokens.radiusLg, 12);
      expect(tokens.spacingXs, 4);
      expect(tokens.spacingXl, 32);
    }
    expect(
      QuarkTokens.highContrastLight.background,
      QuarkTokens.light.background,
    );
    expect(
      QuarkTokens.highContrastDark.background,
      QuarkTokens.dark.background,
    );
    // High contrast keeps its own text. The site's muted gray is classic's.
    expect(
      QuarkTokens.highContrastLight.mutedForeground,
      isNot(const Color(0xFF6A6964)),
    );
    expect(
      QuarkTokens.highContrastDark.mutedForeground,
      isNot(const Color(0xFF9C9A94)),
    );
  });

  group('QuarkTokens', () {
    test('copyWith replaces only what it is given', () {
      const base = QuarkTokens.dark;
      final edited = base.copyWith(
        primary: const Color(0xFF00FF00),
        radiusLg: 20,
      );

      expect(edited.primary, const Color(0xFF00FF00));
      expect(edited.radiusLg, 20);
      expect(edited.background, base.background);
      expect(edited.spacingMd, base.spacingMd);
    });

    test('copyWith with no arguments round-trips to an equal value', () {
      expect(QuarkTokens.dark.copyWith(), QuarkTokens.dark);
      expect(QuarkTokens.light.copyWith(), QuarkTokens.light);
      expect(QuarkTokens.dark.copyWith().hashCode, QuarkTokens.dark.hashCode);
    });

    test('dark and light are different token sets', () {
      expect(QuarkTokens.dark, isNot(QuarkTokens.light));
      expect(QuarkTokens.dark.background, isNot(QuarkTokens.light.background));
      // Each mode has its own ink (#4098).
      expect(QuarkTokens.dark.primary, isNot(QuarkTokens.light.primary));
    });

    test('lerp moves every value and ends on the target', () {
      final half = QuarkTokens.dark.lerp(QuarkTokens.light, 0.5);
      expect(half.background, isNot(QuarkTokens.dark.background));

      expect(QuarkTokens.dark.lerp(QuarkTokens.light, 1), QuarkTokens.light);
      expect(QuarkTokens.dark.lerp(null, 0.5), QuarkTokens.dark);
    });

    test('the chrome tokens and outline take part in copyWith, equality and '
        'lerp', () {
      const base = QuarkTokens.light;
      for (final (edited, read) in <(QuarkTokens, Color Function(QuarkTokens))>[
        (base.copyWith(chrome: _marker), (t) => t.chrome),
        (base.copyWith(chromeBorder: _marker), (t) => t.chromeBorder),
        (base.copyWith(chromeForeground: _marker), (t) => t.chromeForeground),
        (
          base.copyWith(chromeSecondaryForeground: _marker),
          (t) => t.chromeSecondaryForeground,
        ),
        (
          base.copyWith(chromeMutedForeground: _marker),
          (t) => t.chromeMutedForeground,
        ),
        (base.copyWith(chromePrimary: _marker), (t) => t.chromePrimary),
        (base.copyWith(outline: _marker), (t) => t.outline),
      ]) {
        expect(read(edited), _marker);
        expect(edited, isNot(base));
        expect(edited.hashCode, isNot(base.hashCode));
        expect(read(base.lerp(edited, 1)), _marker);
        expect(read(base.lerp(edited, 0.5)), isNot(read(base)));
        expect(read(base.lerp(edited, 0.5)), isNot(_marker));
      }
    });

    test('onChrome swaps in the chrome text, hairline and accent', () {
      final tokens = QuarkThemeColor.violet.tokensFor(Brightness.light);
      final onChrome = tokens.onChrome;

      expect(onChrome.foreground, tokens.chromeForeground);
      expect(onChrome.cardForeground, tokens.chromeForeground);
      expect(onChrome.secondaryForeground, tokens.chromeSecondaryForeground);
      expect(onChrome.mutedForeground, tokens.chromeMutedForeground);
      expect(onChrome.border, tokens.chromeBorder);
      expect(onChrome.primary, tokens.chromePrimary);
      expect(onChrome, isNot(tokens));
      // Surfaces, the accent's foreground and the scale are left alone.
      expect(
        onChrome,
        tokens.copyWith(
          foreground: tokens.chromeForeground,
          cardForeground: tokens.chromeForeground,
          secondaryForeground: tokens.chromeSecondaryForeground,
          mutedForeground: tokens.chromeMutedForeground,
          border: tokens.chromeBorder,
          primary: tokens.chromePrimary,
        ),
      );
      expect(onChrome.onChrome, onChrome);
      // The shipped sets draw chrome the way they draw content.
      expect(QuarkTokens.light.onChrome, QuarkTokens.light);
      expect(QuarkTokens.dark.onChrome, QuarkTokens.dark);
    });

    testWidgets('of() reads the tokens off the theme', (tester) async {
      final edited = QuarkTokens.light.copyWith(
        success: const Color(0xFF123456),
      );
      late QuarkTokens seen;

      await tester.pumpWidget(
        MaterialApp(
          theme: QuarkTheme.from(edited, Brightness.light),
          home: Builder(
            builder: (context) {
              seen = QuarkTokens.of(context);
              return const SizedBox.shrink();
            },
          ),
        ),
      );

      expect(seen, edited);
      expect(seen.success, const Color(0xFF123456));
    });

    testWidgets('of() falls back to dark without the extension', (
      tester,
    ) async {
      late QuarkTokens seen;

      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(),
          home: Builder(
            builder: (context) {
              seen = QuarkTokens.of(context);
              return const SizedBox.shrink();
            },
          ),
        ),
      );

      expect(seen, QuarkTokens.dark);
    });

    test('both sets offer the same event colors, a blue first', () {
      // An event stores its index, and its color does not follow the theme
      // color (#2740). Light's blue is darker so it holds 3:1 (#3936).
      for (final (tokens, blue) in [
        (QuarkTokens.dark, const Color(0xFF0EA5E9)),
        (QuarkTokens.light, const Color(0xFF0284C7)),
      ]) {
        expect(tokens.eventColors, hasLength(6));
        expect(tokens.eventColors.first, blue);
      }
    });

    // #3936: a device tag squeezed to its outline is told apart by color
    // alone, so every event color is a 3:1 non-text color on the card.
    test('every event color is 3:1 on the card in every theme', () {
      final sets = <String, QuarkTokens>{
        'dark': QuarkTokens.dark,
        'light': QuarkTokens.light,
        'highContrastDark': QuarkTokens.highContrastDark,
        'highContrastLight': QuarkTokens.highContrastLight,
        for (final preset in QuarkThemeColor.presets)
          for (final brightness in Brightness.values)
            for (final highContrast in [false, true])
              '${preset.name} ${brightness.name}${highContrast ? ' hc' : ''}':
                  preset.tokensFor(brightness, highContrast: highContrast),
      };
      for (final MapEntry(key: name, value: tokens) in sets.entries) {
        for (final (i, color) in tokens.eventColors.indexed) {
          expect(
            contrastRatio(color, tokens.card),
            greaterThanOrEqualTo(3),
            reason: '$name event color $i',
          );
        }
        // #4838: the household's color is a neutral of its own, 3:1 on
        // the card and apart from slate, the one person color it is nearest.
        expect(
          contrastRatio(tokens.householdEventColor, tokens.card),
          greaterThanOrEqualTo(3),
          reason: '$name household event color',
        );
        expect(
          contrastRatio(tokens.householdEventColor, tokens.eventColors.last),
          greaterThanOrEqualTo(1.5),
          reason: '$name household event color against slate',
        );
      }
    });

    test('event colors take part in equality and lerp', () {
      final recolored = QuarkTokens.dark.copyWith(
        eventColors: [...QuarkTokens.dark.eventColors]
          ..[1] = const Color(0xFF123456),
      );
      expect(recolored, isNot(QuarkTokens.dark));
      expect(
        QuarkTokens.dark.lerp(QuarkTokens.light, 1).eventColors,
        QuarkTokens.light.eventColors,
      );
    });
  });

  /// #2601: the high-contrast sets aim for WCAG AAA. #3071: so does the set
  /// every preset theme color yields, `classic` being the shipped pair.
  group('high-contrast tokens', () {
    test('classic yields the shipped sets', () {
      expect(
        QuarkThemeColor.classic.tokensFor(Brightness.dark, highContrast: true),
        QuarkTokens.highContrastDark,
      );
      expect(
        QuarkThemeColor.classic.tokensFor(Brightness.light, highContrast: true),
        QuarkTokens.highContrastLight,
      );
    });

    for (final (name, tokens) in [
      for (final themeColor in QuarkThemeColor.presets)
        for (final brightness in Brightness.values)
          (
            '${themeColor.storageValue} ${brightness.name}',
            themeColor.tokensFor(brightness, highContrast: true),
          ),
    ]) {
      final surfaces = {
        'background': tokens.background,
        'card': tokens.card,
        'sidebar': tokens.sidebar,
        'input': tokens.input,
        'chrome': tokens.chrome,
      };

      test('$name: every text token is 7:1 on every surface', () {
        final texts = {
          'foreground': tokens.foreground,
          'cardForeground': tokens.cardForeground,
          'secondaryForeground': tokens.secondaryForeground,
          'mutedForeground': tokens.mutedForeground,
          'primary': tokens.primary,
          'error': tokens.error,
          'chromeForeground': tokens.chromeForeground,
          'chromeSecondaryForeground': tokens.chromeSecondaryForeground,
          'chromeMutedForeground': tokens.chromeMutedForeground,
          'chromePrimary': tokens.chromePrimary,
        };
        for (final text in texts.entries) {
          for (final surface in surfaces.entries) {
            expect(
              contrastRatio(text.value, surface.value),
              greaterThanOrEqualTo(7),
              reason: '${text.key} on ${surface.key}',
            );
          }
        }
      });

      test('$name: text on the accent and error fills is 7:1', () {
        expect(
          contrastRatio(tokens.primaryForeground, tokens.primary),
          greaterThanOrEqualTo(7),
        );
        expect(
          contrastRatio(tokens.primaryForeground, tokens.chromePrimary),
          greaterThanOrEqualTo(7),
        );
        expect(
          contrastRatio(tokens.errorForeground, tokens.error),
          greaterThanOrEqualTo(7),
        );
      });

      test('$name: warning and success are 4.5:1 on every surface', () {
        for (final accent in [tokens.warning, tokens.success]) {
          for (final surface in surfaces.entries) {
            expect(
              contrastRatio(accent, surface.value),
              greaterThanOrEqualTo(4.5),
              reason: '$accent on ${surface.key}',
            );
          }
        }
      });

      test('$name: borders are 3:1 on every surface', () {
        for (final border in [tokens.border, tokens.chromeBorder]) {
          for (final surface in surfaces.entries) {
            expect(
              contrastRatio(border, surface.value),
              greaterThanOrEqualTo(3),
              reason: 'border on ${surface.key}',
            );
          }
        }
      });

      test('$name: the focus ring is at least three pixels', () {
        expect(tokens.focusRingWidth, greaterThanOrEqualTo(3));
      });
    }

    test('copyWith round-trips to an equal value', () {
      const tokens = QuarkTokens.highContrastDark;
      expect(tokens.copyWith(), tokens);
      expect(tokens.copyWith().hashCode, tokens.hashCode);
    });

    test('focusRingWidth takes part in copyWith, equality and lerp', () {
      final edited = QuarkTokens.dark.copyWith(focusRingWidth: 5);
      expect(edited.focusRingWidth, 5);
      expect(edited, isNot(QuarkTokens.dark));
      expect(QuarkTokens.dark.lerp(edited, 0.5).focusRingWidth, 3.5);
    });
  });
}

/// A color no token has, to tell an edited field from the rest.
const Color _marker = Color(0xFF123456);
