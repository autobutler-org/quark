import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';

/// A lensfun radial distortion model supported by Quark (#4510).
enum PhotoLensDistortionModel {
  /// 3rd-order polynomial: `r_d = r_u * (1 - k1 + k1 * r_u^2)`.
  poly3('poly3'),

  /// 5th-order polynomial: `r_d = r_u * (1 + k1 * r_u^2 + k2 * r_u^4)`.
  poly5('poly5'),

  /// PTLens / Hugin polynomial:
  /// `r_d = r_u * (a * r_u^3 + b * r_u^2 + c * r_u + 1 - a - b - c)`.
  ptlens('ptlens');

  const PhotoLensDistortionModel(this.wireName);

  /// The JSON and lensfun XML model identifier.
  final String wireName;

  /// Parses [wireName], or returns null for an unknown model.
  static PhotoLensDistortionModel? fromWire(Object? raw) => switch (raw) {
    'poly3' => poly3,
    'poly5' => poly5,
    'ptlens' => ptlens,
    _ => null,
  };
}

/// One lensfun distortion model's parameters for a single focal length (#4510).
///
/// [scale] converts Quark's half-diagonal radius `r_q` to the calibration
/// frame's half-shorter-side radius: `r_h = scale * r_q`.
@immutable
class PhotoLensDistortion {
  /// Creates distortion parameters.
  const PhotoLensDistortion({
    required this.model,
    required this.scale,
    this.k1 = 0,
    this.k2 = 0,
    this.a = 0,
    this.b = 0,
    this.c = 0,
  });

  /// Reads the JSON [toJson] and the Quark's metadata endpoint write, or
  /// returns null when the model is unknown or [scale] is not positive.
  static PhotoLensDistortion? fromJson(Map<String, dynamic> json) {
    final model = PhotoLensDistortionModel.fromWire(json['model']);
    final scale = (json['scale'] as num?)?.toDouble();
    if (model == null || scale == null || !scale.isFinite || scale <= 0) {
      return null;
    }
    double numOrZero(String key) => (json[key] as num?)?.toDouble() ?? 0;
    return PhotoLensDistortion(
      model: model,
      scale: scale,
      k1: numOrZero('k1'),
      k2: numOrZero('k2'),
      a: numOrZero('a'),
      b: numOrZero('b'),
      c: numOrZero('c'),
    );
  }

  /// Which lensfun polynomial model the coefficients belong to.
  final PhotoLensDistortionModel model;

  /// Factor converting half-diagonal radius to half-shorter-side radius.
  final double scale;

  /// Cubic term for [PhotoLensDistortionModel.poly3] and
  /// [PhotoLensDistortionModel.poly5].
  final double k1;

  /// Quintic term for [PhotoLensDistortionModel.poly5].
  final double k2;

  /// Quartic term for [PhotoLensDistortionModel.ptlens].
  final double a;

  /// Cubic term for [PhotoLensDistortionModel.ptlens].
  final double b;

  /// Quadratic term for [PhotoLensDistortionModel.ptlens].
  final double c;

  /// Whether every coefficient is zero and pixels stay put.
  bool get isIdentity => switch (model) {
    PhotoLensDistortionModel.poly3 => k1 == 0,
    PhotoLensDistortionModel.poly5 => k1 == 0 && k2 == 0,
    PhotoLensDistortionModel.ptlens => a == 0 && b == 0 && c == 0,
  };

  /// Serializes to the JSON the Quark's geometry endpoints read.
  Map<String, Object?> toJson() => {
    'model': model.wireName,
    if (k1 != 0) 'k1': k1,
    if (k2 != 0) 'k2': k2,
    if (a != 0) 'a': a,
    if (b != 0) 'b': b,
    if (c != 0) 'c': c,
    'scale': scale,
  };

  @override
  bool operator ==(Object other) =>
      other is PhotoLensDistortion &&
      other.model == model &&
      other.scale == scale &&
      other.k1 == k1 &&
      other.k2 == k2 &&
      other.a == a &&
      other.b == b &&
      other.c == c;

  @override
  int get hashCode => Object.hash(model, scale, k1, k2, a, b, c);
}

/// Lensfun Pablo D'Angelo (`pa`) vignetting parameters for one focal length
/// and aperture (#4510).
///
/// [scale] converts Quark's half-diagonal radius `r_q` to the calibration
/// frame's half-diagonal radius: `r_v = scale * r_q`.
@immutable
class PhotoLensVignetting {
  /// Creates vignetting parameters.
  const PhotoLensVignetting({
    required this.scale,
    this.k1 = 0,
    this.k2 = 0,
    this.k3 = 0,
  });

  /// Reads the JSON [toJson] and the Quark's metadata endpoint write, or
  /// returns null when the model is not `pa` or [scale] is not positive.
  static PhotoLensVignetting? fromJson(Map<String, dynamic> json) {
    if (json['model'] != 'pa') return null;
    final scale = (json['scale'] as num?)?.toDouble();
    if (scale == null || !scale.isFinite || scale <= 0) return null;
    double numOrZero(String key) => (json[key] as num?)?.toDouble() ?? 0;
    return PhotoLensVignetting(
      scale: scale,
      k1: numOrZero('k1'),
      k2: numOrZero('k2'),
      k3: numOrZero('k3'),
    );
  }

  /// Factor converting the photo's half-diagonal radius to the calibration
  /// sensor's half-diagonal radius (`calibrationCrop / cameraCrop`).
  final double scale;

  /// `r^2` falloff coefficient.
  final double k1;

  /// `r^4` falloff coefficient.
  final double k2;

  /// `r^6` falloff coefficient.
  final double k3;

  /// Whether every coefficient is zero and pixel brightness stays unchanged.
  bool get isIdentity => k1 == 0 && k2 == 0 && k3 == 0;

  /// Serializes to the JSON the Quark's geometry endpoints read.
  Map<String, Object?> toJson() => {
    'model': 'pa',
    if (k1 != 0) 'k1': k1,
    if (k2 != 0) 'k2': k2,
    if (k3 != 0) 'k3': k3,
    'scale': scale,
  };

  @override
  bool operator ==(Object other) =>
      other is PhotoLensVignetting &&
      other.scale == scale &&
      other.k1 == k1 &&
      other.k2 == k2 &&
      other.k3 == k3;

  @override
  int get hashCode => Object.hash(scale, k1, k2, k3);
}

/// An automatic lens correction resolved offline from the lensfun database for
/// a photo's camera, lens, focal length, and aperture (#4510).
@immutable
class PhotoLensProfile {
  /// Creates a lens profile.
  const PhotoLensProfile({this.name = '', this.distortion, this.vignetting});

  /// Reads the JSON [toJson] and `GET /photos/metadata` write, or returns null
  /// when neither distortion nor vignetting parsed.
  static PhotoLensProfile? fromJson(Map<String, dynamic> json) {
    final distRaw = json['distortion'];
    final vigRaw = json['vignetting'];
    final distortion = distRaw is Map<String, dynamic>
        ? PhotoLensDistortion.fromJson(distRaw)
        : null;
    final vignetting = vigRaw is Map<String, dynamic>
        ? PhotoLensVignetting.fromJson(vigRaw)
        : null;
    final name = (json['name'] as String?) ?? '';
    if (distortion == null && vignetting == null && name.isEmpty) {
      return null;
    }
    return PhotoLensProfile(
      name: name,
      distortion: distortion,
      vignetting: vignetting,
    );
  }

  /// Human-readable lens name shown in the editor, e.g.
  /// `"Canon EF 16-35mm f/2.8L USM"`.
  final String name;

  /// Interpolated distortion model, or null if the profile carries none.
  final PhotoLensDistortion? distortion;

  /// Interpolated `pa` vignetting model, or null if none matched.
  final PhotoLensVignetting? vignetting;

  /// Whether this profile leaves every pixel unchanged.
  bool get isIdentity =>
      (distortion == null || distortion!.isIdentity) &&
      (vignetting == null || vignetting!.isIdentity);

  /// Serializes to the JSON the Quark's geometry endpoints read.
  Map<String, Object?> toJson() => {
    if (name.isNotEmpty) 'name': name,
    if (distortion != null) 'distortion': distortion!.toJson(),
    if (vignetting != null) 'vignetting': vignetting!.toJson(),
  };

  @override
  bool operator ==(Object other) =>
      other is PhotoLensProfile &&
      other.name == name &&
      other.distortion == distortion &&
      other.vignetting == vignetting;

  @override
  int get hashCode => Object.hash(name, distortion, vignetting);
}

/// One geometry edit of a photo (#4206, #4510): perspective, from two keystone
/// sliders or four corners, and lens distortion and vignetting, either from
/// manual sliders or an automatic lensfun [lensProfile]. The default changes
/// nothing, and every slider runs from -1 to 1 with 0 at rest.
///
/// The Quark renders both the preview and the saved photo from these values
/// (`internal/photos/geometry.go`), and [PhotoGeometryMapper] carries the
/// exact same mapping math in Dart, pinned by shared test vectors. The
/// corrections apply in a fixed order: lens distortion and vignetting first,
/// then perspective, then the crop.
@immutable
class PhotoGeometry {
  /// Creates an edit. Every value defaults to no change.
  const PhotoGeometry({
    this.vertical = 0,
    this.horizontal = 0,
    this.corners,
    this.distortion = 0,
    this.vignette = 0,
    this.lensProfile,
    this.cropToClean = false,
  });

  /// Reads the JSON [toJson] writes.
  factory PhotoGeometry.fromJson(Map<String, dynamic> json) {
    final corners = json['corners'] as List<dynamic>?;
    final profileRaw = json['lensProfile'];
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
      lensProfile: profileRaw is Map<String, dynamic>
          ? PhotoLensProfile.fromJson(profileRaw)
          : null,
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

  /// Corrects the lens: above 0 it straightens lines that bulge out (barrel
  /// distortion), below 0 lines that pinch in (pincushion).
  final double distortion;

  /// Corrects the lens's falloff: above 0 it brightens the corners, below 0
  /// it darkens them.
  final double vignette;

  /// Automatic lensfun correction applied in place of the manual [distortion]
  /// and [vignette] sliders (#4510), or null when using manual sliders.
  final PhotoLensProfile? lensProfile;

  /// Whether to crop to the largest rectangle, in the photo's proportions
  /// and centered, with no empty area in it.
  final bool cropToClean;

  /// How far a keystone slider at its end draws one edge toward the middle.
  static const maxKeystone = 0.35;

  /// Lens coefficient a manual distortion slider reaches at its end.
  static const maxDistortion = 0.2;

  /// Falloff coefficient a manual vignette slider reaches at its end.
  static const maxVignette = 0.5;

  /// The smallest share of the photo four corners may enclose.
  static const minCornerArea = 0.01;

  /// The smallest cross product (twice the triangle area) at any vertex of
  /// four corners, rejecting near-collinear shapes whose homography is
  /// singular.
  static const minCornerCross = 1e-4;

  /// The corners that change nothing: the photo's own.
  static const fullFrame = [
    Offset(0, 0),
    Offset(1, 0),
    Offset(1, 1),
    Offset(0, 1),
  ];

  /// Whether this edit leaves the photo as it is. A crop alone has nothing
  /// to crop.
  bool get isIdentity {
    if (distortion != 0 ||
        vignette != 0 ||
        (lensProfile != null && !lensProfile!.isIdentity)) {
      return false;
    }
    final set = corners;
    if (set != null && set.length == 4) return listEquals(set, fullFrame);
    return (set == null || set.isEmpty) && vertical == 0 && horizontal == 0;
  }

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
  PhotoGeometry get lensOnly => PhotoGeometry(
    distortion: distortion,
    vignette: vignette,
    lensProfile: lensProfile,
  );

  /// Whether four corners are inside the photo and make a convex shape of
  /// at least [minCornerArea], which is what the Quark accepts.
  static bool isValidQuad(List<Offset> q) {
    if (q.length != 4) return false;
    if (q.any((p) => !(p.dx >= 0 && p.dx <= 1 && p.dy >= 0 && p.dy <= 1))) {
      return false;
    }
    var sign = 0.0;
    var area = 0.0;
    for (var i = 0; i < 4; i++) {
      final a = q[i], b = q[(i + 1) % 4], c = q[(i + 2) % 4];
      final cross =
          (b.dx - a.dx) * (c.dy - b.dy) - (b.dy - a.dy) * (c.dx - b.dx);
      if (cross.abs() < minCornerCross ||
          (sign != 0 && (cross > 0) != (sign > 0))) {
        return false;
      }
      sign = cross;
      area += a.dx * b.dy - b.dx * a.dy;
    }
    return area.abs() / 2 >= minCornerArea;
  }

  /// A copy with the values given changed. [clearCorners] goes back to the
  /// sliders; [clearLensProfile] disables automatic lens correction.
  PhotoGeometry copyWith({
    double? vertical,
    double? horizontal,
    List<Offset>? corners,
    bool clearCorners = false,
    double? distortion,
    double? vignette,
    PhotoLensProfile? lensProfile,
    bool clearLensProfile = false,
    bool? cropToClean,
  }) => PhotoGeometry(
    vertical: vertical ?? this.vertical,
    horizontal: horizontal ?? this.horizontal,
    corners: clearCorners ? null : (corners ?? this.corners),
    distortion: distortion ?? this.distortion,
    vignette: vignette ?? this.vignette,
    lensProfile: clearLensProfile ? null : (lensProfile ?? this.lensProfile),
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
    if (lensProfile != null) 'lensProfile': lensProfile!.toJson(),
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
      other.lensProfile == lensProfile &&
      other.cropToClean == cropToClean;

  @override
  int get hashCode => Object.hash(
    vertical,
    horizontal,
    corners == null ? null : Object.hashAll(corners!),
    distortion,
    vignette,
    lensProfile,
    cropToClean,
  );
}

/// Maps points of a corrected frame back to the source photo pixels and
/// vignetting gain, matching `internal/photos/geometry.go` (`mapper`) exactly.
///
/// Shared test vectors in `internal/photos/testdata/geometry_vectors.json` pin
/// both implementations for manual perspective, distortion, vignetting, and
/// lensfun `poly3`, `poly5`, `ptlens`, and `pa` models (#4206, #4510).
class PhotoGeometryMapper {
  /// Fixes [geometry] to a photo of upright size [width] × [height].
  PhotoGeometryMapper(PhotoGeometry geometry, this.width, this.height)
    : _r = _hypot(width, height) / 2,
      _k = -PhotoGeometry.maxDistortion * geometry.distortion,
      _kv = -PhotoGeometry.maxVignette * geometry.vignette,
      _lensDist = geometry.lensProfile?.distortion,
      _lensVig = geometry.lensProfile?.vignetting {
    final quad = geometry.perspectiveQuad;
    final a = width / 2 / _r;
    final b = height / 2 / _r;
    final frame = [(-a, -b), (a, -b), (a, b), (-a, b)];
    final to = [
      for (final p in quad)
        ((p.dx * width - width / 2) / _r, (p.dy * height - height / 2) / _r),
    ];
    _homography = _solveHomography(frame, to);
    _crop = geometry.cropToClean ? _cleanCrop() : 1.0;
  }

  static const _minHomographyDenominator = 1e-12;
  static const _minVignetteDenominator = 1e-4;
  static const _minCropScale = 0.05;
  static const _cropEdgeSamples = 64;
  static const _cropIterations = 40;

  /// Upright width of the photo in pixels.
  final double width;

  /// Upright height of the photo in pixels.
  final double height;

  final double _r;
  final double _k;
  final double _kv;
  final PhotoLensDistortion? _lensDist;
  final PhotoLensVignetting? _lensVig;
  late final List<double> _homography;
  late final double _crop;

  /// Share of the frame kept by the centered clean crop (1 when uncropped).
  double get crop => _crop;

  /// Maps a point `(fx, fy)` of the uncropped corrected frame, in upright
  /// pixels, to the upright source pixel `(x, y)` and vignetting [gain].
  ({double x, double y, double gain}) source(double fx, double fy) {
    final x = (fx - width / 2) / _r;
    final y = (fy - height / 2) / _r;
    final hm = _homography;
    final d = hm[6] * x + hm[7] * y + hm[8];
    if (d.isNaN || d.abs() < _minHomographyDenominator) {
      return (x: -width - 1, y: -height - 1, gain: 0);
    }
    final qx = (hm[0] * x + hm[1] * y + hm[2]) / d;
    final qy = (hm[3] * x + hm[4] * y + hm[5]) / d;
    final f = _distortionFactor(qx, qy);
    final px = qx * f;
    final py = qy * f;
    final gain = _vignetteGain(px, py);
    return (x: width / 2 + px * _r, y: height / 2 + py * _r, gain: gain);
  }

  /// Like [source], in fractions of [width] and [height].
  ({double x, double y, double gain}) sourceFraction(double fx, double fy) {
    final res = source(fx * width, fy * height);
    return (x: res.x / width, y: res.y / height, gain: res.gain);
  }

  double _distortionFactor(double qx, double qy) {
    final ld = _lensDist;
    if (ld != null) {
      final r2 = (qx * qx + qy * qy) * ld.scale * ld.scale;
      return switch (ld.model) {
        PhotoLensDistortionModel.poly3 => 1 - ld.k1 + ld.k1 * r2,
        PhotoLensDistortionModel.poly5 => 1 + ld.k1 * r2 + ld.k2 * r2 * r2,
        PhotoLensDistortionModel.ptlens => () {
          final r = math.sqrt(r2);
          return ld.a * r * r2 +
              ld.b * r2 +
              ld.c * r +
              (1 - ld.a - ld.b - ld.c);
        }(),
      };
    }
    return 1 - _k + _k * (qx * qx + qy * qy);
  }

  double _vignetteGain(double px, double py) {
    final lv = _lensVig;
    if (lv != null) {
      final r2 = (px * px + py * py) * lv.scale * lv.scale;
      final r4 = r2 * r2;
      final r6 = r4 * r2;
      var denom = 1 + lv.k1 * r2 + lv.k2 * r4 + lv.k3 * r6;
      if (denom < _minVignetteDenominator) {
        denom = _minVignetteDenominator;
      }
      return 1 / denom;
    }
    return 1 / (1 + _kv * (px * px + py * py));
  }

  bool _inside(double fx, double fy) {
    final s = source(fx, fy);
    const eps = 1e-6;
    return s.x >= -eps * width &&
        s.x <= width * (1 + eps) &&
        s.y >= -eps * height &&
        s.y <= height * (1 + eps);
  }

  double _cleanCrop() {
    bool clean(double s) {
      final hw = width * s / 2;
      final hh = height * s / 2;
      final cx = width / 2;
      final cy = height / 2;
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
    var lo = _minCropScale;
    var hi = 1.0;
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

  static List<double> _solveHomography(
    List<(double, double)> from,
    List<(double, double)> to,
  ) {
    final a = List.generate(8, (_) => List<double>.filled(9, 0));
    for (var i = 0; i < 4; i++) {
      final (x, y) = from[i];
      final (u, v) = to[i];
      a[2 * i] = [x, y, 1, 0, 0, 0, -x * u, -y * u, u];
      a[2 * i + 1] = [0, 0, 0, x, y, 1, -x * v, -y * v, v];
    }
    for (var col = 0; col < 8; col++) {
      var pivot = col;
      for (var row = col + 1; row < 8; row++) {
        if (a[row][col].abs() > a[pivot][col].abs()) {
          pivot = row;
        }
      }
      final tmp = a[col];
      a[col] = a[pivot];
      a[pivot] = tmp;
      if (a[col][col] == 0) {
        return const [1, 0, 0, 0, 1, 0, 0, 0, 1];
      }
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

  static double _hypot(double a, double b) => math.sqrt(a * a + b * b);
}
