import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

/// Paints the signature pad's box (#4642): a line to sign on, then each
/// stroke drawn so far, in fractions of the box, with round caps and joins.
class PhotoSignaturePadPainter extends CustomPainter {
  /// Creates the painter.
  const PhotoSignaturePadPainter({
    required this.strokes,
    required this.ink,
    required this.guide,
    required this.width,
  });

  /// The strokes, each in fractions of the box.
  final List<List<Offset>> strokes;

  /// The strokes' color.
  final Color ink;

  /// The color of the line to sign on.
  final Color guide;

  /// The line's width as a fraction of the box's long side.
  final double width;

  /// How far down the box the line to sign on is.
  static const baseline = 0.75;

  @override
  void paint(Canvas canvas, Size size) {
    final y = size.height * baseline;
    canvas.drawLine(
      Offset(size.width * 0.05, y),
      Offset(size.width * 0.95, y),
      Paint()
        ..color = guide
        ..strokeWidth = 1,
    );
    final w = math.max(width * math.max(size.width, size.height), 1.0);
    final paint = Paint()
      ..color = ink
      ..style = PaintingStyle.stroke
      ..strokeWidth = w
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    for (final stroke in strokes) {
      final pts = [
        for (final p in stroke) Offset(p.dx * size.width, p.dy * size.height),
      ];
      if (pts.length == 1) {
        canvas.drawCircle(pts.first, w / 2, Paint()..color = ink);
        continue;
      }
      final path = Path()..moveTo(pts.first.dx, pts.first.dy);
      for (final p in pts.skip(1)) {
        path.lineTo(p.dx, p.dy);
      }
      canvas.drawPath(path, paint);
    }
  }

  @override
  bool shouldRepaint(PhotoSignaturePadPainter old) =>
      old.strokes != strokes ||
      old.ink != ink ||
      old.guide != guide ||
      old.width != width;
}
