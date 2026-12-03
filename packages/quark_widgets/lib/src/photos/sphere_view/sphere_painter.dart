import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';

/// Paints an equirectangular image from inside the sphere it wraps: the
/// image is laid on a sphere of triangles, each corner projected through a
/// pinhole camera turned to [yaw] and [pitch], and drawn with the image as
/// the triangles' texture.
///
/// The image's horizontal middle is straight ahead at a [yaw] of 0. Its rows
/// run from [coverTop] to [coverBottom] of the sphere's height, 0 the zenith
/// and 1 the nadir; the rest of the sphere stays black.
class SpherePainter extends CustomPainter {
  /// Creates the painter.
  SpherePainter({
    required this.image,
    required this.yaw,
    required this.pitch,
    required this.fieldOfView,
    this.coverTop = 0,
    this.coverBottom = 1,
  });

  /// The equirectangular image to wrap around the camera.
  final ui.Image image;

  /// How far the camera has turned right, in radians.
  final double yaw;

  /// How far the camera has tilted up, in radians.
  final double pitch;

  /// The vertical angle the screen spans, in radians.
  final double fieldOfView;

  /// How far down the sphere the image starts, from 0 to 1.
  final double coverTop;

  /// How far down the sphere the image ends, from 0 to 1.
  final double coverBottom;

  /// Meridians around the sphere; a triangle spans 360/64, under 6 degrees,
  /// small enough that drawing it flat does not bend the photo visibly.
  static const int columns = 64;

  /// Parallels from the image's top row to its bottom one.
  static const int rows = 32;

  /// A corner this close to the camera's plane, or behind it, drops its
  /// triangles: projecting it would throw it across the screen.
  static const double _near = 0.05;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(
      Offset.zero & size,
      Paint()..color = const Color(0xFF000000),
    );
    if (size.isEmpty) return;
    final focal = (size.height / 2) / math.tan(fieldOfView / 2);
    final cx = size.width / 2;
    final cy = size.height / 2;
    final cosYaw = math.cos(yaw), sinYaw = math.sin(yaw);
    final cosPitch = math.cos(pitch), sinPitch = math.sin(pitch);
    final top = coverTop * math.pi;
    final span = (coverBottom - coverTop) * math.pi;

    const count = (columns + 1) * (rows + 1);
    final positions = Float32List(count * 2);
    final texture = Float32List(count * 2);
    final visible = List<bool>.filled(count, false);
    for (var j = 0; j <= rows; j++) {
      final polar = top + span * j / rows;
      final ring = math.sin(polar);
      final y = math.cos(polar);
      for (var i = 0; i <= columns; i++) {
        final longitude = (i / columns) * 2 * math.pi - math.pi;
        final x = ring * math.sin(longitude);
        final z = ring * math.cos(longitude);
        // Turn the world the other way from the camera: yaw about the
        // vertical, then pitch about the camera's sideways axis.
        final x1 = x * cosYaw - z * sinYaw;
        final z1 = x * sinYaw + z * cosYaw;
        final y2 = y * cosPitch - z1 * sinPitch;
        final z2 = y * sinPitch + z1 * cosPitch;
        final k = j * (columns + 1) + i;
        texture[k * 2] = image.width * i / columns;
        texture[k * 2 + 1] = image.height * j / rows;
        if (z2 > _near) {
          visible[k] = true;
          positions[k * 2] = cx + focal * x1 / z2;
          positions[k * 2 + 1] = cy - focal * y2 / z2;
        }
      }
    }

    final indices = <int>[];
    for (var j = 0; j < rows; j++) {
      for (var i = 0; i < columns; i++) {
        final a = j * (columns + 1) + i;
        final b = a + 1;
        final c = a + columns + 1;
        final d = c + 1;
        if (visible[a] && visible[b] && visible[c]) indices.addAll([a, b, c]);
        if (visible[b] && visible[d] && visible[c]) indices.addAll([b, d, c]);
      }
    }
    if (indices.isEmpty) return;
    final vertices = ui.Vertices.raw(
      ui.VertexMode.triangles,
      positions,
      textureCoordinates: texture,
      indices: Uint16List.fromList(indices),
    );
    final paint = Paint()
      ..shader = ui.ImageShader(
        image,
        TileMode.clamp,
        TileMode.clamp,
        Matrix4.identity().storage,
        filterQuality: FilterQuality.medium,
      );
    canvas.drawVertices(vertices, BlendMode.srcOver, paint);
    vertices.dispose();
  }

  @override
  bool shouldRepaint(SpherePainter oldDelegate) =>
      oldDelegate.image != image ||
      oldDelegate.yaw != yaw ||
      oldDelegate.pitch != pitch ||
      oldDelegate.fieldOfView != fieldOfView ||
      oldDelegate.coverTop != coverTop ||
      oldDelegate.coverBottom != coverBottom;
}
