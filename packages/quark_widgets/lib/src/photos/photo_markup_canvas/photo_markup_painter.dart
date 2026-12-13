import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import '../../models/photo_markup.dart';

/// Paints the markup editor's photo and its marks (#4196), then the mark
/// being drawn, the way the Quark renders them on save: round caps and
/// joins, a highlighter see-through and no darker where it crosses itself.
class PhotoMarkupPainter extends CustomPainter {
  /// Creates the painter.
  const PhotoMarkupPainter({
    required this.image,
    required this.rect,
    required this.marks,
    this.drawing,
  });

  /// The photo.
  final ui.Image image;

  /// Where the photo sits in the canvas.
  final Rect rect;

  /// The marks, in order.
  final List<PhotoMarkupMark> marks;

  /// The mark being drawn, or null.
  final PhotoMarkupMark? drawing;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawImageRect(
      image,
      Offset.zero & Size(image.width.toDouble(), image.height.toDouble()),
      rect,
      Paint()..filterQuality = FilterQuality.medium,
    );
    canvas
      ..save()
      ..clipRect(rect)
      ..translate(rect.left, rect.top);
    final drawing = this.drawing;
    for (final mark in [...marks, ?drawing]) {
      _paintMark(canvas, mark);
    }
    canvas.restore();
  }

  void _paintMark(Canvas canvas, PhotoMarkupMark mark) {
    final width = math.max(mark.width * math.max(rect.width, rect.height), 1.0);
    final paint = Paint()
      ..color = mark.color.withValues(
        alpha: mark.tool == PhotoMarkupTool.highlighter
            ? PhotoMarkupMark.highlighterOpacity
            : 1,
      )
      ..style = PaintingStyle.stroke
      ..strokeWidth = width
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    final lines = mark.strokes(rect.size);
    if (lines.length == 1 && lines.first.length == 1) {
      // A single point is a dot as wide as the line.
      canvas.drawCircle(
        lines.first.first,
        width / 2,
        paint..style = PaintingStyle.fill,
      );
      return;
    }
    // One path per mark, so a highlighter covers each pixel once.
    final path = Path();
    for (final line in lines) {
      path.moveTo(line.first.dx, line.first.dy);
      for (final p in line.skip(1)) {
        path.lineTo(p.dx, p.dy);
      }
    }
    canvas.drawPath(path, paint);
  }

  @override
  bool shouldRepaint(PhotoMarkupPainter old) =>
      old.image != image ||
      old.rect != rect ||
      old.marks != marks ||
      old.drawing != drawing;
}
