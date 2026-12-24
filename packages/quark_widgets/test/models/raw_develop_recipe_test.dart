import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

void main() {
  test('defaults to identity and serializes only non-zero fields', () {
    const empty = RawDevelopRecipe();
    expect(empty.isIdentity, isTrue);
    expect(empty.toJson(), isEmpty);

    const asShot = RawDevelopRecipe(whiteBalance: 'as_shot');
    expect(asShot.isIdentity, isTrue);
    expect(asShot, equals(empty));
    expect(asShot.toJson(), isEmpty);
  });

  test('round-trips JSON and clamps out-of-range values', () {
    const recipe = RawDevelopRecipe(
      exposure: 1.25,
      warmth: -0.4,
      tint: 0.2,
      highlights: 0.75,
      whiteBalance: 'cloudy',
    );
    expect(recipe.isIdentity, isFalse);
    final decoded = RawDevelopRecipe.fromJson(recipe.toJson());
    expect(decoded, equals(recipe));

    final clamped = RawDevelopRecipe.fromJson({
      'exposure': 99,
      'warmth': -5,
      'tint': double.nan,
      'highlights': 2.5,
      'whiteBalance': 'as_shot',
    });
    expect(clamped.exposure, RawDevelopRecipe.maxExposure);
    expect(clamped.warmth, RawDevelopRecipe.minWarmth);
    expect(clamped.tint, 0);
    expect(clamped.highlights, RawDevelopRecipe.maxHighlights);
    expect(clamped.whiteBalance, '');
  });

  test('formats plain-language readouts cleanly', () {
    expect(RawDevelopRecipe.formatBrightness(0), '0');
    expect(RawDevelopRecipe.formatBrightness(0.5), '+0.5');
    expect(RawDevelopRecipe.formatBrightness(-1.25), '-1.25');
    expect(RawDevelopRecipe.formatWarmth(0), '0');
    expect(RawDevelopRecipe.formatWarmth(0.35), '+35');
    expect(RawDevelopRecipe.formatWarmth(-0.4), '-40');
    expect(RawDevelopRecipe.formatHighlights(0), '0%');
    expect(RawDevelopRecipe.formatHighlights(0.65), '65%');
  });
}
