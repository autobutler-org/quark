import 'package:flutter/foundation.dart';

import 'photo_color_bands.dart';
import 'photo_tone_channels.dart';

/// A panel of the photo editor: the [PhotoAdjustment] sliders of light,
/// color, detail or effects, the levels or curves of a [PhotoChannel], or the
/// hue, saturation and luminance of a [PhotoColorBand].
enum PhotoAdjustmentGroup {
  /// Brightness and contrast.
  light('Light'),

  /// Hue and saturation.
  color('Color'),

  /// Each channel's black point, white point and gamma (#4536).
  levels('Levels'),

  /// Each channel's curve (#4536).
  curves('Curves'),

  /// Each color band's hue, saturation and luminance (#4537).
  hsl('Color by hue'),

  /// Clarity, sharpening and noise reduction (#4538).
  detail('Detail'),

  /// Vignette and grain (#4538).
  effects('Effects');

  const PhotoAdjustmentGroup(this.label);

  /// The panel's heading.
  final String label;
}

/// One light, color, detail or effects slider (#4204, #4538), from [min] to
/// 1, 0 changing nothing: from -1 for a slider with two directions, and from
/// 0 for an amount with no opposite. A slider that shapes another one, such
/// as the sharpening radius, changes nothing while that amount is 0.
///
/// [jsonKey] is the field the Quark's `Adjustments` reads it from. What each
/// one does is written in `docs/architecture/photo-edits.md`.
enum PhotoAdjustment {
  /// Brightens or recovers the bright tones.
  highlights('highlights', 'Highlights', PhotoAdjustmentGroup.light),

  /// Lifts or deepens the dark tones.
  shadows('shadows', 'Shadows', PhotoAdjustmentGroup.light),

  /// Moves the white end of the tones.
  whites('whites', 'Whites', PhotoAdjustmentGroup.light),

  /// Moves the black end of the tones.
  blacks('blacks', 'Blacks', PhotoAdjustmentGroup.light),

  /// Brightens parts with dark surroundings and holds back parts with bright
  /// ones.
  localContrast('localContrast', 'Local contrast', PhotoAdjustmentGroup.light),

  /// Raises the saturation of muted colors more than of vivid ones.
  vibrance('vibrance', 'Vibrance', PhotoAdjustmentGroup.color),

  /// Shifts colors toward magenta, or toward green below 0.
  tint('tint', 'Tint', PhotoAdjustmentGroup.color),

  /// Raises the contrast of middle tones against their surroundings, or
  /// softens it below 0.
  clarity('clarity', 'Clarity', PhotoAdjustmentGroup.detail),

  /// How strongly the photo is sharpened.
  sharpenAmount(
    'sharpenAmount',
    'Sharpening',
    PhotoAdjustmentGroup.detail,
    min: 0,
  ),

  /// How wide the edges sharpening finds are.
  sharpenRadius(
    'sharpenRadius',
    'Sharpening radius',
    PhotoAdjustmentGroup.detail,
  ),

  /// How faint a detail sharpening leaves alone.
  sharpenThreshold(
    'sharpenThreshold',
    'Sharpening threshold',
    PhotoAdjustmentGroup.detail,
    min: 0,
  ),

  /// Smooths grainy noise in the brightness, keeping edges.
  noiseLuminance(
    'noiseLuminance',
    'Luminance noise',
    PhotoAdjustmentGroup.detail,
    min: 0,
  ),

  /// Smooths blotches of colored noise.
  noiseColor('noiseColor', 'Color noise', PhotoAdjustmentGroup.detail, min: 0),

  /// Darkens the edges of the photo, or lightens them above 0.
  vignetteAmount('vignetteAmount', 'Vignette', PhotoAdjustmentGroup.effects),

  /// Moves where the vignette starts, outward above 0.
  vignetteMidpoint(
    'vignetteMidpoint',
    'Vignette midpoint',
    PhotoAdjustmentGroup.effects,
  ),

  /// Turns the vignette toward a circle, or toward a rectangle below 0.
  vignetteRoundness(
    'vignetteRoundness',
    'Vignette roundness',
    PhotoAdjustmentGroup.effects,
  ),

  /// Softens the vignette's edge, or hardens it below 0.
  vignetteFeather(
    'vignetteFeather',
    'Vignette feather',
    PhotoAdjustmentGroup.effects,
  ),

  /// How much film grain is added.
  grainAmount('grainAmount', 'Grain', PhotoAdjustmentGroup.effects, min: 0),

  /// Makes the grain coarser, or finer below 0.
  grainSize('grainSize', 'Grain size', PhotoAdjustmentGroup.effects);

  const PhotoAdjustment(this.jsonKey, this.label, this.group, {this.min = -1});

  /// The field's name in the request the Quark renders from.
  final String jsonKey;

  /// The slider's label.
  final String label;

  /// The panel the slider sits in.
  final PhotoAdjustmentGroup group;

  /// The slider's least value: -1, or 0 for an amount with no opposite.
  final double min;

  /// [value] as it reads beside the slider and in the editor's history:
  /// "+30" or "-5", or "30" for an amount with no opposite.
  String format(double value) {
    final shown = (value * 100).round();
    return shown > 0 && min < 0 ? '+$shown' : '$shown';
  }
}

/// The adjustments of one edit: a value from its [PhotoAdjustment.min] to 1
/// for each [PhotoAdjustment], 0 when the person has not moved it, and a
/// [PhotoLevel] and a [PhotoCurve] for each [PhotoChannel], and a [PhotoHsl]
/// for each [PhotoColorBand], the identity when the person has not set one.
///
/// ```dart
/// final lifted = const PhotoAdjustments().withValue(
///   PhotoAdjustment.shadows,
///   0.4,
/// );
/// service.save(lifted.toJson());
/// ```
@immutable
class PhotoAdjustments {
  /// Adjustments that change nothing.
  const PhotoAdjustments()
    : _values = const {},
      _levels = const {},
      _curves = const {},
      _hsl = const {};

  const PhotoAdjustments._(this._values, this._levels, this._curves, this._hsl);

  /// Reads the adjustments the Quark sends, as [toJson] writes them. A field
  /// that is missing or not a number is 0, and a value is held to its
  /// slider's range. A
  /// level or a curve the Quark would not take is left out, and a band's
  /// value is held to -1 to 1.
  factory PhotoAdjustments.fromJson(Map<String, dynamic> json) {
    var adjustments = const PhotoAdjustments();
    for (final adjustment in PhotoAdjustment.values) {
      final value = json[adjustment.jsonKey];
      if (value is num) {
        adjustments = adjustments.withValue(adjustment, value.toDouble());
      }
    }
    final levels = json['levels'], curves = json['curves'];
    for (final channel in PhotoChannel.values) {
      final level = levels is Map
          ? PhotoLevel.fromJson(levels[channel.jsonKey])
          : null;
      if (level != null) adjustments = adjustments.withLevel(channel, level);
      final curve = curves is Map
          ? PhotoCurve.fromJson(curves[channel.jsonKey])
          : null;
      if (curve != null) adjustments = adjustments.withCurve(channel, curve);
    }
    final hsl = json['hsl'];
    if (hsl is Map) {
      for (final band in PhotoColorBand.values) {
        final shift = PhotoHsl.fromJson(hsl[band.jsonKey]);
        if (shift != null) adjustments = adjustments.withHsl(band, shift);
      }
    }
    return adjustments;
  }

  /// The values set, each non-zero.
  final Map<PhotoAdjustment, double> _values;

  /// The levels set, none the identity.
  final Map<PhotoChannel, PhotoLevel> _levels;

  /// The curves set, none [PhotoCurve.identity].
  final Map<PhotoChannel, PhotoCurve> _curves;

  /// The color bands set, none the identity.
  final Map<PhotoColorBand, PhotoHsl> _hsl;

  /// The value of [adjustment], 0 when it is not set.
  double operator [](PhotoAdjustment adjustment) => _values[adjustment] ?? 0;

  /// The level of [channel], the identity when it is not set.
  PhotoLevel level(PhotoChannel channel) =>
      _levels[channel] ?? const PhotoLevel();

  /// The curve of [channel], the identity when it is not set.
  PhotoCurve curve(PhotoChannel channel) =>
      _curves[channel] ?? PhotoCurve.identity;

  /// The shift of [band], the identity when it is not set.
  PhotoHsl hsl(PhotoColorBand band) => _hsl[band] ?? const PhotoHsl();

  /// A copy with [adjustment] at [value], held to [PhotoAdjustment.min] to 1.
  PhotoAdjustments withValue(PhotoAdjustment adjustment, double value) {
    final clamped = value.clamp(adjustment.min, 1.0);
    return PhotoAdjustments._(
      _with(_values, adjustment, clamped == 0 ? null : clamped),
      _levels,
      _curves,
      _hsl,
    );
  }

  /// A copy with [channel]'s level at [level].
  PhotoAdjustments withLevel(PhotoChannel channel, PhotoLevel level) =>
      PhotoAdjustments._(
        _values,
        _with(_levels, channel, level.isIdentity ? null : level),
        _curves,
        _hsl,
      );

  /// A copy with [channel]'s curve at [curve].
  PhotoAdjustments withCurve(PhotoChannel channel, PhotoCurve curve) =>
      PhotoAdjustments._(
        _values,
        _levels,
        _with(_curves, channel, curve == PhotoCurve.identity ? null : curve),
        _hsl,
      );

  /// A copy with [band]'s shift at [hsl].
  PhotoAdjustments withHsl(PhotoColorBand band, PhotoHsl hsl) =>
      PhotoAdjustments._(
        _values,
        _levels,
        _curves,
        _with(_hsl, band, hsl.isIdentity ? null : hsl),
      );

  /// [map] with [key] at [value], or without it when [value] is null.
  static Map<K, V> _with<K, V>(Map<K, V> map, K key, V? value) {
    final copy = Map.of(map);
    if (value == null) {
      copy.remove(key);
    } else {
      copy[key] = value;
    }
    return Map.unmodifiable(copy);
  }

  /// Whether no adjustment is set, so the photo is unchanged.
  bool get isIdentity =>
      _values.isEmpty &&
      _levels.isEmpty &&
      _curves.values.every((c) => c.isIdentity) &&
      _hsl.isEmpty;

  /// The adjustments as the Quark reads them: every slider, `levels` and
  /// `curves` holding the channels set, when any is, and `hsl` holding the
  /// color bands set, when any is.
  Map<String, Object> toJson() {
    final curves = {
      for (final MapEntry(:key, :value) in _curves.entries)
        if (!value.isIdentity) key.jsonKey: value.toJson(),
    };
    return {
      for (final adjustment in PhotoAdjustment.values)
        adjustment.jsonKey: this[adjustment],
      if (_levels.isNotEmpty)
        'levels': {
          for (final MapEntry(:key, :value) in _levels.entries)
            key.jsonKey: value.toJson(),
        },
      if (curves.isNotEmpty) 'curves': curves,
      if (_hsl.isNotEmpty)
        'hsl': {
          for (final MapEntry(:key, :value) in _hsl.entries)
            key.jsonKey: value.toJson(),
        },
    };
  }

  @override
  bool operator ==(Object other) =>
      other is PhotoAdjustments &&
      PhotoAdjustment.values.every((a) => this[a] == other[a]) &&
      PhotoChannel.values.every(
        (c) => level(c) == other.level(c) && curve(c) == other.curve(c),
      ) &&
      PhotoColorBand.values.every((b) => hsl(b) == other.hsl(b));

  @override
  int get hashCode => Object.hash(
    Object.hashAll(PhotoAdjustment.values.map((a) => this[a])),
    Object.hashAll(PhotoChannel.values.map(level)),
    Object.hashAll(PhotoChannel.values.map(curve)),
    Object.hashAll(PhotoColorBand.values.map(hsl)),
  );

  @override
  String toString() => 'PhotoAdjustments($_values, $_levels, $_curves, $_hsl)';
}
