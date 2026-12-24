import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The reader palettes (#4859): every built-in one is readable, and the
/// theme each makes keeps the reader's bars and panel readable too.
void main() {
  const minimum = QuarkReaderPalette.minimumContrast;
  final palettes = QuarkReaderPalettes.standard.all;

  test('there are six, with distinct ids', () {
    expect(palettes.map((p) => p.id), [
      'white',
      'paper',
      'sepia',
      'gray',
      'dark',
      'black',
    ]);
  });

  for (final palette in palettes) {
    group(palette.label, () {
      test('body text and links meet WCAG AA on the page', () {
        expect(
          contrastRatio(palette.text, palette.page),
          greaterThanOrEqualTo(minimum),
          reason: 'text',
        );
        expect(
          contrastRatio(palette.link, palette.page),
          greaterThanOrEqualTo(minimum),
          reason: 'link',
        );
      });

      test('selected text stays readable', () {
        final selected = Color.alphaBlend(palette.selection, palette.page);
        expect(
          contrastRatio(palette.text, selected),
          greaterThanOrEqualTo(minimum),
        );
      });

      test('highlighted text stays readable', () {
        for (final highlight in palette.highlights) {
          final marked = Color.alphaBlend(highlight, palette.page);
          expect(
            contrastRatio(palette.text, marked),
            greaterThanOrEqualTo(minimum),
            reason: '$highlight',
          );
        }
      });

      test('Read Aloud sentence and word highlights stay readable', () {
        for (final (label, tint) in [
          ('sentence', palette.readAloudSentenceColor),
          ('word', palette.readAloudWordColor),
        ]) {
          final marked = Color.alphaBlend(tint, palette.page);
          expect(
            contrastRatio(palette.text, marked),
            greaterThanOrEqualTo(minimum),
            reason: '${palette.id} read aloud $label',
          );
        }
      });

      test(
        'reading ruler tint stays readable for every color and strength',
        () {
          for (final color in ReadingRulerColor.values) {
            for (final strength in ReadingRulerStrength.values) {
              final tint = palette.rulerBandColor(color, strength);
              final blended = Color.alphaBlend(tint, palette.page);
              expect(
                contrastRatio(palette.text, blended),
                greaterThanOrEqualTo(minimum),
                reason: '${palette.id} ${color.name} ${strength.name}',
              );
              final scrim = palette.rulerDimScrimColor(color, strength);
              expect(scrim.a, greaterThan(0));
              expect(scrim.a, lessThan(1));
            }
            expect(palette.rulerSwatchColor(color).a, closeTo(1.0, 0.01));
            expect(palette.rulerBorderColor(color).a, greaterThan(0));
          }
        },
      );

      test('its tokens keep the bars and panel readable', () {
        final tokens = palette.tokensOver(QuarkTokens.light);
        for (final (name, text) in [
          ('foreground', tokens.foreground),
          ('mutedForeground', tokens.mutedForeground),
          ('chromeForeground', tokens.chromeForeground),
          ('chromeMutedForeground', tokens.chromeMutedForeground),
        ]) {
          for (final surface in [tokens.background, tokens.card]) {
            expect(
              contrastRatio(text, surface),
              greaterThanOrEqualTo(minimum),
              reason: '$name on $surface',
            );
          }
        }
        expect(
          contrastRatio(tokens.primaryForeground, tokens.primary),
          greaterThanOrEqualTo(minimum),
          reason: 'a filled button',
        );
        expect(
          contrastRatio(tokens.outline, tokens.background),
          greaterThanOrEqualTo(3),
          reason: 'outline',
        );
      });
    });
  }

  test('the theme keeps other extensions and takes the palette', () {
    final base = QuarkTheme.from(
      QuarkTokens.light,
      Brightness.light,
    ).copyWith(extensions: [QuarkTokens.light, QuarkReaderPalettes.standard]);
    final dark = QuarkReaderPalettes.standard.dark.themeOver(base);
    expect(dark.brightness, Brightness.dark);
    expect(dark.extension<QuarkTokens>()!.background, const Color(0xFF1E1E1F));
    expect(dark.extension<QuarkReaderPalettes>(), QuarkReaderPalettes.standard);
    expect(
      dark.extension<QuarkReaderHighlightColors>()?.highlights,
      QuarkReaderPalettes.standard.dark.highlights,
    );
    expect(
      dark.textSelectionTheme.selectionColor,
      QuarkReaderPalettes.standard.dark.selection,
    );
  });

  test('every readable custom palette derives readable highlight colors', () {
    for (final pageChoice in QuarkReaderPalette.customPageChoices) {
      for (final textChoice in QuarkReaderPalette.customTextChoices) {
        if (contrastRatio(textChoice.color, pageChoice.color) < minimum) {
          continue;
        }
        final custom = QuarkReaderPalette.custom(
          page: pageChoice.color,
          text: textChoice.color,
        );
        expect(custom.highlights, hasLength(BookHighlightColor.values.length));
        for (final color in BookHighlightColor.values) {
          final marked = Color.alphaBlend(
            custom.highlightFor(color),
            custom.page,
          );
          expect(
            contrastRatio(custom.text, marked),
            greaterThanOrEqualTo(minimum),
            reason:
                '${textChoice.name} on ${pageChoice.name} with ${color.name}',
          );
        }
        for (final (label, tint) in [
          ('sentence', custom.readAloudSentenceColor),
          ('word', custom.readAloudWordColor),
        ]) {
          final marked = Color.alphaBlend(tint, custom.page);
          expect(
            contrastRatio(custom.text, marked),
            greaterThanOrEqualTo(minimum),
            reason:
                '${textChoice.name} on ${pageChoice.name} read aloud $label',
          );
        }
      }
    }
  });

  test('a custom palette picks the link that reads on its page', () {
    final light = QuarkReaderPalette.custom(
      page: const Color(0xFFFFFFF0),
      text: const Color(0xFF000000),
    );
    final dark = QuarkReaderPalette.custom(
      page: const Color(0xFF101010),
      text: const Color(0xFFFFFFFF),
    );
    expect(light.isDark, isFalse);
    expect(dark.isDark, isTrue);
    expect(
      contrastRatio(light.link, light.page),
      greaterThanOrEqualTo(minimum),
    );
    expect(contrastRatio(dark.link, dark.page), greaterThanOrEqualTo(minimum));
  });

  test('withPalette replaces the one with the same id', () {
    final red = QuarkReaderPalettes.standard.sepia.copyWith(
      page: const Color(0xFFFFEEEE),
    );
    final edited = QuarkReaderPalettes.standard.withPalette(red);
    expect(edited.sepia, red);
    expect(edited.byId('sepia'), red);
    expect(edited.paper, QuarkReaderPalettes.standard.paper);
  });
}
