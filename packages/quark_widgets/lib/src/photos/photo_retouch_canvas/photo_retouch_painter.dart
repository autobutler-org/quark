import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import '../../models/photo_retouch.dart';

/// Paints the retouch editor's photo, the outline of every region on it and
/// the path of every clone stroke, the selected one bolder, the shape or
/// stroke being drawn, a ring at the clone source that moves with the
/// brush while a stroke is painted, and a ring where the selected clone or
/// heal stroke copies from, joined to the stroke's start.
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
    this.source,
    this.brushSize = 0,
    this.selectedSource,
    this.selectedBrushSize = 0,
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

  /// Where a clone copies from, in fractions of the photo, or null.
  final Offset? source;

  /// The clone brush's diameter as a fraction of the photo's long side.
  final double brushSize;

  /// Where the selected stroke copies from, in fractions of the photo, or
  /// null when no stroke is selected.
  final Offset? selectedSource;

  /// The selected stroke's brush diameter as a fraction of the photo's long
  /// side.
  final double selectedBrushSize;

  Offset _place(Offset f) =>
      rect.topLeft + Offset(f.dx * rect.width, f.dy * rect.height);

  Path _outline(PhotoRetouchShape shape, List<Offset> points) {
    if (shape == PhotoRetouchShape.stroke) {
      final first = _place(points.first);
      final path = Path()..moveTo(first.dx, first.dy);
      for (final p in points.skip(1)) {
        final at = _place(p);
        path.lineTo(at.dx, at.dy);
      }
      if (points.length == 1) {
        path.addOval(Rect.fromCircle(center: first, radius: 1));
      }
      return path;
    }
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
    final diameter = brushSize * math.max(rect.width, rect.height);
    final painting = drawingShape == PhotoRetouchShape.stroke;
    if (painting && drawing.isNotEmpty) {
      canvas.drawPath(
        _outline(drawingShape, drawing),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = diameter
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round
          ..color = lineColor.withValues(alpha: 0.35),
      );
    }
    final source = this.source;
    if (source != null && painting) {
      // While painting, the ring sits where the brush copies from now.
      final at = drawing.isEmpty
          ? source
          : drawing.last + (source - drawing.first);
      final ring = Rect.fromCircle(
        center: _place(at),
        radius: math.max(diameter / 2, 4),
      );
      canvas
        ..drawOval(ring, shadow..strokeWidth = 3)
        ..drawOval(
          ring,
          line
            ..color = const Color(0xffffffff)
            ..strokeWidth = 1.5,
        );
    }
    final picked = selectedSource, i = selected;
    if (picked != null && i != null && i < regions.length) {
      final ring = Rect.fromCircle(
        center: _place(picked),
        radius: math.max(
          selectedBrushSize * math.max(rect.width, rect.height) / 2,
          4,
        ),
      );
      final link = Path()
        ..moveTo(
          _place(regions[i].points.first).dx,
          _place(regions[i].points.first).dy,
        )
        ..lineTo(ring.center.dx, ring.center.dy);
      canvas
        ..drawPath(link, shadow..strokeWidth = 3)
        ..drawPath(
          link,
          line
            ..color = lineColor
            ..strokeWidth = 1.5,
        )
        ..drawOval(ring, shadow..strokeWidth = 5)
        ..drawOval(
          ring,
          line
            ..color = lineColor
            ..strokeWidth = 3,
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
      old.source != source ||
      old.brushSize != brushSize ||
      old.selectedSource != selectedSource ||
      old.selectedBrushSize != selectedBrushSize ||
      old.lineColor != lineColor;
}
