import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/widgets.dart';

/// Paints `ChapterMarkers`' ticks: one thin bar the full height at each
/// fraction of the width.
class ChapterMarkersPainter extends CustomPainter {
  /// Creates a painter with a tick at each of [fractions], from 0 to 1.
  const ChapterMarkersPainter({required this.fractions, required this.color});

  /// Where each tick goes, as a fraction of the width.
  final List<double> fractions;

  /// The ticks' color.
  final Color color;

  /// How wide each tick is.
  static const double tickWidth = 2;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..color = color;
    for (final fraction in fractions) {
      final x = (fraction * size.width).clamp(0.0, size.width - tickWidth);
      canvas.drawRect(Rect.fromLTWH(x, 0, tickWidth, size.height), paint);
    }
  }

  @override
  bool shouldRepaint(ChapterMarkersPainter oldDelegate) =>
      oldDelegate.color != color ||
      !listEquals(oldDelegate.fractions, fractions);
}
