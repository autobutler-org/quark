import 'package:material_ui/material_ui.dart';

/// Draws `QuarkBookScrubber`'s track: the part read filled, a tick where
/// each chapter starts, and the thumb at [value]. The track keeps [inset]
/// clear at each end so the thumb fits at 0 and at 1.
class BookScrubberPainter extends CustomPainter {
  /// Creates the painter for a thumb at [value].
  const BookScrubberPainter({
    required this.value,
    required this.ticks,
    required this.trackColor,
    required this.fillColor,
    required this.tickColor,
    required this.thumbColor,
    required this.thumbBorderColor,
  });

  /// The thumb's radius.
  static const double thumbRadius = 12;

  /// How far in from each end the track starts.
  static const double inset = thumbRadius + 4;

  /// Where the thumb is, from 0 to 1.
  final double value;

  /// Where each chapter starts, from 0 to 1.
  final List<double> ticks;

  /// The track's color.
  final Color trackColor;

  /// The color of the part already read.
  final Color fillColor;

  /// The color of the chapter ticks.
  final Color tickColor;

  /// The thumb's color.
  final Color thumbColor;

  /// The ring around the thumb, so it stands out from the fill.
  final Color thumbBorderColor;

  @override
  void paint(Canvas canvas, Size size) {
    final width = size.width - 2 * inset;
    if (width <= 0) return;
    final y = size.height / 2;
    double xAt(double fraction) => inset + fraction.clamp(0.0, 1.0) * width;
    final track = Paint()
      ..color = trackColor
      ..strokeWidth = 6
      ..strokeCap = StrokeCap.round;
    canvas.drawLine(Offset(inset, y), Offset(inset + width, y), track);
    canvas.drawLine(
      Offset(inset, y),
      Offset(xAt(value), y),
      track..color = fillColor,
    );
    final tick = Paint()
      ..color = tickColor
      ..strokeWidth = 2;
    for (final start in ticks) {
      if (start <= 0) continue;
      final x = xAt(start);
      canvas.drawLine(Offset(x, y - 9), Offset(x, y + 9), tick);
    }
    final thumb = Offset(xAt(value), y);
    canvas.drawCircle(
      thumb,
      thumbRadius + 2,
      Paint()..color = thumbBorderColor,
    );
    canvas.drawCircle(thumb, thumbRadius, Paint()..color = thumbColor);
  }

  @override
  bool shouldRepaint(BookScrubberPainter old) =>
      old.value != value ||
      old.ticks != ticks ||
      old.trackColor != trackColor ||
      old.fillColor != fillColor ||
      old.tickColor != tickColor ||
      old.thumbColor != thumbColor ||
      old.thumbBorderColor != thumbBorderColor;
}
