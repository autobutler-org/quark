import 'dart:math' as math;

import 'package:flutter/rendering.dart';

/// Paints a circular progress ring for `QuarkReadingGoalRing`: a full track
/// circle in [trackColor] with a clockwise arc in [fillColor] starting at
/// twelve o'clock and sweeping [progress] of the circle (#4919).
class GoalRingPainter extends CustomPainter {
  /// Creates a ring painter for [progress] in `0.0..1.0`.
  const GoalRingPainter({
    required this.progress,
    required this.fillColor,
    required this.trackColor,
    required this.strokeWidth,
  });

  /// Fraction of the ring filled, from `0.0` (empty) to `1.0` (full).
  final double progress;

  /// Stroke color for the filled progress arc.
  final Color fillColor;

  /// Stroke color for the background track circle.
  final Color trackColor;

  /// Thickness of both the track and the progress arc in logical pixels.
  final double strokeWidth;

  @override
  void paint(Canvas canvas, Size size) {
    final extent = size.shortestSide;
    final radius = (extent - strokeWidth) / 2;
    if (radius <= 0) return;

    final center = size.center(Offset.zero);
    canvas.drawCircle(
      center,
      radius,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = strokeWidth
        ..color = trackColor,
    );

    final clamped = progress.clamp(0.0, 1.0);
    if (clamped <= 0) return;

    final rect = Rect.fromCircle(center: center, radius: radius);
    canvas.drawArc(
      rect,
      -math.pi / 2,
      2 * math.pi * clamped,
      false,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = strokeWidth
        ..strokeCap = StrokeCap.round
        ..color = fillColor,
    );
  }

  @override
  bool shouldRepaint(GoalRingPainter oldDelegate) =>
      oldDelegate.progress != progress ||
      oldDelegate.fillColor != fillColor ||
      oldDelegate.trackColor != trackColor ||
      oldDelegate.strokeWidth != strokeWidth;
}
