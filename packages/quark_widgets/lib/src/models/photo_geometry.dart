import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';

/// One geometry edit of a photo (#4206): perspective, from two keystone
/// sliders or four corners, and a lens's distortion and vignetting. The
/// default changes nothing, and every slider runs from -1 to 1 with 0 at
/// rest.
///
/// The Quark renders the saved photo from the same values with the same
/// math (`pkg/util/photogeometryutil`), and [PhotoGeometryMapper] is that
/// math here, for the preview. The corrections apply in a fixed order: lens
/// distortion and vignetting first, then perspective, then the crop.
@immutable
class PhotoGeometry {
  /// Creates an edit. Every value defaults to no change.
  const PhotoGeometry({
    this.vertical = 0,
    this.horizontal = 0,
    this.corners,
    this.distortion = 0,
    this.vignette = 0,
    this.cropToClean = false,
  });

  /// Reads the JSON [toJson] writes.
  factory PhotoGeometry.fromJson(Map<String, dynamic> json) {
    final corners = json['corners'] as List<dynamic>?;
    double number(String key) => (json[key] as num?)?.toDouble() ?? 0;
    return PhotoGeometry(
      vertical: number('vertical'),
      horizontal: number('horizontal'),
      corners: corners
          ?.cast<Map<String, dynamic>>()
          .map(
            (c) =>
                Offset((c['x'] as num).toDouble(), (c['y'] as num).toDouble()),
          )
          .toList(growable: false),
      distortion: number('distortion'),
      vignette: number('vignette'),
      cropToClean: json['cropToClean'] as bool? ?? false,
    );
  }

  /// The vertical keystone. Above 0 it widens the top of the photo, which
  /// straightens a building leaning back; below 0 it widens the bottom.
  final double vertical;

  /// The horizontal keystone. Above 0 it heightens the right side of the
  /// photo; below 0 the left.
  final double horizontal;

  /// Four points, as fractions of the photo's width and height, in the
  /// order top-left, top-right, bottom-right, bottom-left, that become the
  /// photo's corners. They take the place of [vertical] and [horizontal].
  final List<Offset>? corners;

  /// Corrects the lens: above 0 it straightens lines that bow out (barrel
  /// distortion), below 0 lines that bow in (pincushion).
  final double distortion;

  /// Corrects the lens's falloff: above 0 it brightens the corners, below 0
  /// it darkens them.
  final double vignette;

  /// Whether to crop to the largest rectangle, in the photo's proportions
  /// and centered, with no empty area in it.
  final bool cropToClean;

  /// How far a keystone slider at its end draws one edge toward the middle.
  static const maxKeystone = 0.35;

  /// The lens coefficient a distortion slider reaches.
  static const maxDistortion = 0.2;

  /// The falloff coefficient a vignette slider reaches.
  static const maxVignette = 0.5;

  /// The smallest share of the photo four corners may enclose.
  static const minCornerArea = 0.01;

  /// The corners that change nothing: the photo's own.
  static const fullFrame = [
    Offset(0, 0),
    Offset(1, 0),
    Offset(1, 1),
    Offset(0, 1),
  ];

  /// Whether this edit leaves the photo as it is. A crop alone has nothing
  /// to crop.
  bool get isIdentity =>
      vertical == 0 &&
      horizontal == 0 &&
      (corners == null || listEquals(corners, fullFrame)) &&
      distortion == 0 &&
      vignette == 0;

  /// The four corners the perspective maps onto the photo's corners: [corners]
  /// when set, and otherwise the shape the keystone sliders draw.
  List<Offset> get perspectiveQuad {
    final set = corners;
    if (set != null && set.length == 4) return set;
    final q = List<Offset>.of(fullFrame);
    Offset pullX(Offset p, double t) =>
        Offset(0.5 + (p.dx - 0.5) * (1 - t), p.dy);
    Offset pullY(Offset p, double t) =>
        Offset(p.dx, 0.5 + (p.dy - 0.5) * (1 - t));
    final tv = maxKeystone * vertical.abs();
    if (vertical > 0) {
      q[0] = pullX(q[0], tv);
      q[1] = pullX(q[1], tv);
    } else if (vertical < 0) {
      q[2] = pullX(q[2], tv);
      q[3] = pullX(q[3], tv);
    }
    final th = maxKeystone * horizontal.abs();
    if (horizontal > 0) {
      q[1] = pullY(q[1], th);
      q[2] = pullY(q[2], th);
    } else if (horizontal < 0) {
      q[0] = pullY(q[0], th);
      q[3] = pullY(q[3], th);
    }
    return q;
  }

  /// This edit with only the lens corrections: the photo the four corners
  /// are placed on.
  PhotoGeometry get lensOnly =>
      PhotoGeometry(distortion: distortion, vignette: vignette);

  /// Whether four corners are inside the photo and make a convex shape of
  /// at least [minCornerArea], which is what the Quark accepts.
  static bool isValidQuad(List<Offset> q) {
    if (q.length != 4) return false;
    if (q.any((p) => p.dx < 0 || p.dx > 1 || p.dy < 0 || p.dy > 1)) {
      return false;
    }
    var sign = 0.0;
    var area = 0.0;
    for (var i = 0; i < 4; i++) {
      final a = q[i], b = q[(i + 1) % 4], c = q[(i + 2) % 4];
      final cross =
          (b.dx - a.dx) * (c.dy - b.dy) - (b.dy - a.dy) * (c.dx - b.dx);
      if (cross == 0 || (sign != 0 && (cross > 0) != (sign > 0))) return false;
      sign = cross;
      area += a.dx * b.dy - b.dx * a.dy;
    }
    return area.abs() / 2 >= minCornerArea;
  }

  /// A copy with the values given changed. [clearCorners] goes back to the
  /// sliders.
  PhotoGeometry copyWith({
    double? vertical,
    double? horizontal,
    List<Offset>? corners,
    bool clearCorners = false,
    double? distortion,
    double? vignette,
    bool? cropToClean,
  }) => PhotoGeometry(
    vertical: vertical ?? this.vertical,
    horizontal: horizontal ?? this.horizontal,
    corners: clearCorners ? null : (corners ?? this.corners),
    distortion: distortion ?? this.distortion,
    vignette: vignette ?? this.vignette,
    cropToClean: cropToClean ?? this.cropToClean,
  );

  /// The edit as the Quark's `POST /photos/edit/geometry` reads it.
  Map<String, Object?> toJson() => {
    'vertical': vertical,
    'horizontal': horizontal,
    if (corners != null)
      'corners': [
        for (final c in corners!) {'x': c.dx, 'y': c.dy},
      ],
    'distortion': distortion,
    'vignette': vignette,
    'cropToClean': cropToClean,
  };

  @override
  bool operator ==(Object other) =>
      other is PhotoGeometry &&
      other.vertical == vertical &&
      other.horizontal == horizontal &&
      listEquals(other.corners, corners) &&
      other.distortion == distortion &&
      other.vignette == vignette &&
      other.cropToClean == cropToClean;

  @override
  int get hashCode => Object.hash(
    vertical,
    horizontal,
    corners == null ? null : Object.hashAll(corners!),
    distortion,
    vignette,
    cropToClean,
  );
}

/// A [PhotoGeometry] fixed to one photo's proportions: it maps a point of
/// the corrected photo to the point of the original it is drawn from, and
/// finds the clean crop. It is the Quark's renderer, line for line, and
/// `pkg/util/photogeometryutil/testdata/vectors.json` pins both to the same
/// numbers.
class PhotoGeometryMapper {
  /// Fixes [geometry] to a photo of [size]. Only its proportions matter.
  PhotoGeometryMapper(PhotoGeometry geometry, Size size)
    : _w = size.width,
      _h = size.height,
      _r = math.sqrt(size.width * size.width + size.height * size.height) / 2,
      _k = -PhotoGeometry.maxDistortion * geometry.distortion,
      _kv = -PhotoGeometry.maxVignette * geometry.vignette {
    final a = _w / 2 / _r, b = _h / 2 / _r;
    final quad = geometry.perspectiveQuad;
    _homography = _solve(
      [Offset(-a, -b), Offset(a, -b), Offset(a, b), Offset(-a, b)],
      [
        for (final p in quad)
          Offset((p.dx * _w - _w / 2) / _r, (p.dy * _h - _h / 2) / _r),
      ],
    );
    crop = geometry.cropToClean ? _cleanCrop() : 1;
  }

  final double _w, _h, _r, _k, _kv;
  late final List<double> _homography;

  /// The share of the photo's width and height the clean crop keeps,
  /// centered; 1 without a crop.
  late final double crop;

  static const _minCropScale = 0.05;
  static const _cropEdgeSamples = 64;
  static const _cropIterations = 40;

  /// The source point, in fractions of the photo, that the point [output]
  /// of the corrected (and cropped) photo is drawn from, and the gain that
  /// corrects its vignetting.
  ({Offset point, double gain}) sourceOf(Offset output) {
    final s = _source(
      _w / 2 + (output.dx - 0.5) * crop * _w,
      _h / 2 + (output.dy - 0.5) * crop * _h,
    );
    return (point: Offset(s.point.dx / _w, s.point.dy / _h), gain: s.gain);
  }

  /// [sourceOf] for a point of the uncropped frame, as the test vectors are
  /// written.
  ({Offset point, double gain}) sourceOfFrame(Offset frame) {
    final s = _source(frame.dx * _w, frame.dy * _h);
    return (point: Offset(s.point.dx / _w, s.point.dy / _h), gain: s.gain);
  }

  ({Offset point, double gain}) _source(double fx, double fy) {
    final x = (fx - _w / 2) / _r, y = (fy - _h / 2) / _r;
    final hm = _homography;
    final d = hm[6] * x + hm[7] * y + hm[8];
    final qx = (hm[0] * x + hm[1] * y + hm[2]) / d;
    final qy = (hm[3] * x + hm[4] * y + hm[5]) / d;
    final f = 1 - _k + _k * (qx * qx + qy * qy);
    final px = qx * f, py = qy * f;
    final gain = 1 / (1 + _kv * (px * px + py * py));
    return (point: Offset(_w / 2 + px * _r, _h / 2 + py * _r), gain: gain);
  }

  bool _inside(double fx, double fy) {
    final s = _source(fx, fy).point;
    const eps = 1e-6;
    return s.dx >= -eps * _w &&
        s.dx <= _w * (1 + eps) &&
        s.dy >= -eps * _h &&
        s.dy <= _h * (1 + eps);
  }

  double _cleanCrop() {
    bool clean(double s) {
      final hw = _w * s / 2, hh = _h * s / 2;
      final cx = _w / 2, cy = _h / 2;
      for (var i = 0; i <= _cropEdgeSamples; i++) {
        final t = -1 + 2 * i / _cropEdgeSamples;
        if (!_inside(cx + t * hw, cy - hh) ||
            !_inside(cx + t * hw, cy + hh) ||
            !_inside(cx - hw, cy + t * hh) ||
            !_inside(cx + hw, cy + t * hh)) {
          return false;
        }
      }
      return true;
    }

    if (clean(1)) return 1;
    var lo = _minCropScale, hi = 1.0;
    for (var i = 0; i < _cropIterations; i++) {
      final mid = (lo + hi) / 2;
      if (clean(mid)) {
        lo = mid;
      } else {
        hi = mid;
      }
    }
    return lo;
  }

  /// The projective transform taking each [from] point to the [to] point at
  /// its index, by Gaussian elimination.
  static List<double> _solve(List<Offset> from, List<Offset> to) {
    final a = List.generate(8, (_) => List<double>.filled(9, 0));
    for (var i = 0; i < 4; i++) {
      final x = from[i].dx, y = from[i].dy, u = to[i].dx, v = to[i].dy;
      a[2 * i] = [x, y, 1, 0, 0, 0, -x * u, -y * u, u];
      a[2 * i + 1] = [0, 0, 0, x, y, 1, -x * v, -y * v, v];
    }
    for (var col = 0; col < 8; col++) {
      var pivot = col;
      for (var row = col + 1; row < 8; row++) {
        if (a[row][col].abs() > a[pivot][col].abs()) pivot = row;
      }
      final swap = a[col];
      a[col] = a[pivot];
      a[pivot] = swap;
      if (a[col][col] == 0) return const [1, 0, 0, 0, 1, 0, 0, 0, 1];
      for (var row = 0; row < 8; row++) {
        if (row == col) continue;
        final f = a[row][col] / a[col][col];
        for (var k = col; k < 9; k++) {
          a[row][k] -= f * a[col][k];
        }
      }
    }
    return [for (var i = 0; i < 8; i++) a[i][8] / a[i][i], 1];
  }
}

/// A [PhotoGeometryMapper] sampled on a grid, for drawing the corrected
/// photo as a textured triangle mesh: each vertex sits at a point of the
/// corrected photo and is textured from the point of the original it is
/// drawn from. Between vertices the mapping is linear, which on a grid of
/// [defaultCells] is within a pixel of the exact one on a 2048 px preview.
@immutable
class PhotoGeometryMesh {
  const PhotoGeometryMesh._(
    this.cells,
    this.positions,
    this.sources,
    this.gains,
    this.indices,
  );

  /// Samples [mapper] on a grid of [cells] × [cells].
  factory PhotoGeometryMesh.build(
    PhotoGeometryMapper mapper, {
    int cells = defaultCells,
  }) {
    final positions = <Offset>[];
    final sources = <Offset>[];
    final gains = <double>[];
    for (var j = 0; j <= cells; j++) {
      for (var i = 0; i <= cells; i++) {
        final output = Offset(i / cells, j / cells);
        final s = mapper.sourceOf(output);
        positions.add(output);
        sources.add(s.point);
        gains.add(s.gain);
      }
    }
    final indices = <int>[];
    for (var j = 0; j < cells; j++) {
      for (var i = 0; i < cells; i++) {
        final a = j * (cells + 1) + i, b = a + 1;
        final c = a + cells + 1, d = c + 1;
        indices.addAll([a, b, d, a, d, c]);
      }
    }
    return PhotoGeometryMesh._(
      cells,
      List.unmodifiable(positions),
      List.unmodifiable(sources),
      List.unmodifiable(gains),
      List.unmodifiable(indices),
    );
  }

  /// How many cells the grid has along each side.
  static const defaultCells = 48;

  /// The grid's size along each side.
  final int cells;

  /// Each vertex's place in the corrected photo, as fractions of it.
  final List<Offset> positions;

  /// Each vertex's place in the original, as fractions of it. One outside
  /// 0 to 1 draws from beyond the photo, which shows as empty.
  final List<Offset> sources;

  /// Each vertex's vignette gain.
  final List<double> gains;

  /// Two triangles a cell, as indices into [positions].
  final List<int> indices;
}
