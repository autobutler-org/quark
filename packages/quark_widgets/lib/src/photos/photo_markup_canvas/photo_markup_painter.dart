import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import '../../models/photo_markup.dart';

/// Paints the markup editor's photo and its marks (#4196), then the mark
/// being drawn, the way the Quark renders them on save: round caps and
/// joins, a highlighter see-through and no darker where it crosses itself,
/// a line drawn with pressure (#4643) as wide at each point as Go's
/// `addStroke` makes it, and text (#4641) in Go Regular with its first
/// baseline [PhotoMarkupMark.textBaseline] ems below its box's top. With
/// [textBoxColor] each text box is outlined in it, so the boxes a drag can
/// move show.
class PhotoMarkupPainter extends CustomPainter {
  /// Creates the painter.
  const PhotoMarkupPainter({
    required this.image,
    required this.rect,
    required this.marks,
    this.drawing,
    this.textBoxColor,
  });

  /// The photo.
  final ui.Image image;

  /// Where the photo sits in the canvas.
  final Rect rect;

  /// The marks, in order.
  final List<PhotoMarkupMark> marks;

  /// The mark being drawn, or null.
  final PhotoMarkupMark? drawing;

  /// The color text boxes are outlined in, or null to outline none.
  final Color? textBoxColor;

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
    if (mark.isText) {
      _paintText(canvas, mark);
      return;
    }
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
    final pressures = mark.pressures;
    if (pressures != null) {
      final path = _pressedOutline(mark.strokes(rect.size).single, [
        for (final p in pressures) math.max(width * p / 2, 0.5),
      ]);
      canvas.drawPath(path, paint..style = PaintingStyle.fill);
      return;
    }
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

  /// The outline of a line along [line] reaching [radii] from each point, as
  /// Go's `addStroke` builds it: a disc at each point and, along each
  /// segment, the trapezoid touching both discs on their outer tangents.
  /// Every part winds the same way, so the nonzero fill covers each pixel
  /// once.
  static Path _pressedOutline(List<Offset> line, List<double> radii) {
    final path = Path();
    void add(List<Offset> pts) {
      var area = 0.0;
      for (var i = 0; i < pts.length; i++) {
        final p = pts[i], q = pts[(i + 1) % pts.length];
        area += p.dx * q.dy - q.dx * p.dy;
      }
      final ordered = area < 0 ? pts.reversed.toList() : pts;
      path.addPolygon(ordered, true);
    }

    for (var i = 0; i < line.length; i++) {
      final p = line[i], rp = radii[i];
      final sides = (2 * math.pi * rp / 2).ceil().clamp(8, 256);
      add([
        for (var k = 0; k < sides; k++)
          p +
              Offset(
                rp * math.cos(2 * math.pi * k / sides),
                rp * math.sin(2 * math.pi * k / sides),
              ),
      ]);
      if (i + 1 == line.length) break;
      final q = line[i + 1], rq = radii[i + 1];
      final d = q - p;
      final length = d.distance;
      // One disc inside the other covers the segment.
      if (length <= (rp - rq).abs()) continue;
      final u = d / length;
      final sin = (rp - rq) / length;
      final cos = math.sqrt(1 - sin * sin);
      final a = Offset(sin * u.dx - cos * u.dy, sin * u.dy + cos * u.dx);
      final b = Offset(sin * u.dx + cos * u.dy, sin * u.dy - cos * u.dx);
      add([p + a * rp, q + a * rq, q + b * rq, p + b * rp]);
    }
    return path;
  }

  void _paintText(Canvas canvas, PhotoMarkupMark mark) {
    final em = mark.size * math.max(rect.width, rect.height);
    final painter = mark.layOutText(em);
    final box = mark.textRect(rect.size);
    final baseline = box.top + em * PhotoMarkupMark.textBaseline;
    painter.paint(
      canvas,
      Offset(
        box.left,
        baseline -
            painter.computeDistanceToActualBaseline(TextBaseline.alphabetic),
      ),
    );
    painter.dispose();
    final outline = textBoxColor;
    if (outline != null) {
      canvas.drawRect(
        box.inflate(2),
        Paint()
          ..color = outline
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1,
      );
    }
  }

  @override
  bool shouldRepaint(PhotoMarkupPainter old) =>
      old.image != image ||
      old.rect != rect ||
      old.marks != marks ||
      old.drawing != drawing ||
      old.textBoxColor != textBoxColor;
}
