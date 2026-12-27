import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../theme/quark_tokens.dart';
import '../theme/reduce_motion.dart';
import 'live_frame_strip/live_frame_step_button.dart';

/// The strip of frames a person drags through to pick a Live Photo's key
/// photo, the frame shown in place of the camera's still (#4159).
///
/// It holds no choice of its own. The clip's [duration] and [frameCount]
/// come in with the handle's [position], the current key photo's
/// [keyPosition] and the camera still's [originalPosition], and every move
/// goes back out snapped to a whole frame: [onScrub] while a finger drags,
/// [onScrubEnd] when it lifts or a tap lands, and [onStep] from the Previous
/// frame and Next frame buttons and the arrow keys. Enter calls [onSubmit],
/// the caller's Make key photo.
///
/// The strip shows `floor(width / 40)` evenly spaced frames, each from
/// [tileBuilder], cropped to fill. A tile whose builder returns null is
/// still loading and shows as a skeleton; one that arrives fades in. While
/// [isLoading] every tile is a skeleton and nothing can be moved, and
/// [enabled] false locks it all, as while a choice is being saved.
///
/// A small dot under the strip marks the key photo and a hollow one the
/// camera's still. While a finger drags, a larger copy of the strip's frame
/// under the handle shows above it. On iOS and Android the handle ticks at each frame
/// it crosses and harder at either marker.
///
/// For a keyboard or a screen reader the strip is one slider: Left and Right
/// move a frame, with Shift ten, and Home and End go to the ends. Its value
/// reads "Frame 34 of 90, 1.1 seconds".
///
/// Motion is opacity only (the tiles, the preview tile) and the step
/// buttons' press, each 150 ms; under reduced motion none of it moves.
///
/// Key prefixes: `live_key_photo_strip` on the slider, `live_key_photo_prev`
/// and `live_key_photo_next` on the step buttons.
///
/// ```dart
/// LiveFrameStrip(
///   duration: clip.duration,
///   frameCount: clip.frameCount,
///   position: handle,
///   keyPosition: keyFrame?.offset,
///   tileBuilder: (context, index, count) => tiles[index],
///   onScrub: controller.scrubTo,
///   onScrubEnd: controller.scrubTo,
///   onStep: controller.step,
///   onSubmit: controller.save,
/// );
/// ```
class LiveFrameStrip extends StatefulWidget {
  /// Creates the strip.
  const LiveFrameStrip({
    required this.duration,
    required this.frameCount,
    required this.position,
    required this.tileBuilder,
    required this.onScrub,
    required this.onScrubEnd,
    required this.onStep,
    this.keyPosition,
    this.originalPosition,
    this.onSubmit,
    this.isLoading = false,
    this.enabled = true,
    super.key,
  });

  /// The strip's height.
  static const double stripHeight = 56;

  /// How wide each frame of the strip is, at most.
  static const double tileWidth = 40;

  /// How wide the strip and its buttons grow, at most.
  static const double maxWidth = 640;

  /// The clip's length.
  final Duration duration;

  /// How many frames the clip holds. The handle snaps to these.
  final int frameCount;

  /// Where the handle is.
  final Duration position;

  /// The current key photo, marked by a dot. Null leaves the dot out.
  final Duration? keyPosition;

  /// The camera's still, marked by a hollow dot. Null leaves it out.
  final Duration? originalPosition;

  /// The picture of tile [index] of [count], evenly spaced over the clip,
  /// or null while it loads.
  final Widget? Function(BuildContext context, int index, int count)
  tileBuilder;

  /// Called as a finger drags, with the frame under it.
  final ValueChanged<Duration> onScrub;

  /// Called with the frame where a drag ended or a tap landed.
  final ValueChanged<Duration> onScrubEnd;

  /// Called with -1 or 1 from the step buttons and arrows, or -10 or 10 with
  /// Shift held.
  final ValueChanged<int> onStep;

  /// Called on Enter. Null leaves Enter alone.
  final VoidCallback? onSubmit;

  /// Whether the clip is still loading: skeleton tiles, nothing movable.
  final bool isLoading;

  /// Whether the strip can be moved at all.
  final bool enabled;

  /// The time of frame [index] of a clip of [duration] in [frameCount]
  /// frames.
  static Duration timeOfFrame(int index, Duration duration, int frameCount) =>
      frameCount <= 0 ? Duration.zero : duration * (index / frameCount);

  /// The frame nearest [at] in a clip of [duration] in [frameCount] frames.
  static int frameAt(Duration at, Duration duration, int frameCount) {
    if (frameCount <= 1 || duration <= Duration.zero) return 0;
    final frame = (at.inMicroseconds * frameCount / duration.inMicroseconds)
        .round();
    return frame.clamp(0, frameCount - 1);
  }

  @override
  State<LiveFrameStrip> createState() => _LiveFrameStripState();
}

class _LiveFrameStripState extends State<LiveFrameStrip> {
  final _focus = FocusNode(debugLabel: 'live_key_photo_strip');
  bool _dragging = false;
  int? _lastFrame;
  DateTime _lastTick = DateTime.fromMillisecondsSinceEpoch(0);

  bool get _movable => widget.enabled && !widget.isLoading;

  int get _frame => LiveFrameStrip.frameAt(
    widget.position,
    widget.duration,
    widget.frameCount,
  );

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  Duration _snapped(double dx, double width) {
    final fraction = width <= 0 ? 0.0 : (dx / width).clamp(0.0, 1.0);
    final frame = LiveFrameStrip.frameAt(
      widget.duration * fraction,
      widget.duration,
      widget.frameCount,
    );
    _tick(frame);
    return LiveFrameStrip.timeOfFrame(
      frame,
      widget.duration,
      widget.frameCount,
    );
  }

  /// A selection tick as the handle crosses a frame, at most once per 16 ms,
  /// and a harder one on either marker. Only phones have the motor for it.
  void _tick(int frame) {
    final last = _lastFrame;
    _lastFrame = frame;
    if (last == null || last == frame) return;
    if (defaultTargetPlatform != TargetPlatform.iOS &&
        defaultTargetPlatform != TargetPlatform.android) {
      return;
    }
    final now = DateTime.now();
    if (now.difference(_lastTick) < const Duration(milliseconds: 16)) return;
    _lastTick = now;
    final markers = [widget.keyPosition, widget.originalPosition]
        .whereType<Duration>()
        .map(
          (m) => LiveFrameStrip.frameAt(m, widget.duration, widget.frameCount),
        );
    final crossed = markers.any(
      (m) => (last < m && frame >= m) || (last > m && frame <= m),
    );
    crossed ? HapticFeedback.mediumImpact() : HapticFeedback.selectionClick();
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (!_movable || event is KeyUpEvent) return KeyEventResult.ignored;
    final shift = HardwareKeyboard.instance.isShiftPressed;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.arrowLeft) {
      widget.onStep(shift ? -10 : -1);
    } else if (key == LogicalKeyboardKey.arrowRight) {
      widget.onStep(shift ? 10 : 1);
    } else if (key == LogicalKeyboardKey.home) {
      widget.onScrubEnd(Duration.zero);
    } else if (key == LogicalKeyboardKey.end) {
      widget.onScrubEnd(
        LiveFrameStrip.timeOfFrame(
          widget.frameCount - 1,
          widget.duration,
          widget.frameCount,
        ),
      );
    } else if ((key == LogicalKeyboardKey.enter ||
            key == LogicalKeyboardKey.numpadEnter) &&
        widget.onSubmit != null) {
      widget.onSubmit!();
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  String _valueOf(int frame) {
    final seconds =
        LiveFrameStrip.timeOfFrame(
          frame,
          widget.duration,
          widget.frameCount,
        ).inMilliseconds /
        1000;
    return 'Frame ${frame + 1} of ${widget.frameCount}, '
        '${seconds.toStringAsFixed(1)} seconds';
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final still = reduceMotionOf(context);
    final fade = still ? Duration.zero : const Duration(milliseconds: 150);
    final dark = Theme.of(context).brightness == Brightness.dark;
    final outline = (dark ? Colors.white : Colors.black).withValues(alpha: 0.1);
    final movable = _movable;
    final frame = _frame;
    final last = widget.frameCount - 1;
    const previewHeight = LiveFrameStrip.stripHeight * 1.25;
    const previewWidth = LiveFrameStrip.tileWidth * 1.25;

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: LiveFrameStrip.maxWidth),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              LiveFrameStepButton(
                key: const ValueKey('live_key_photo_prev'),
                icon: QuarkIcons.chevron_left,
                tooltip: 'Previous frame',
                onPressed: movable && frame > 0
                    ? () => widget.onStep(-1)
                    : null,
              ),
              Expanded(
                child: Semantics(
                  key: const ValueKey('live_key_photo_strip'),
                  slider: true,
                  enabled: movable,
                  label: 'Key photo',
                  value: _valueOf(frame),
                  increasedValue: frame < last ? _valueOf(frame + 1) : null,
                  decreasedValue: frame > 0 ? _valueOf(frame - 1) : null,
                  onIncrease: movable && frame < last
                      ? () => widget.onStep(1)
                      : null,
                  onDecrease: movable && frame > 0
                      ? () => widget.onStep(-1)
                      : null,
                  child: Focus(
                    focusNode: _focus,
                    canRequestFocus: movable,
                    onKeyEvent: _onKey,
                    child: LayoutBuilder(
                      builder: (context, constraints) {
                        final width = constraints.maxWidth;
                        final count = (width / LiveFrameStrip.tileWidth)
                            .floor()
                            .clamp(1, 1 << 16);
                        double xOf(Duration at) =>
                            widget.duration <= Duration.zero
                            ? 0
                            : (at.inMicroseconds /
                                          widget.duration.inMicroseconds)
                                      .clamp(0.0, 1.0) *
                                  width;
                        final handleX = xOf(
                          LiveFrameStrip.timeOfFrame(
                            frame,
                            widget.duration,
                            widget.frameCount,
                          ),
                        );
                        final keyPosition = widget.keyPosition;
                        final originalPosition = widget.originalPosition;
                        final previewTile = widget.isLoading
                            ? null
                            : widget.tileBuilder(
                                context,
                                ((handleX / width) * count).floor().clamp(
                                  0,
                                  count - 1,
                                ),
                                count,
                              );
                        return MouseRegion(
                          cursor: movable
                              ? SystemMouseCursors.click
                              : MouseCursor.defer,
                          child: GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTapDown: movable
                                ? (d) {
                                    _focus.requestFocus();
                                    widget.onScrub(
                                      _snapped(d.localPosition.dx, width),
                                    );
                                  }
                                : null,
                            onTapUp: movable
                                ? (d) => widget.onScrubEnd(
                                    _snapped(d.localPosition.dx, width),
                                  )
                                : null,
                            onHorizontalDragStart: movable
                                ? (d) {
                                    setState(() => _dragging = true);
                                    widget.onScrub(
                                      _snapped(d.localPosition.dx, width),
                                    );
                                  }
                                : null,
                            onHorizontalDragUpdate: movable
                                ? (d) => widget.onScrub(
                                    _snapped(d.localPosition.dx, width),
                                  )
                                : null,
                            onHorizontalDragEnd: movable
                                ? (_) {
                                    setState(() => _dragging = false);
                                    widget.onScrubEnd(widget.position);
                                  }
                                : null,
                            onHorizontalDragCancel: () =>
                                setState(() => _dragging = false),
                            child: SizedBox(
                              height:
                                  previewHeight +
                                  8 +
                                  LiveFrameStrip.stripHeight +
                                  12,
                              child: Stack(
                                clipBehavior: Clip.none,
                                children: [
                                  Positioned(
                                    left: 0,
                                    right: 0,
                                    top: previewHeight + 8,
                                    height: LiveFrameStrip.stripHeight,
                                    child: ClipRRect(
                                      borderRadius: BorderRadius.circular(8),
                                      child: Row(
                                        children: [
                                          for (final (i, tile) in [
                                            for (var i = 0; i < count; i++)
                                              (
                                                i,
                                                widget.isLoading
                                                    ? null
                                                    : widget.tileBuilder(
                                                        context,
                                                        i,
                                                        count,
                                                      ),
                                              ),
                                          ])
                                            Expanded(
                                              child: DecoratedBox(
                                                position: DecorationPosition
                                                    .foreground,
                                                decoration: BoxDecoration(
                                                  border: Border.all(
                                                    color: outline,
                                                  ),
                                                ),
                                                child: ColoredBox(
                                                  color: tokens.input,
                                                  child: AnimatedSwitcher(
                                                    duration: fade,
                                                    switchInCurve:
                                                        Curves.easeOut,
                                                    child: SizedBox.expand(
                                                      key: ValueKey(
                                                        'tile_${i}_${tile != null}',
                                                      ),
                                                      child: tile == null
                                                          ? null
                                                          : FittedBox(
                                                              fit: BoxFit.cover,
                                                              clipBehavior:
                                                                  Clip.hardEdge,
                                                              child: tile,
                                                            ),
                                                    ),
                                                  ),
                                                ),
                                              ),
                                            ),
                                        ],
                                      ),
                                    ),
                                  ),
                                  if (!widget.isLoading)
                                    Positioned(
                                      left: handleX - 2,
                                      top: previewHeight + 8,
                                      width: 4,
                                      height: LiveFrameStrip.stripHeight,
                                      child: DecoratedBox(
                                        decoration: BoxDecoration(
                                          // Drawn on frames of a photograph, so
                                          // fixed white with a dark rim rather
                                          // than a theme color.
                                          color: Colors.white,
                                          border: Border.all(
                                            color: Colors.black54,
                                          ),
                                          borderRadius: BorderRadius.circular(
                                            2,
                                          ),
                                        ),
                                      ),
                                    ),
                                  Positioned(
                                    left: (handleX - previewWidth / 2).clamp(
                                      0,
                                      (width - previewWidth).clamp(0, width),
                                    ),
                                    top: 0,
                                    width: previewWidth,
                                    height: previewHeight,
                                    child: IgnorePointer(
                                      child: AnimatedOpacity(
                                        opacity:
                                            _dragging && previewTile != null
                                            ? 1
                                            : 0,
                                        duration: fade,
                                        curve: Curves.easeOut,
                                        child: ClipRRect(
                                          borderRadius: BorderRadius.circular(
                                            6,
                                          ),
                                          child: DecoratedBox(
                                            position:
                                                DecorationPosition.foreground,
                                            decoration: BoxDecoration(
                                              border: Border.all(
                                                color: Colors.white,
                                                width: 2,
                                              ),
                                              borderRadius:
                                                  BorderRadius.circular(6),
                                            ),
                                            child: FittedBox(
                                              fit: BoxFit.cover,
                                              clipBehavior: Clip.hardEdge,
                                              child: previewTile,
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                  if (keyPosition != null)
                                    Positioned(
                                      key: const ValueKey(
                                        'live_key_photo_key_marker',
                                      ),
                                      left: xOf(keyPosition) - 3,
                                      top:
                                          previewHeight +
                                          8 +
                                          LiveFrameStrip.stripHeight +
                                          4,
                                      width: 6,
                                      height: 6,
                                      child: DecoratedBox(
                                        decoration: BoxDecoration(
                                          color: tokens.primary,
                                          shape: BoxShape.circle,
                                        ),
                                      ),
                                    ),
                                  if (originalPosition != null)
                                    Positioned(
                                      key: const ValueKey(
                                        'live_key_photo_original_marker',
                                      ),
                                      left: xOf(originalPosition) - 3,
                                      top:
                                          previewHeight +
                                          8 +
                                          LiveFrameStrip.stripHeight +
                                          4,
                                      width: 6,
                                      height: 6,
                                      child: DecoratedBox(
                                        decoration: BoxDecoration(
                                          shape: BoxShape.circle,
                                          border: Border.all(
                                            color:
                                                LiveFrameStrip.frameAt(
                                                      originalPosition,
                                                      widget.duration,
                                                      widget.frameCount,
                                                    ) ==
                                                    frame
                                                ? tokens.primary
                                                : tokens.mutedForeground,
                                            width: 1.5,
                                          ),
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                ),
              ),
              LiveFrameStepButton(
                key: const ValueKey('live_key_photo_next'),
                icon: QuarkIcons.chevron_right,
                tooltip: 'Next frame',
                onPressed: movable && frame < last
                    ? () => widget.onStep(1)
                    : null,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
