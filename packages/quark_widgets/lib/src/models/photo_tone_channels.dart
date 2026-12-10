// cspell:ignore PCHIP interpolant Fritsch Butland Pchip

import 'dart:ui' show Offset;

import 'package:flutter/foundation.dart';

/// The channel a levels or curves setting applies to (#4536): the three
/// together, or red, green or blue on its own.
///
/// [jsonKey] is the field the Quark's `photoadjustutil.Levels` and `Curves`
/// read it from.
enum PhotoChannel {
  /// Red, green and blue together.
  rgb('rgb', 'RGB'),

  /// Red only.
  red('red', 'Red'),

  /// Green only.
  green('green', 'Green'),

  /// Blue only.
  blue('blue', 'Blue');

  const PhotoChannel(this.jsonKey, this.label);

  /// The field's name in the request the Quark renders from.
  final String jsonKey;

  /// The channel's name as the editor shows it.
  final String label;
}

/// A channel's levels: the value that becomes black, the one that becomes
/// white, and the gamma between them. A value v becomes
/// `((v - black) / (white - black)) ^ (1 / gamma)`, held to 0 to 1, as
/// `docs/architecture/photo-edits.md` writes it.
///
/// ```dart
/// const PhotoLevel(black: 0.1, white: 0.9, gamma: 1.2);
/// ```
@immutable
class PhotoLevel {
  /// Creates a level; the defaults change nothing.
  const PhotoLevel({this.black = 0, this.white = 1, this.gamma = 1});

  /// Reads a level as [toJson] writes it, or null when [json] is not one the
  /// Quark would take.
  static PhotoLevel? fromJson(Object? json) {
    if (json is! Map) return null;
    final black = json['black'], white = json['white'], gamma = json['gamma'];
    if (black is! num || white is! num || gamma is! num) return null;
    final level = PhotoLevel(
      black: black.toDouble(),
      white: white.toDouble(),
      gamma: gamma.toDouble(),
    );
    return level.isValid ? level : null;
  }

  /// The smallest gamma, the Quark's `MinGamma`.
  static const minGamma = 0.1;

  /// The largest gamma, the Quark's `MaxGamma`.
  static const maxGamma = 10.0;

  /// The value that becomes black, from 0 to just below [white].
  final double black;

  /// The value that becomes white, up to 1.
  final double white;

  /// Above 1 brightens the middle tones, below darkens them.
  final double gamma;

  /// Whether the level changes nothing.
  bool get isIdentity => black == 0 && white == 1 && gamma == 1;

  /// Whether the Quark would take the level.
  bool get isValid =>
      black >= 0 &&
      white <= 1 &&
      black < white &&
      gamma >= minGamma &&
      gamma <= maxGamma;

  /// A copy with the values given replaced.
  PhotoLevel copyWith({double? black, double? white, double? gamma}) =>
      PhotoLevel(
        black: black ?? this.black,
        white: white ?? this.white,
        gamma: gamma ?? this.gamma,
      );

  /// The level as the Quark reads it.
  Map<String, double> toJson() => {
    'black': black,
    'white': white,
    'gamma': gamma,
  };

  @override
  bool operator ==(Object other) =>
      other is PhotoLevel &&
      other.black == black &&
      other.white == white &&
      other.gamma == gamma;

  @override
  int get hashCode => Object.hash(black, white, gamma);

  @override
  String toString() => 'PhotoLevel($black, $white, $gamma)';
}

/// A channel's curve: the points a person placed, each an [Offset] from 0
/// to 1 whose `dx` becomes `dy`, and the monotone cubic through them.
///
/// The curve is PCHIP, the monotone piecewise cubic Hermite interpolant of
/// Fritsch and Butland as SciPy's `PchipInterpolator` computes it, flat past
/// its first and last points: the formula the Quark renders with, so the
/// line the editor draws is the one the photo goes through.
///
/// ```dart
/// final lifted = PhotoCurve.identity.withPoint(const Offset(0.5, 0.6));
/// lifted.at(0.5); // 0.6
/// ```
@immutable
class PhotoCurve {
  /// A curve through [points], which have x strictly rising.
  PhotoCurve(List<Offset> points) : points = List.unmodifiable(points);

  const PhotoCurve._(this.points);

  /// The straight line from black to white, which changes nothing.
  static const identity = PhotoCurve._([Offset.zero, Offset(1, 1)]);

  /// The most points a curve can have, the Quark's `MaxCurvePoints`.
  static const maxPoints = 16;

  /// How close two points can come in x.
  static const minGap = 0.01;

  /// Reads a curve as [toJson] writes it, or null when [json] is not one the
  /// Quark would take.
  static PhotoCurve? fromJson(Object? json) {
    if (json is! List || json.length < 2 || json.length > maxPoints) {
      return null;
    }
    final points = <Offset>[];
    for (final p in json) {
      if (p is! Map) return null;
      final x = p['x'], y = p['y'];
      if (x is! num || y is! num) return null;
      if (x < 0 || x > 1 || y < 0 || y > 1) return null;
      if (points.isNotEmpty && x <= points.last.dx) return null;
      points.add(Offset(x.toDouble(), y.toDouble()));
    }
    return PhotoCurve(points);
  }

  /// The points, x strictly rising.
  final List<Offset> points;

  /// Whether the curve changes nothing: it runs from 0 to 1 and every point
  /// is on the diagonal.
  bool get isIdentity =>
      points.first.dx == 0 &&
      points.last.dx == 1 &&
      points.every((p) => p.dx == p.dy);

  /// A copy with [point] added where its x falls, or this curve when it is
  /// full or [point] is within [minGap] of a point's x.
  PhotoCurve withPoint(Offset point) {
    if (points.length >= maxPoints) return this;
    final p = Offset(point.dx.clamp(0.0, 1.0), point.dy.clamp(0.0, 1.0));
    if (points.any((q) => (q.dx - p.dx).abs() < minGap)) return this;
    final i = points.indexWhere((q) => q.dx > p.dx);
    return PhotoCurve([...points]..insert(i < 0 ? points.length : i, p));
  }

  /// A copy with point [index] moved to [to], held to 0 to 1 and kept
  /// [minGap] inside its neighbors' x.
  PhotoCurve withPointMoved(int index, Offset to) {
    final lo = index == 0 ? 0.0 : points[index - 1].dx + minGap;
    final hi = index == points.length - 1 ? 1.0 : points[index + 1].dx - minGap;
    final x = lo <= hi ? to.dx.clamp(lo, hi) : points[index].dx;
    final moved = [...points];
    moved[index] = Offset(x, to.dy.clamp(0.0, 1.0));
    return PhotoCurve(moved);
  }

  /// A copy without point [index], or this curve when it has two.
  PhotoCurve withoutPoint(int index) =>
      points.length <= 2 ? this : PhotoCurve([...points]..removeAt(index));

  /// The curve at [x], from 0 to 1.
  double at(double x) {
    if (x <= points.first.dx) return points.first.dy;
    if (x >= points.last.dx) return points.last.dy;
    final m = _slopes();
    var k = 0;
    while (x > points[k + 1].dx) {
      k++;
    }
    final h = points[k + 1].dx - points[k].dx;
    final t = (x - points[k].dx) / h;
    final t2 = t * t, t3 = t2 * t;
    final y =
        (2 * t3 - 3 * t2 + 1) * points[k].dy +
        (t3 - 2 * t2 + t) * h * m[k] +
        (-2 * t3 + 3 * t2) * points[k + 1].dy +
        (t3 - t2) * h * m[k + 1];
    return y.clamp(0.0, 1.0);
  }

  /// The slope at each point: 0 where the curve turns, otherwise the
  /// weighted harmonic mean of the slopes either side; at an end the
  /// three-point estimate, held to its line's sign and to three times its
  /// slope. Two points make a straight line.
  List<double> _slopes() {
    final n = points.length;
    final h = [for (var k = 0; k < n - 1; k++) points[k + 1].dx - points[k].dx];
    final d = [
      for (var k = 0; k < n - 1; k++) (points[k + 1].dy - points[k].dy) / h[k],
    ];
    if (n == 2) return [d[0], d[0]];
    final m = List<double>.filled(n, 0);
    for (var k = 1; k < n - 1; k++) {
      if (d[k - 1] == 0 || d[k] == 0 || d[k - 1].sign != d[k].sign) continue;
      final w1 = 2 * h[k] + h[k - 1], w2 = h[k] + 2 * h[k - 1];
      m[k] = (w1 + w2) / (w1 / d[k - 1] + w2 / d[k]);
    }
    m[0] = _endSlope(h[0], h[1], d[0], d[1]);
    m[n - 1] = _endSlope(h[n - 2], h[n - 3], d[n - 2], d[n - 3]);
    return m;
  }

  static double _endSlope(double h0, double h1, double d0, double d1) {
    final s = ((2 * h0 + h1) * d0 - h0 * d1) / (h0 + h1);
    if (s.sign != d0.sign) return 0;
    if (d0.sign != d1.sign && s.abs() > 3 * d0.abs()) return 3 * d0;
    return s;
  }

  /// The curve as the Quark reads it.
  List<Map<String, double>> toJson() => [
    for (final p in points) {'x': p.dx, 'y': p.dy},
  ];

  @override
  bool operator ==(Object other) =>
      other is PhotoCurve && listEquals(other.points, points);

  @override
  int get hashCode => Object.hashAll(points);

  @override
  String toString() => 'PhotoCurve($points)';
}
