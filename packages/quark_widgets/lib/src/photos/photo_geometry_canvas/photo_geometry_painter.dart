import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

/// Paints the photo geometry editor's preview into [rect] and, with [quad]
/// set, outlines those four points, in fractions of the photo, as the
/// corners tool shows them.
class PhotoGeometryPainter extends CustomPainter {
  /// Creates the painter.
  PhotoGeometryPainter({
    required this.image,
    required this.rect,
    required this.lineColor,
    this.quad,
  });

  /// The preview, as decoded.
  final ui.Image image;

  /// Where the preview goes, in the canvas.
  final Rect rect;

  /// The color of the corners outline.
  final Color lineColor;

  /// The corners to outline, or null for none.
  final List<Offset>? quad;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawImageRect(
      image,
      Offset.zero & Size(image.width.toDouble(), image.height.toDouble()),
      rect,
      Paint()..filterQuality = FilterQuality.medium,
    );
    final corners = quad;
    if (corners == null) return;
    canvas.drawPath(
      Path()..addPolygon([
        for (final c in corners)
          Offset(rect.left + c.dx * rect.width, rect.top + c.dy * rect.height),
      ], true),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..color = lineColor,
    );
  }

  @override
  bool shouldRepaint(PhotoGeometryPainter oldDelegate) =>
      oldDelegate.image != image ||
      oldDelegate.rect != rect ||
      oldDelegate.lineColor != lineColor ||
      oldDelegate.quad != quad;
}
