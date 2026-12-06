import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import '../../models/photo_geometry.dart';

/// Paints a photo through a [PhotoGeometryMesh] into [rect]: each triangle
/// textured from the original, and the vignette gain applied per vertex. A
/// gain below 1 darkens through a modulating color; a gain above 1, which a
/// color cannot reach, adds a second pass of the photo scaled by the gain
/// less one, so the sum is the photo times the gain.
///
/// With [quad] set it also outlines those four points, in fractions of the
/// photo, as the corners editor shows them.
class PhotoGeometryPainter extends CustomPainter {
  /// Creates the painter.
  PhotoGeometryPainter({
    required this.image,
    required this.mesh,
    required this.rect,
    required this.lineColor,
    this.quad,
  });

  /// The photo, as decoded.
  final ui.Image image;

  /// The corrected photo's mesh.
  final PhotoGeometryMesh mesh;

  /// Where the corrected photo goes, in the canvas.
  final Rect rect;

  /// The color of the corners outline.
  final Color lineColor;

  /// The corners to outline, or null for none.
  final List<Offset>? quad;

  @override
  void paint(Canvas canvas, Size size) {
    final w = image.width.toDouble(), h = image.height.toDouble();
    final positions = Float32List(mesh.positions.length * 2);
    final textures = Float32List(mesh.positions.length * 2);
    for (var i = 0; i < mesh.positions.length; i++) {
      final p = mesh.positions[i], s = mesh.sources[i];
      positions[2 * i] = rect.left + p.dx * rect.width;
      positions[2 * i + 1] = rect.top + p.dy * rect.height;
      textures[2 * i] = s.dx * w;
      textures[2 * i + 1] = s.dy * h;
    }
    final indices = Uint16List.fromList(mesh.indices);
    final shader = ImageShader(
      image,
      TileMode.decal,
      TileMode.decal,
      Matrix4.identity().storage,
    );
    Int32List? colors(double Function(double gain) level) {
      final out = Int32List(mesh.gains.length);
      for (var i = 0; i < out.length; i++) {
        final v = (level(mesh.gains[i]).clamp(0, 1) * 255).round();
        out[i] = 0xff000000 | (v << 16) | (v << 8) | v;
      }
      return out;
    }

    void draw(Int32List? vertexColors, BlendMode paintMode) {
      canvas.drawVertices(
        ui.Vertices.raw(
          VertexMode.triangles,
          positions,
          textureCoordinates: textures,
          colors: vertexColors,
          indices: indices,
        ),
        BlendMode.modulate,
        Paint()
          ..shader = shader
          ..blendMode = paintMode
          ..filterQuality = FilterQuality.medium,
      );
    }

    final brightens = mesh.gains.any((g) => g > 1);
    final darkens = mesh.gains.any((g) => g < 1);
    canvas.save();
    canvas.clipRect(rect);
    draw(darkens ? colors((g) => g) : null, BlendMode.srcOver);
    if (brightens) draw(colors((g) => g - 1), BlendMode.plus);
    canvas.restore();

    final corners = quad;
    if (corners != null) {
      final path = Path()
        ..addPolygon([
          for (final c in corners)
            Offset(
              rect.left + c.dx * rect.width,
              rect.top + c.dy * rect.height,
            ),
        ], true);
      canvas.drawPath(
        path,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2
          ..color = lineColor,
      );
    }
  }

  @override
  bool shouldRepaint(PhotoGeometryPainter oldDelegate) =>
      oldDelegate.image != image ||
      oldDelegate.mesh != mesh ||
      oldDelegate.rect != rect ||
      oldDelegate.lineColor != lineColor ||
      oldDelegate.quad != quad;
}
