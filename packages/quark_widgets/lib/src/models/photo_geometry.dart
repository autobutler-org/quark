import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';

/// One geometry edit of a photo (#4206): perspective, from two keystone
/// sliders or four corners, and a lens's distortion and vignetting. The
/// default changes nothing, and every slider runs from -1 to 1 with 0 at
/// rest.
///
/// The Quark renders both the preview and the saved photo from these values
/// (`pkg/util/photogeometryutil`); this class only holds and sends them. The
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
    if (distortion != 0 || vignette != 0) return false;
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
  PhotoGeometry get lensOnly =>
      PhotoGeometry(distortion: distortion, vignette: vignette);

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
