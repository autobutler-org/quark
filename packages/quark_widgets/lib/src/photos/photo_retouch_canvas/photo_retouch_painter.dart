import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import '../../models/photo_retouch.dart';

/// Paints the retouch editor's photo, the outline of every region on it, the
/// selected one bolder, and the shape being drawn.
class PhotoRetouchPainter extends CustomPainter {
  /// Creates the painter.
  const PhotoRetouchPainter({
    required this.image,
    required this.rect,
    required this.regions,
    required this.selected,
    required this.drawing,
    required this.drawingShape,
    required this.lineColor,
  });

  /// The photo, already retouched.
  final ui.Image image;

  /// Where the photo sits in the canvas.
  final Rect rect;

  /// The regions to outline.
  final List<PhotoRetouchRegion> regions;

  /// The index of the selected region, or null.
  final int? selected;

  /// The points of the shape being drawn, in fractions of the photo.
  final List<Offset> drawing;

  /// The shape being drawn.
  final PhotoRetouchShape drawingShape;

  /// The selected region's and the drawn shape's color.
  final Color lineColor;

  Offset _place(Offset f) =>
      rect.topLeft + Offset(f.dx * rect.width, f.dy * rect.height);

  Path _outline(PhotoRetouchShape shape, List<Offset> points) {
    if (shape == PhotoRetouchShape.freehand) {
      return Path()..addPolygon([for (final p in points) _place(p)], true);
    }
    final box = Rect.fromPoints(_place(points.first), _place(points.last));
    return shape == PhotoRetouchShape.ellipse
        ? (Path()..addOval(box))
        : (Path()..addRect(box));
  }

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawImageRect(
      image,
      Offset.zero & Size(image.width.toDouble(), image.height.toDouble()),
      rect,
      Paint()..filterQuality = FilterQuality.medium,
    );
    final shadow = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3
      ..color = const Color(0x99000000);
    final line = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5
      ..color = const Color(0xffffffff);
    for (var i = 0; i < regions.length; i++) {
      final path = _outline(regions[i].shape, regions[i].points);
      final isSelected = i == selected;
      canvas
        ..drawPath(path, shadow..strokeWidth = isSelected ? 5 : 3)
        ..drawPath(
          path,
          line
            ..color = isSelected ? lineColor : const Color(0xffffffff)
            ..strokeWidth = isSelected ? 3 : 1.5,
        );
    }
    if (drawing.length >= 2) {
      final path = _outline(drawingShape, drawing);
      canvas
        ..drawPath(path, shadow..strokeWidth = 4)
        ..drawPath(
          path,
          line
            ..color = lineColor
            ..strokeWidth = 2,
        );
    }
  }

  @override
  bool shouldRepaint(PhotoRetouchPainter old) =>
      old.image != image ||
      old.rect != rect ||
      old.regions != regions ||
      old.selected != selected ||
      old.drawing != drawing ||
      old.drawingShape != drawingShape ||
      old.lineColor != lineColor;
}
