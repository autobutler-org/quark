import 'package:flutter/foundation.dart';

/// A band of hue the photo editor shifts on its own (#4537), centered at
/// [hue] degrees: red 0°, orange 30°, yellow 60°, green 120°, aqua 180°,
/// blue 240°, purple 270° and magenta 300°, as
/// `docs/architecture/photo-edits.md` writes them.
///
/// [jsonKey] is the field the Quark's `photoadjustutil.HSL` reads it from.
enum PhotoColorBand {
  /// Reds, centered at 0°.
  red('red', 'Red', 0),

  /// Oranges and skin tones, centered at 30°.
  orange('orange', 'Orange', 30),

  /// Yellows, centered at 60°.
  yellow('yellow', 'Yellow', 60),

  /// Greens, centered at 120°.
  green('green', 'Green', 120),

  /// Cyans, centered at 180°.
  aqua('aqua', 'Aqua', 180),

  /// Blues, centered at 240°.
  blue('blue', 'Blue', 240),

  /// Violets, centered at 270°.
  purple('purple', 'Purple', 270),

  /// Magentas and pinks, centered at 300°.
  magenta('magenta', 'Magenta', 300);

  const PhotoColorBand(this.jsonKey, this.label, this.hue);

  /// The field's name in the request the Quark renders from.
  final String jsonKey;

  /// The band's name as the editor shows it.
  final String label;

  /// The hue, in degrees, the band is centered at.
  final double hue;
}

/// The shift of one [PhotoColorBand]: its [hue], [saturation] and
/// [luminance], each from -1 to 1, 0 changing nothing.
///
/// ```dart
/// const PhotoHsl(saturation: -1); // the band turned gray
/// ```
@immutable
class PhotoHsl {
  /// Creates a shift; the defaults change nothing.
  const PhotoHsl({this.hue = 0, this.saturation = 0, this.luminance = 0});

  /// Reads a shift as [toJson] writes it, or null when [json] is not a map.
  /// A field that is missing or not a number is 0, and each is held to -1
  /// to 1.
  static PhotoHsl? fromJson(Object? json) {
    if (json is! Map) return null;
    double read(String key) {
      final v = json[key];
      return v is num ? v.toDouble().clamp(-1.0, 1.0) : 0;
    }

    return PhotoHsl(
      hue: read('hue'),
      saturation: read('saturation'),
      luminance: read('luminance'),
    );
  }

  /// Turns the band's colors toward the next band's hue above 0, the one
  /// before below, by up to 30°.
  final double hue;

  /// Scales the band's saturation by 1 + [saturation]; -1 turns it gray.
  final double saturation;

  /// Moves the band's lightness up to halfway to white above 0, or to black
  /// below.
  final double luminance;

  /// Whether the shift changes nothing.
  bool get isIdentity => hue == 0 && saturation == 0 && luminance == 0;

  /// A copy with the values given replaced, each held to -1 to 1.
  PhotoHsl copyWith({double? hue, double? saturation, double? luminance}) =>
      PhotoHsl(
        hue: (hue ?? this.hue).clamp(-1.0, 1.0),
        saturation: (saturation ?? this.saturation).clamp(-1.0, 1.0),
        luminance: (luminance ?? this.luminance).clamp(-1.0, 1.0),
      );

  /// The shift as the Quark reads it.
  Map<String, double> toJson() => {
    'hue': hue,
    'saturation': saturation,
    'luminance': luminance,
  };

  @override
  bool operator ==(Object other) =>
      other is PhotoHsl &&
      other.hue == hue &&
      other.saturation == saturation &&
      other.luminance == luminance;

  @override
  int get hashCode => Object.hash(hue, saturation, luminance);

  @override
  String toString() => 'PhotoHsl($hue, $saturation, $luminance)';
}
