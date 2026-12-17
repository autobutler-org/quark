import 'package:flutter/rendering.dart';

/// Paints a vertical dashed divider line separating adjacent areas inside
/// `QuarkReaderTips` (#4916).
class ReaderTipsDividerPainter extends CustomPainter {
  /// Creates a vertical dashed divider painter in [color].
  const ReaderTipsDividerPainter({
    required this.color,
    this.strokeWidth = 1.5,
    this.dashLength = 6,
    this.gapLength = 6,
  });

  /// The color of the dashes.
  final Color color;

  /// The line thickness in logical pixels.
  final double strokeWidth;

  /// The length of each dash in logical pixels.
  final double dashLength;

  /// The space between consecutive dashes in logical pixels.
  final double gapLength;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.round;
    final x = size.width / 2;
    final step = dashLength + gapLength;
    for (var y = 0.0; y < size.height; y += step) {
      final end = (y + dashLength).clamp(0.0, size.height);
      canvas.drawLine(Offset(x, y), Offset(x, end), paint);
    }
  }

  @override
  bool shouldRepaint(ReaderTipsDividerPainter oldDelegate) =>
      oldDelegate.color != color ||
      oldDelegate.strokeWidth != strokeWidth ||
      oldDelegate.dashLength != dashLength ||
      oldDelegate.gapLength != gapLength;
}
