import 'package:flutter/foundation.dart';

/// Non-destructive development instructions for a camera RAW photo (#4208).
///
/// The original RAW file is never modified: Quark stores this small recipe
/// beside it and applies it on demand to draw previews and full-size JPEG
/// copies.
@immutable
class RawDevelopRecipe {
  /// Creates a RAW development recipe. Every field defaults to neutral
  /// (as-shot).
  const RawDevelopRecipe({
    this.exposure = 0,
    this.warmth = 0,
    this.tint = 0,
    this.highlights = 0,
    this.whiteBalance = '',
  });

  /// Least brightness adjustment in EV stops.
  static const double minExposure = -2.0;

  /// Greatest brightness adjustment in EV stops.
  static const double maxExposure = 2.0;

  /// Least warmth adjustment (cool / bluer).
  static const double minWarmth = -1.0;

  /// Greatest warmth adjustment (warm / amber).
  static const double maxWarmth = 1.0;

  /// Least tint adjustment (green).
  static const double minTint = -1.0;

  /// Greatest tint adjustment (magenta).
  static const double maxTint = 1.0;

  /// Least highlight recovery strength.
  static const double minHighlights = 0.0;

  /// Greatest highlight recovery strength.
  static const double maxHighlights = 1.0;

  /// Brightness adjustment in EV stops, from [minExposure] to [maxExposure].
  final double exposure;

  /// White balance warmth from [minWarmth] (cool) to [maxWarmth] (warm).
  final double warmth;

  /// White balance tint from [minTint] (green) to [maxTint] (magenta).
  final double tint;

  /// Highlight recovery strength from [minHighlights] to [maxHighlights].
  final double highlights;

  /// Optional camera white balance preset (`""` or `"as_shot"` for as-shot).
  final String whiteBalance;

  /// Whether every field leaves the camera's as-shot look unchanged.
  bool get isIdentity =>
      exposure == 0 &&
      warmth == 0 &&
      tint == 0 &&
      highlights == 0 &&
      (whiteBalance.isEmpty || whiteBalance == 'as_shot');

  /// Returns a copy with the named fields replaced.
  RawDevelopRecipe copyWith({
    double? exposure,
    double? warmth,
    double? tint,
    double? highlights,
    String? whiteBalance,
  }) => RawDevelopRecipe(
    exposure: exposure ?? this.exposure,
    warmth: warmth ?? this.warmth,
    tint: tint ?? this.tint,
    highlights: highlights ?? this.highlights,
    whiteBalance: whiteBalance ?? this.whiteBalance,
  );

  /// Formats [exposure] for the Brightness slider readout (e.g. `0`, `+0.5`, `-1.2`).
  static String formatBrightness(double exposure) {
    final snapped = (exposure * 20).round() / 20;
    if (snapped == 0) return '0';
    final text = snapped
        .abs()
        .toStringAsFixed(2)
        .replaceFirst(RegExp(r'\.?0+$'), '');
    return snapped > 0 ? '+$text' : '-$text';
  }

  /// Formats [warmth] for the Warmth slider readout (e.g. `0`, `+35`, `-40`).
  static String formatWarmth(double warmth) {
    final pct = (warmth * 100).round();
    if (pct == 0) return '0';
    return pct > 0 ? '+$pct' : '$pct';
  }

  /// Formats [highlights] for the Bring back bright areas readout (e.g. `0%`, `60%`).
  static String formatHighlights(double highlights) =>
      '${(highlights * 100).round()}%';

  /// Serializes the recipe as JSON matching `RawDevelopRecipe` in Go.
  Map<String, Object> toJson() {
    final wb = whiteBalance == 'as_shot' ? '' : whiteBalance;
    return {
      if (exposure != 0) 'exposure': exposure,
      if (warmth != 0) 'warmth': warmth,
      if (tint != 0) 'tint': tint,
      if (highlights != 0) 'highlights': highlights,
      if (wb.isNotEmpty) 'whiteBalance': wb,
    };
  }

  /// Parses a recipe from JSON returned by the Quark, clamping numeric fields
  /// to their valid bounds.
  factory RawDevelopRecipe.fromJson(Map<String, dynamic> json) {
    double readNum(String key, double min, double max) {
      final raw = json[key];
      if (raw is! num) return 0;
      final value = raw.toDouble();
      if (value.isNaN || value.isInfinite) return 0;
      return value.clamp(min, max);
    }

    final wbRaw = json['whiteBalance'];
    final wb = wbRaw is String && wbRaw != 'as_shot' ? wbRaw : '';
    return RawDevelopRecipe(
      exposure: readNum('exposure', minExposure, maxExposure),
      warmth: readNum('warmth', minWarmth, maxWarmth),
      tint: readNum('tint', minTint, maxTint),
      highlights: readNum('highlights', minHighlights, maxHighlights),
      whiteBalance: wb,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is RawDevelopRecipe &&
      other.exposure == exposure &&
      other.warmth == warmth &&
      other.tint == tint &&
      other.highlights == highlights &&
      (other.whiteBalance == 'as_shot' ? '' : other.whiteBalance) ==
          (whiteBalance == 'as_shot' ? '' : whiteBalance);

  @override
  int get hashCode => Object.hash(
    exposure,
    warmth,
    tint,
    highlights,
    whiteBalance == 'as_shot' ? '' : whiteBalance,
  );

  @override
  String toString() => 'RawDevelopRecipe(${toJson()})';
}
