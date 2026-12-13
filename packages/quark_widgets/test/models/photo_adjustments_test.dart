import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

void main() {
  test('starts at zero and reads every field the Quark expects', () {
    const none = PhotoAdjustments();
    expect(none.isIdentity, isTrue);
    expect(none.toJson(), {
      'highlights': 0.0,
      'shadows': 0.0,
      'whites': 0.0,
      'blacks': 0.0,
      'localContrast': 0.0,
      'vibrance': 0.0,
      'tint': 0.0,
      'clarity': 0.0,
      'sharpenAmount': 0.0,
      'sharpenRadius': 0.0,
      'sharpenThreshold': 0.0,
      'noiseLuminance': 0.0,
      'noiseColor': 0.0,
      'vignetteAmount': 0.0,
      'vignetteMidpoint': 0.0,
      'vignetteRoundness': 0.0,
      'vignetteFeather': 0.0,
      'grainAmount': 0.0,
      'grainSize': 0.0,
    });
  });

  test('an amount with no opposite runs from 0, the rest from -1', () {
    const amounts = {
      PhotoAdjustment.sharpenAmount,
      PhotoAdjustment.sharpenThreshold,
      PhotoAdjustment.noiseLuminance,
      PhotoAdjustment.noiseColor,
      PhotoAdjustment.grainAmount,
    };
    for (final adjustment in PhotoAdjustment.values) {
      final low = const PhotoAdjustments().withValue(adjustment, -3);
      expect(
        low[adjustment],
        amounts.contains(adjustment) ? 0 : -1,
        reason: adjustment.name,
      );
    }
    expect(PhotoAdjustment.sharpenAmount.format(0.4), '40');
    expect(PhotoAdjustment.clarity.format(0.4), '+40');
    expect(PhotoAdjustment.vignetteAmount.format(-0.25), '-25');

    final read = PhotoAdjustments.fromJson({
      'sharpenAmount': 0.5,
      'noiseColor': -0.5,
      'grainSize': -2,
      'vignetteFeather': 0.3,
    });
    expect(read[PhotoAdjustment.sharpenAmount], 0.5);
    expect(read[PhotoAdjustment.noiseColor], 0);
    expect(read[PhotoAdjustment.grainSize], -1);
    expect(read.toJson()['vignetteFeather'], 0.3);
  });

  test('sets, clamps and clears a value', () {
    final lifted = const PhotoAdjustments()
        .withValue(PhotoAdjustment.shadows, 0.4)
        .withValue(PhotoAdjustment.tint, -3);
    expect(lifted[PhotoAdjustment.shadows], 0.4);
    expect(lifted[PhotoAdjustment.tint], -1);
    expect(lifted.isIdentity, isFalse);
    expect(lifted.toJson()['tint'], -1);

    final cleared = lifted
        .withValue(PhotoAdjustment.shadows, 0)
        .withValue(PhotoAdjustment.tint, 0);
    expect(cleared.isIdentity, isTrue);
    expect(cleared, const PhotoAdjustments());
    expect(cleared.hashCode, const PhotoAdjustments().hashCode);
  });

  test('carries levels and curves, only the channels set', () {
    const level = PhotoLevel(black: 0.1, white: 0.9, gamma: 1.5);
    final curve = PhotoCurve.identity.withPoint(const Offset(0.5, 0.6));
    final set = const PhotoAdjustments()
        .withLevel(PhotoChannel.red, level)
        .withCurve(PhotoChannel.rgb, curve);
    expect(set.isIdentity, isFalse);
    expect(set.level(PhotoChannel.red), level);
    expect(set.level(PhotoChannel.blue), const PhotoLevel());
    expect(set.curve(PhotoChannel.rgb), curve);
    expect(set.curve(PhotoChannel.green), PhotoCurve.identity);

    final json = set.toJson();
    expect(json['levels'], {
      'red': {'black': 0.1, 'white': 0.9, 'gamma': 1.5},
    });
    expect(json['curves'], {
      'rgb': [
        {'x': 0.0, 'y': 0.0},
        {'x': 0.5, 'y': 0.6},
        {'x': 1.0, 'y': 1.0},
      ],
    });
    expect(PhotoAdjustments.fromJson(json), set);
    expect(PhotoAdjustments.fromJson(json).hashCode, set.hashCode);

    final back = set
        .withLevel(PhotoChannel.red, const PhotoLevel())
        .withCurve(PhotoChannel.rgb, PhotoCurve.identity);
    expect(back, const PhotoAdjustments());
    expect(back.isIdentity, isTrue);
    expect(back.toJson().containsKey('levels'), isFalse);
  });

  test('keeps diagonal anchor points while treating them as identity', () {
    final anchor = PhotoCurve.identity.withPoint(const Offset(0.5, 0.5));
    final withAnchor = const PhotoAdjustments().withCurve(
      PhotoChannel.rgb,
      anchor,
    );
    expect(withAnchor.curve(PhotoChannel.rgb), anchor);
    expect(withAnchor.curve(PhotoChannel.rgb).points, hasLength(3));
    expect(withAnchor.isIdentity, isTrue);
    expect(withAnchor.toJson().containsKey('curves'), isFalse);

    final lifted = PhotoCurve.identity.withPoint(const Offset(0.5, 0.7));
    final mixed = withAnchor.withCurve(PhotoChannel.red, lifted);
    expect(mixed.isIdentity, isFalse);
    expect(mixed.curve(PhotoChannel.rgb), anchor);
    expect((mixed.toJson()['curves']! as Map).keys, ['red']);
  });

  test('sets, writes and reads a color band', () {
    const shift = PhotoHsl(hue: 0.2, saturation: -0.5, luminance: 1);
    final set = const PhotoAdjustments().withHsl(PhotoColorBand.aqua, shift);
    expect(set.isIdentity, isFalse);
    expect(set.hsl(PhotoColorBand.aqua), shift);
    expect(set.hsl(PhotoColorBand.red), const PhotoHsl());

    final json = set.toJson();
    expect(json['hsl'], {
      'aqua': {'hue': 0.2, 'saturation': -0.5, 'luminance': 1.0},
    });
    expect(PhotoAdjustments.fromJson(json), set);
    expect(PhotoAdjustments.fromJson(json).hashCode, set.hashCode);

    final back = set.withHsl(PhotoColorBand.aqua, const PhotoHsl());
    expect(back, const PhotoAdjustments());
    expect(back.toJson().containsKey('hsl'), isFalse);
  });

  test('holds a color band read from json to -1 to 1', () {
    final read = PhotoAdjustments.fromJson({
      'hsl': {
        'blue': {'hue': 3, 'saturation': 'x', 'luminance': -2},
        'teal': {'hue': 1},
      },
    });
    expect(
      read.hsl(PhotoColorBand.blue),
      const PhotoHsl(hue: 1, luminance: -1),
    );
    expect(
      const PhotoHsl().copyWith(saturation: 5),
      const PhotoHsl(saturation: 1),
    );
  });
}
