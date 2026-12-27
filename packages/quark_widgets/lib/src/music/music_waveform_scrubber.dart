import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../theme/quark_tokens.dart';
import 'music_waveform_scrubber/waveform_painter.dart';

/// A recording's waveform that is also its progress bar (#4929): the part
/// already played is drawn in the accent, the rest muted, with a thin
/// playhead between them.
///
/// Tapping anywhere on it calls [onSeek] with that moment, and so does
/// dragging along it, all the way. Nobody has to drag: the arrow keys, and a
/// screen reader's increase and decrease, move [step] either way, and the
/// player's own skip buttons still work beside it. Nothing animates, the
/// playhead only moves when [position] does, so it needs nothing for reduced
/// motion.
///
/// [peaks] is the waveform, each from 0 to 1, in order across the whole
/// recording; however many there are, they are fitted to the width. It holds
/// only the drag in progress: [position] and [duration] are the player's.
///
/// Key prefix: `music_waveform` on the waveform.
///
/// ```dart
/// MusicWaveformScrubber(
///   peaks: waveform.peaks!,
///   position: player.value.position,
///   duration: player.value.duration,
///   onSeek: player.seekTo,
/// );
/// ```
class MusicWaveformScrubber extends StatefulWidget {
  /// Creates the waveform with the playhead at [position].
  const MusicWaveformScrubber({
    required this.peaks,
    required this.position,
    required this.duration,
    required this.onSeek,
    this.step = const Duration(seconds: 5),
    super.key,
  });

  /// The waveform's height, larger than the 48dp minimum touch target.
  static const double height = 56;

  /// The waveform, each peak from 0 (silence) to 1 (the loudest), in order.
  final List<double> peaks;

  /// Where playback is.
  final Duration position;

  /// How long the recording is. Nothing seeks while it is zero.
  final Duration duration;

  /// Called with the moment tapped, dragged to, or stepped to.
  final ValueChanged<Duration> onSeek;

  /// How far the arrow keys and a screen reader's increase and decrease
  /// move.
  final Duration step;

  @override
  State<MusicWaveformScrubber> createState() => _MusicWaveformScrubberState();
}

class _MusicWaveformScrubberState extends State<MusicWaveformScrubber> {
  /// Where the finger is, from 0 to 1, while dragging.
  double? _drag;
  bool _focused = false;

  bool get _seekable => widget.duration > Duration.zero;

  double get _played => _seekable
      ? (widget.position.inMicroseconds / widget.duration.inMicroseconds).clamp(
          0.0,
          1.0,
        )
      : 0;

  Duration _at(double fraction) => Duration(
    microseconds: (fraction.clamp(0.0, 1.0) * widget.duration.inMicroseconds)
        .round(),
  );

  Duration _clamp(Duration to) => to < Duration.zero
      ? Duration.zero
      : (to > widget.duration ? widget.duration : to);

  void _seekToX(double x, double width) {
    if (!_seekable || width <= 0) return;
    final fraction = (x / width).clamp(0.0, 1.0);
    setState(() => _drag = fraction);
    widget.onSeek(_at(fraction));
  }

  void _stepBy(Duration delta) {
    if (_seekable) widget.onSeek(_clamp(widget.position + delta));
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final shown = _drag ?? _played;
    return LayoutBuilder(
      builder: (context, constraints) => FocusableActionDetector(
        enabled: _seekable,
        onShowFocusHighlight: (focused) => setState(() => _focused = focused),
        shortcuts: const {
          SingleActivator(LogicalKeyboardKey.arrowLeft): _StepIntent(-1),
          SingleActivator(LogicalKeyboardKey.arrowRight): _StepIntent(1),
        },
        actions: {
          _StepIntent: CallbackAction<_StepIntent>(
            onInvoke: (intent) => _stepBy(widget.step * intent.direction),
          ),
        },
        child: Semantics(
          slider: true,
          label: 'Playback position',
          value: _clock(_at(shown)),
          increasedValue: _seekable
              ? _clock(_clamp(widget.position + widget.step))
              : null,
          decreasedValue: _seekable
              ? _clock(_clamp(widget.position - widget.step))
              : null,
          onIncrease: _seekable ? () => _stepBy(widget.step) : null,
          onDecrease: _seekable ? () => _stepBy(-widget.step) : null,
          child: MouseRegion(
            cursor: _seekable ? SystemMouseCursors.click : MouseCursor.defer,
            child: GestureDetector(
              key: const ValueKey('music_waveform'),
              behavior: HitTestBehavior.opaque,
              // The Semantics above speaks for it, step by step.
              excludeFromSemantics: true,
              onTapUp: (details) {
                _seekToX(details.localPosition.dx, constraints.maxWidth);
                setState(() => _drag = null);
              },
              onHorizontalDragStart: (details) =>
                  _seekToX(details.localPosition.dx, constraints.maxWidth),
              onHorizontalDragUpdate: (details) =>
                  _seekToX(details.localPosition.dx, constraints.maxWidth),
              onHorizontalDragEnd: (_) => setState(() => _drag = null),
              onHorizontalDragCancel: () => setState(() => _drag = null),
              child: SizedBox(
                height: MusicWaveformScrubber.height,
                width: double.infinity,
                child: CustomPaint(
                  painter: WaveformPainter(
                    peaks: widget.peaks,
                    value: shown,
                    playedColor: tokens.primary,
                    restColor: tokens.border,
                    focusColor: _focused ? tokens.focus : null,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Moves the playhead one step in [direction]: -1 back, 1 forward.
class _StepIntent extends Intent {
  const _StepIntent(this.direction);

  final int direction;
}

/// [d] as a clock reads, "1:05" or "1:02:05", for a screen reader.
String _clock(Duration d) {
  final seconds = d.inSeconds;
  final h = seconds ~/ 3600;
  final m = (seconds ~/ 60) % 60;
  final s = (seconds % 60).toString().padLeft(2, '0');
  return h > 0 ? '$h:${m.toString().padLeft(2, '0')}:$s' : '$m:$s';
}
