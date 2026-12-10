import 'package:material_ui/material_ui.dart';

import '../../models/photo_tone_channels.dart';

/// Paints [PhotoCurveEditor]'s square: a background, a grid in quarters,
/// the diagonal that changes nothing, and the curve.
class PhotoCurvePainter extends CustomPainter {
  /// Creates the painter for [curve].
  const PhotoCurvePainter({
    required this.curve,
    required this.line,
    required this.grid,
    required this.background,
  });

  /// The curve to draw.
  final PhotoCurve curve;

  /// The curve's color.
  final Color line;

  /// The grid's and the diagonal's color.
  final Color grid;

  /// The square's fill.
  final Color background;

  /// How many segments the curve is drawn in.
  static const segments = 128;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = background);
    final thin = Paint()
      ..color = grid
      ..strokeWidth = 1;
    for (var i = 0; i <= 4; i++) {
      final x = size.width * i / 4, y = size.height * i / 4;
      canvas
        ..drawLine(Offset(x, 0), Offset(x, size.height), thin)
        ..drawLine(Offset(0, y), Offset(size.width, y), thin);
    }
    canvas.drawLine(Offset(0, size.height), Offset(size.width, 0), thin);
    final path = Path();
    for (var i = 0; i <= segments; i++) {
      final x = i / segments;
      final p = Offset(x * size.width, (1 - curve.at(x)) * size.height);
      i == 0 ? path.moveTo(p.dx, p.dy) : path.lineTo(p.dx, p.dy);
    }
    canvas.drawPath(
      path,
      Paint()
        ..color = line
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2,
    );
  }

  @override
  bool shouldRepaint(PhotoCurvePainter old) =>
      old.curve != curve ||
      old.line != line ||
      old.grid != grid ||
      old.background != background;
}
