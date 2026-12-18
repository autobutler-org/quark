import 'package:material_ui/material_ui.dart';

import '../../models/reading_ruler.dart';

/// Paints the visual overlay of `QuarkReadingRuler` for one [band] rectangle:
/// either a translucent tinted band over [band] ([ReadingRulerStyle.tinted])
/// or a dimming veil everywhere outside [band] ([ReadingRulerStyle.dimmed]),
/// framed by crisp top and bottom hairlines.
class ReadingRulerPainter extends CustomPainter {
  /// Creates a painter for [band].
  const ReadingRulerPainter({
    required this.band,
    required this.style,
    required this.bandColor,
    required this.borderColor,
    required this.dimScrimColor,
  });

  /// The active band's bounds in viewport coordinates.
  final Rect band;

  /// Whether to tint [band] or dim everything outside it.
  final ReadingRulerStyle style;

  /// Fill color for [ReadingRulerStyle.tinted].
  final Color bandColor;

  /// Top and bottom edge accent color.
  final Color borderColor;

  /// Veil color painted outside [band] for [ReadingRulerStyle.dimmed].
  final Color dimScrimColor;

  @override
  void paint(Canvas canvas, Size size) {
    if (style == ReadingRulerStyle.tinted) {
      canvas.drawRect(band, Paint()..color = bandColor);
    } else {
      final path = Path()
        ..addRect(Offset.zero & size)
        ..addRect(band)
        ..fillType = PathFillType.evenOdd;
      canvas.drawPath(path, Paint()..color = dimScrimColor);
    }

    final edgePaint = Paint()
      ..color = borderColor
      ..strokeWidth = 1.5;
    canvas.drawLine(
      Offset(band.left, band.top),
      Offset(band.right, band.top),
      edgePaint,
    );
    canvas.drawLine(
      Offset(band.left, band.bottom),
      Offset(band.right, band.bottom),
      edgePaint,
    );
  }

  @override
  bool shouldRepaint(ReadingRulerPainter oldDelegate) =>
      oldDelegate.band != band ||
      oldDelegate.style != style ||
      oldDelegate.bandColor != bandColor ||
      oldDelegate.borderColor != borderColor ||
      oldDelegate.dimScrimColor != dimScrimColor;
}
