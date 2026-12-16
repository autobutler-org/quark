import 'package:material_ui/material_ui.dart';

import '../theme/quark_tokens.dart';
import 'trim_bar/trim_bar_handle.dart';

/// A trim range bar with two draggable handles (start and end), for cutting a
/// clip out of a video or a recording.
///
/// Renders a track with:
/// - A faint track for the parts left out (before start, after end)
/// - A highlighted selected region between start and end, in the theme's
///   primary color
/// - Draggable circular handles at start and end positions
/// - Timestamp labels above each handle
/// - A thin playhead line at [position], drawn under the handles and deaf to
///   touch, so it never covers or steals a drag from a handle (#3431)
///
/// The labels, playhead and track take [foreground], or the theme's
/// foreground when it is null: a bar laid over a video passes the overlay's
/// white, and one on a page (the audio player's, #4930) leaves it.
///
/// The bar holds no range of its own: [start] and [end] come in, and a drag
/// calls [onStartChanged] or [onEndChanged] with the fraction the caller
/// should pass back.
///
/// Key prefixes: `trim_bar_start_handle`, `trim_bar_end_handle` and
/// `trim_bar_playhead`.
///
/// ```dart
/// TrimBar(
///   start: start,
///   end: end,
///   position: position,
///   duration: duration,
///   onStartChanged: (v) => setState(() => start = v),
///   onEndChanged: (v) => setState(() => end = v),
/// )
/// ```
class TrimBar extends StatelessWidget {
  /// Creates a bar selecting [start] to [end] of a clip [duration] long.
  const TrimBar({
    super.key,
    required this.start,
    required this.end,
    this.position = 0.0,
    required this.duration,
    required this.onStartChanged,
    required this.onEndChanged,
    this.foreground,
  });

  /// Where the clip starts, as a 0.0–1.0 fraction of [duration].
  final double start;

  /// Where the clip ends, as a 0.0–1.0 fraction of [duration].
  final double end;

  /// Where playback is, as a 0.0–1.0 fraction of [duration].
  final double position;

  /// How long the whole recording is, which the labels are read from.
  final Duration duration;

  /// Called with the start handle's new fraction while it is dragged. It
  /// never passes [end] less a handle's width.
  final ValueChanged<double> onStartChanged;

  /// Called with the end handle's new fraction while it is dragged. It never
  /// comes before [start] plus a handle's width.
  final ValueChanged<double> onEndChanged;

  /// The color of the labels, the playhead and the track; the theme's
  /// foreground when null.
  final Color? foreground;

  static const _handleSize = TrimBarHandle.size;
  static const _trackHeight = 6.0;
  // Each handle answers touches across a full Material touch target, larger
  // than the circle drawn for it.
  static const _touchSize = TrimBarHandle.touchSize;
  static const _playheadWidth = 2.0;

  // The label sits in a slot above the handle. Reserving the slot (rather than
  // letting the label size itself around the handle) is what keeps the
  // handle's center free to land exactly on the track. The slot is measured
  // from the labels at the current text size, so a large one grows the bar
  // instead of cutting the timestamps off (#2606).
  static const _labelFontSize = 11.0;
  static const _labelPadding = 8.0;
  static const _labelGap = 2.0;

  String _formatMs(int ms) {
    final d = Duration(milliseconds: ms);
    final h = d.inHours;
    final m = d.inMinutes % 60;
    final s = d.inSeconds % 60;
    final tenths = (ms % 1000) ~/ 100;
    if (h > 0) {
      return '${h}h${m.toString().padLeft(2, '0')}m${s.toString().padLeft(2, '0')}s';
    }
    return '${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}.$tenths';
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final primary = tokens.primary;
    final foreground = this.foreground ?? tokens.foreground;
    final totalMs = duration.inMilliseconds;
    final startLabel = _formatMs((start * totalMs).round());
    final endLabel = _formatMs((end * totalMs).round());
    final labelStyle = DefaultTextStyle.of(
      context,
    ).style.merge(TextStyle(color: foreground, fontSize: _labelFontSize));
    final labelSize = _measureLabels(context, labelStyle, [
      startLabel,
      endLabel,
    ]);
    // The shared center line for the handles and the track, measured from the
    // top of the bar. Everything vertical is anchored to it so the handles
    // and the track share a center instead of each being centered on its own.
    final centerY = labelSize.height + _labelGap + _handleSize / 2;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final width = constraints.maxWidth;
          final startX = start * width;
          final endX = end * width;
          // The handles never get closer than one handle width, so the two
          // circles cannot sit on top of each other.
          final minGap = width > 0
              ? (_handleSize / width).clamp(0.01, 1.0)
              : 0.01;

          return SizedBox(
            height: centerY + _touchSize / 2,
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                Positioned(
                  left: 0,
                  right: 0,
                  top: centerY - _trackHeight / 2,
                  child: Container(
                    height: _trackHeight,
                    decoration: BoxDecoration(
                      // The parts left out: a fill, not text.
                      color: foreground.withValues(alpha: 0.24),
                      borderRadius: BorderRadius.circular(_trackHeight / 2),
                    ),
                  ),
                ),
                Positioned(
                  left: startX,
                  width: (endX - startX).clamp(0.0, width),
                  top: centerY - _trackHeight / 2,
                  child: Container(
                    height: _trackHeight,
                    color: primary.withValues(alpha: 0.7),
                  ),
                ),
                Positioned(
                  left: (position.clamp(0.0, 1.0) * width - _playheadWidth / 2)
                      .clamp(0.0, (width - _playheadWidth).clamp(0.0, width)),
                  top: centerY - _handleSize / 2,
                  child: IgnorePointer(
                    child: Container(
                      key: const ValueKey('trim_bar_playhead'),
                      width: _playheadWidth,
                      height: _handleSize,
                      color: foreground,
                    ),
                  ),
                ),
                TrimBarHandle(
                  handleKey: const ValueKey('trim_bar_start_handle'),
                  centerX: startX,
                  width: width,
                  centerY: centerY,
                  labelSize: labelSize,
                  labelStyle: labelStyle,
                  label: startLabel,
                  color: primary,
                  ring: foreground,
                  onDragDelta: (dx) => onStartChanged(
                    ((startX + dx) / width).clamp(
                      0.0,
                      (end - minGap).clamp(0.0, 1.0),
                    ),
                  ),
                ),
                TrimBarHandle(
                  handleKey: const ValueKey('trim_bar_end_handle'),
                  centerX: endX,
                  width: width,
                  centerY: centerY,
                  labelSize: labelSize,
                  labelStyle: labelStyle,
                  label: endLabel,
                  color: primary,
                  ring: foreground,
                  onDragDelta: (dx) => onEndChanged(
                    ((endX + dx) / width).clamp(
                      (start + minGap).clamp(0.0, 1.0),
                      1.0,
                    ),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  /// The slot every label sits in: as tall as one line of [style] at
  /// the current text size, and as wide as the widest of [labels] plus a
  /// little room.
  Size _measureLabels(
    BuildContext context,
    TextStyle style,
    List<String> labels,
  ) {
    var size = Size.zero;
    for (final label in labels) {
      final painter = TextPainter(
        text: TextSpan(text: label, style: style),
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
        maxLines: 1,
      )..layout();
      size = Size(
        size.width > painter.width ? size.width : painter.width,
        size.height > painter.height ? size.height : painter.height,
      );
      painter.dispose();
    }
    return Size(size.width + _labelPadding, size.height);
  }
}
