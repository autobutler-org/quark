import 'dart:math' as math;
import 'dart:ui' show Offset, Rect;

import 'package:flutter/foundation.dart';

/// What a retouch region does to the pixels inside it (#4207).
enum PhotoRetouchEffect {
  /// Blurs the region.
  blur('Blur'),

  /// Replaces the region with averaged square blocks.
  pixelate('Pixelate'),

  /// Takes the red out of the red-dominant pixels inside an ellipse drawn
  /// around an eye lit by a flash (#4512). It always draws an ellipse and
  /// has no strength.
  redEye('Red eye');

  const PhotoRetouchEffect(this.label);

  /// The effect's name, as a person reads it.
  final String label;

  /// The one shape the effect draws, or null when any shape will do.
  PhotoRetouchShape? get lockedShape =>
      this == redEye ? PhotoRetouchShape.ellipse : null;

  /// Whether the effect reads a region's strength.
  bool get hasStrength => this != redEye;
}

/// How a retouch region's points outline it.
enum PhotoRetouchShape {
  /// The rectangle with two opposite corners at the region's two points.
  rectangle('Rectangle'),

  /// The ellipse filling that rectangle.
  ellipse('Ellipse'),

  /// The closed outline through the region's points, in order.
  freehand('Freehand');

  const PhotoRetouchShape(this.label);

  /// The shape's name, as a person reads it.
  final String label;
}

/// One region a person drew on a photo to blur, pixelate or take the red
/// out of (#4207, #4512), the way
/// the Quark's `photoretouchutil.Region` reads it.
///
/// [points] are fractions of the upright photo's width and height, so a
/// region drawn on the preview lands in the same place on the full photo.
@immutable
class PhotoRetouchRegion {
  /// Creates a region.
  const PhotoRetouchRegion({
    required this.effect,
    required this.shape,
    required this.points,
    this.strength = 0,
  });

  /// Reads a region as [toJson] writes it.
  factory PhotoRetouchRegion.fromJson(Map<String, Object?> json) =>
      PhotoRetouchRegion(
        effect: PhotoRetouchEffect.values.byName(json['effect']! as String),
        shape: PhotoRetouchShape.values.byName(json['shape']! as String),
        points: [
          for (final p in json['points']! as List)
            Offset(
              ((p as Map)['x'] as num).toDouble(),
              (p['y'] as num).toDouble(),
            ),
        ],
        strength: (json['strength'] as num?)?.toDouble() ?? 0,
      );

  /// What the region does.
  final PhotoRetouchEffect effect;

  /// How [points] outline it.
  final PhotoRetouchShape shape;

  /// Two opposite corners for a rectangle or an ellipse, at least three for
  /// a freehand shape, in fractions of the photo.
  final List<Offset> points;

  /// From 0, the floor that keeps what is hidden unreadable, to 1, four
  /// times as strong.
  final double strength;

  /// The most points a freehand region carries, as the Quark accepts.
  static const maxPoints = 2048;

  /// The most regions one edit holds, as the Quark accepts.
  static const maxRegions = 64;

  /// The region's bounding box, in fractions of the photo.
  Rect get bounds => Rect.fromPoints(
    Offset(
      points.map((p) => p.dx).reduce(math.min),
      points.map((p) => p.dy).reduce(math.min),
    ),
    Offset(
      points.map((p) => p.dx).reduce(math.max),
      points.map((p) => p.dy).reduce(math.max),
    ),
  );

  /// Whether the point [p], in fractions of the photo, is inside the region.
  bool contains(Offset p) => _insideTest(shape, points, bounds)(p.dx, p.dy);

  /// The region as the Quark reads it.
  Map<String, Object?> toJson() => {
    'effect': effect.name,
    'shape': shape.name,
    'points': [
      for (final p in points) {'x': p.dx, 'y': p.dy},
    ],
    'strength': strength,
  };

  @override
  bool operator ==(Object other) =>
      other is PhotoRetouchRegion &&
      other.effect == effect &&
      other.shape == shape &&
      other.strength == strength &&
      listEquals(other.points, points);

  @override
  int get hashCode =>
      Object.hash(effect, shape, strength, Object.hashAll(points));
}

/// Applies retouch regions to a photo's pixels with the same math the Quark
/// saves with (`pkg/util/photoretouchutil`), so the preview shows what Save
/// writes: a Gaussian blur made of three box blurs, block averages on a
/// grid from the photo's top-left corner, and a red-eye threshold. The blur
/// and the blocks have a floor set from the photo's size and the region's,
/// and the shared test vectors in
/// `pkg/util/photoretouchutil/testdata/vectors.json` hold the two to the same
/// bytes.
abstract final class PhotoRetouchRenderer {
  static const _minBlurSigma = 0.004;
  static const _maxBlurSigma = 0.03;
  static const _blurRegionDivisor = 8;
  static const _minBlockShare = 0.008;
  static const _maxBlockShare = 0.06;
  static const _blockRegionDivisor = 6;
  static const _strengthRange = 3;
  static const _blurPasses = 3;

  /// A pixel is red-dominant when its red is above [_redEyeMinRed] and more
  /// than [_redEyeRatioNum] / [_redEyeRatioDen] (1.5) times its green and its
  /// blue, as `photoretouchutil` decides.
  static const _redEyeMinRed = 60;
  static const _redEyeRatioNum = 3;
  static const _redEyeRatioDen = 2;

  /// The blur's standard deviation, in pixels, for a region whose bounding
  /// box is [regionW] × [regionH] pixels in a photo whose long side is
  /// [longSide] pixels.
  static double blurSigma(
    int longSide,
    int regionW,
    int regionH,
    double strength,
  ) {
    final floor = math.max(
      _minBlurSigma * longSide,
      math.min(regionW, regionH) / _blurRegionDivisor,
    );
    return math.min(
      floor * (1 + _strengthRange * strength),
      _maxBlurSigma * longSide,
    );
  }

  /// The pixelation's block side, in pixels, set as [blurSigma] sets the
  /// blur's, at least two.
  static int blockSize(
    int longSide,
    int regionW,
    int regionH,
    double strength,
  ) {
    final floor = math.max(
      _minBlockShare * longSide,
      math.min(regionW, regionH) / _blockRegionDivisor,
    );
    return math.max(
      2,
      math
          .min(
            floor * (1 + _strengthRange * strength),
            _maxBlockShare * longSide,
          )
          .round(),
    );
  }

  /// Returns [rgba], a [width] × [height] photo as RGBA bytes, with
  /// [regions] applied in order. [rgba] is not changed.
  static Uint8List render(
    Uint8List rgba,
    int width,
    int height,
    List<PhotoRetouchRegion> regions,
  ) {
    final out = Uint8List.fromList(rgba);
    final longSide = math.max(width, height);
    for (final region in regions) {
      final xs = [for (final p in region.points) p.dx * width];
      final ys = [for (final p in region.points) p.dy * height];
      final minX = xs.reduce(math.min), maxX = xs.reduce(math.max);
      final minY = ys.reduce(math.min), maxY = ys.reduce(math.max);
      final box = _Box(
        math.max(minX.floor(), 0),
        math.max(minY.floor(), 0),
        math.min(maxX.ceil(), width),
        math.min(maxY.ceil(), height),
      );
      if (box.isEmpty) continue;
      final inside = _insidePixels(
        region.shape,
        xs,
        ys,
        minX,
        minY,
        maxX,
        maxY,
      );
      switch (region.effect) {
        case PhotoRetouchEffect.blur:
          _blur(
            out,
            width,
            height,
            box,
            _boxRadii(blurSigma(longSide, box.w, box.h, region.strength)),
            inside,
          );
        case PhotoRetouchEffect.pixelate:
          _pixelate(
            out,
            width,
            height,
            box,
            blockSize(longSide, box.w, box.h, region.strength),
            inside,
          );
        case PhotoRetouchEffect.redEye:
          _redEye(out, width, box, inside);
      }
    }
    return out;
  }

  static List<int> _boxRadii(double sigma) {
    const n = _blurPasses;
    final ideal = math.sqrt(12 * sigma * sigma / n + 1);
    var wl = ideal.floor();
    if (wl % 2 == 0) wl--;
    wl = math.max(wl, 1);
    final wu = wl + 2;
    final m =
        ((12 * sigma * sigma - n * (wl * wl) - 4 * n * wl - 3 * n) /
                (-4 * wl - 4))
            .round();
    return [for (var i = 0; i < n; i++) ((i < m ? wl : wu) - 1) ~/ 2];
  }

  static void _blur(
    Uint8List pix,
    int width,
    int height,
    _Box target,
    List<int> radii,
    bool Function(int x, int y) inside,
  ) {
    final halo = radii.fold(0, (a, b) => a + b);
    final area = _Box(
      math.max(target.x0 - halo, 0),
      math.max(target.y0 - halo, 0),
      math.min(target.x1 + halo, width),
      math.min(target.y1 + halo, height),
    );
    final aw = area.w, ah = area.h;
    final tmp = Uint8List(4 * aw * ah);
    for (var y = 0; y < ah; y++) {
      final from = 4 * ((area.y0 + y) * width + area.x0);
      tmp.setRange(4 * y * aw, 4 * (y + 1) * aw, pix, from);
    }
    final line = Uint8List(4 * math.max(aw, ah));
    for (final r in radii) {
      for (var y = 0; y < ah; y++) {
        _boxPass(tmp, 4 * y * aw, 4, aw, r, line);
      }
      for (var x = 0; x < aw; x++) {
        _boxPass(tmp, 4 * x, 4 * aw, ah, r, line);
      }
    }
    for (var y = target.y0; y < target.y1; y++) {
      for (var x = target.x0; x < target.x1; x++) {
        if (!inside(x, y)) continue;
        final from = 4 * ((y - area.y0) * aw + (x - area.x0));
        pix.setRange(4 * (y * width + x), 4 * (y * width + x) + 4, tmp, from);
      }
    }
  }

  static void _boxPass(
    Uint8List pix,
    int start,
    int step,
    int n,
    int r,
    Uint8List line,
  ) {
    for (var i = 0; i < n; i++) {
      final at = start + i * step;
      line.setRange(4 * i, 4 * i + 4, pix, at);
    }
    final size = 2 * r + 1;
    int at(int i, int c) => line[4 * (i < 0 ? 0 : (i >= n ? n - 1 : i)) + c];
    for (var c = 0; c < 4; c++) {
      var acc = 0;
      for (var k = -r; k <= r; k++) {
        acc += at(k, c);
      }
      for (var i = 0; i < n; i++) {
        pix[start + i * step + c] = (acc + r) ~/ size;
        acc += at(i + r + 1, c) - at(i - r, c);
      }
    }
  }

  static void _pixelate(
    Uint8List pix,
    int width,
    int height,
    _Box target,
    int block,
    bool Function(int x, int y) inside,
  ) {
    for (var cy = target.y0 ~/ block * block; cy < target.y1; cy += block) {
      for (var cx = target.x0 ~/ block * block; cx < target.x1; cx += block) {
        final cell = _Box(
          cx,
          cy,
          math.min(cx + block, width),
          math.min(cy + block, height),
        );
        final sum = [0, 0, 0, 0];
        for (var y = cell.y0; y < cell.y1; y++) {
          for (var x = cell.x0; x < cell.x1; x++) {
            final i = 4 * (y * width + x);
            for (var c = 0; c < 4; c++) {
              sum[c] += pix[i + c];
            }
          }
        }
        final n = cell.w * cell.h;
        final mean = [for (final s in sum) (s + n ~/ 2) ~/ n];
        for (
          var y = math.max(cell.y0, target.y0);
          y < math.min(cell.y1, target.y1);
          y++
        ) {
          for (
            var x = math.max(cell.x0, target.x0);
            x < math.min(cell.x1, target.x1);
            x++
          ) {
            if (!inside(x, y)) continue;
            final i = 4 * (y * width + x);
            for (var c = 0; c < 4; c++) {
              pix[i + c] = mean[c];
            }
          }
        }
      }
    }
  }

  /// Sets the red of each red-dominant pixel of [target] inside the region
  /// to the mean of its green and blue.
  static void _redEye(
    Uint8List pix,
    int width,
    _Box target,
    bool Function(int x, int y) inside,
  ) {
    for (var y = target.y0; y < target.y1; y++) {
      for (var x = target.x0; x < target.x1; x++) {
        if (!inside(x, y)) continue;
        final i = 4 * (y * width + x);
        final r = pix[i], g = pix[i + 1], b = pix[i + 2];
        if (r > _redEyeMinRed &&
            _redEyeRatioDen * r > _redEyeRatioNum * math.max(g, b)) {
          pix[i] = (g + b) ~/ 2;
        }
      }
    }
  }

  static bool Function(int x, int y) _insidePixels(
    PhotoRetouchShape shape,
    List<double> xs,
    List<double> ys,
    double minX,
    double minY,
    double maxX,
    double maxY,
  ) {
    final test = _insideTestPx(shape, xs, ys, minX, minY, maxX, maxY);
    return (x, y) => test(x + 0.5, y + 0.5);
  }
}

/// The containment test for a shape whose points are [points], bounded by
/// [bounds], in any one unit.
bool Function(double x, double y) _insideTest(
  PhotoRetouchShape shape,
  List<Offset> points,
  Rect bounds,
) => _insideTestPx(
  shape,
  [for (final p in points) p.dx],
  [for (final p in points) p.dy],
  bounds.left,
  bounds.top,
  bounds.right,
  bounds.bottom,
);

bool Function(double x, double y) _insideTestPx(
  PhotoRetouchShape shape,
  List<double> xs,
  List<double> ys,
  double minX,
  double minY,
  double maxX,
  double maxY,
) {
  switch (shape) {
    case PhotoRetouchShape.rectangle:
      return (px, py) => px >= minX && px < maxX && py >= minY && py < maxY;
    case PhotoRetouchShape.ellipse:
      final cx = (minX + maxX) / 2, cy = (minY + maxY) / 2;
      final rx = (maxX - minX) / 2, ry = (maxY - minY) / 2;
      return (px, py) {
        if (rx <= 0 || ry <= 0) return false;
        final dx = (px - cx) / rx, dy = (py - cy) / ry;
        return dx * dx + dy * dy <= 1;
      };
    case PhotoRetouchShape.freehand:
      return (px, py) {
        var inside = false;
        for (var i = 0, j = xs.length - 1; i < xs.length; j = i, i++) {
          if ((ys[i] > py) != (ys[j] > py) &&
              px < (xs[j] - xs[i]) * (py - ys[i]) / (ys[j] - ys[i]) + xs[i]) {
            inside = !inside;
          }
        }
        return inside;
      };
  }
}

/// A rectangle of whole pixels, from (x0, y0) up to but not including
/// (x1, y1).
class _Box {
  const _Box(this.x0, this.y0, this.x1, this.y1);

  final int x0, y0, x1, y1;

  int get w => x1 - x0;
  int get h => y1 - y0;
  bool get isEmpty => x0 >= x1 || y0 >= y1;
}
