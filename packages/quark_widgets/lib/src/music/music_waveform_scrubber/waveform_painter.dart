import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

/// Draws `MusicWaveformScrubber`'s waveform: one rounded bar per
/// [barWidth] plus [gap] of width, each as tall as the loudest of the peaks
/// it covers, filled with [playedColor] up to [value] and [restColor] after,
/// and a thin playhead at [value]. However many peaks there are, the bars
/// fit the width: several peaks share a bar on a narrow screen, and on a
/// wide one a peak spans several bars.
class WaveformPainter extends CustomPainter {
  /// Creates the painter for a playhead at [value].
  const WaveformPainter({
    required this.peaks,
    required this.value,
    required this.playedColor,
    required this.restColor,
    this.focusColor,
  });

  /// Each bar's width.
  static const double barWidth = 3;

  /// The space between two bars.
  static const double gap = 2;

  /// The shortest a bar is drawn, so silence still shows where the
  /// recording is.
  static const double minBarHeight = 2;

  /// The waveform, each peak from 0 to 1, in order.
  final List<double> peaks;

  /// Where the playhead is, from 0 to 1.
  final double value;

  /// The color of the part already played, and of the playhead.
  final Color playedColor;

  /// The color of the part still to play.
  final Color restColor;

  /// The outline drawn round the waveform while it has keyboard focus, or
  /// null for none.
  final Color? focusColor;

  /// How many bars fit [width].
  static int barsFor(double width) =>
      math.max(1, ((width + gap) / (barWidth + gap)).floor());

  /// The height, from 0 to 1, of bar [bar] of [bars] over [peaks].
  static double barPeak(List<double> peaks, int bar, int bars) {
    if (peaks.isEmpty) return 0;
    final from = bar * peaks.length ~/ bars;
    final to = math.max(from + 1, (bar + 1) * peaks.length ~/ bars);
    var peak = 0.0;
    for (var i = from; i < to && i < peaks.length; i++) {
      peak = math.max(peak, peaks[i]);
    }
    return peak.clamp(0.0, 1.0);
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 0 || size.height <= 0) return;
    final bars = barsFor(size.width);
    final step = size.width / bars;
    final playedX = value.clamp(0.0, 1.0) * size.width;
    final played = Paint()..color = playedColor;
    final rest = Paint()..color = restColor;
    final mid = size.height / 2;
    for (var bar = 0; bar < bars; bar++) {
      final height = math.max(
        minBarHeight,
        barPeak(peaks, bar, bars) * size.height,
      );
      final left = bar * step + (step - barWidth) / 2;
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(left, mid - height / 2, barWidth, height),
          const Radius.circular(barWidth / 2),
        ),
        left + barWidth / 2 <= playedX ? played : rest,
      );
    }
    canvas.drawRect(
      Rect.fromLTWH(
        (playedX - 1).clamp(0.0, size.width - 2),
        0,
        2,
        size.height,
      ),
      played,
    );
    final focus = focusColor;
    if (focus != null) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(Offset.zero & size, const Radius.circular(6)),
        Paint()
          ..color = focus
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2,
      );
    }
  }

  @override
  bool shouldRepaint(WaveformPainter oldDelegate) =>
      oldDelegate.value != value ||
      !identical(oldDelegate.peaks, peaks) ||
      oldDelegate.playedColor != playedColor ||
      oldDelegate.restColor != restColor ||
      oldDelegate.focusColor != focusColor;
}
