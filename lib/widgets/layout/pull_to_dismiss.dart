import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/physics.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/utils/image_viewer_config.dart';
import 'package:quark/widgets/image_viewer/photo_pull.dart';
import 'package:quark/widgets/image_viewer/single_finger_vertical_drag.dart';
import 'package:quark_widgets/quark_widgets.dart' show reduceMotionOf;

/// Lets a swipe down pull [child] after the finger and close the page it is
/// on, the way the photo viewer does (#5723, #5729).
///
/// The child follows the finger, shrinking a little, and [onSwipeDown] closes
/// the page once it has gone far or fast enough; let go before that, or
/// flicked back up, it springs home. [pull] reports how far it has gone, for
/// the bars and the backdrop to fade with. Whatever is stacked over this
/// widget rather than inside it, such as a player's controls, keeps its own
/// drags and never starts a pull.
///
/// Only a finger or a pen pulls, never a mouse, and only one finger: a second
/// leaves the gesture to a pinch. A swipe that starts in the strip along the
/// top of the screen where the system's own bars are pulled in is left to the
/// system.
///
/// Only a transform changes while the finger moves; [child] is not rebuilt.
/// Under reduced motion the child still follows the finger, but does not
/// shrink, spring or slide away.
///
/// ```dart
/// PullToDismiss(onSwipeDown: close, pull: pull, child: picture)
/// ```
class PullToDismiss extends StatefulWidget {
  /// What the finger pulls.
  final Widget child;

  /// Called when a swipe down asks to close the page; null turns it off.
  final VoidCallback? onSwipeDown;

  /// Called when a swipe up asks for more about the child; null turns it off.
  final VoidCallback? onSwipeUp;

  /// Called when a swipe down asks to close a panel open beside the child.
  /// While this is set the swipe is the panel's, the child stays put, and
  /// [onSwipeDown] waits its turn.
  final VoidCallback? onDismissInfo;

  /// Told how far the child has been pulled down; null when nothing fades
  /// with it.
  final ValueNotifier<PhotoPull>? pull;

  /// Creates a pull around [child].
  const PullToDismiss({
    super.key,
    required this.child,
    this.onSwipeDown,
    this.onSwipeUp,
    this.onDismissInfo,
    this.pull,
  });

  @override
  State<PullToDismiss> createState() => _PullToDismissState();
}

class _PullToDismissState extends State<PullToDismiss>
    with SingleTickerProviderStateMixin {
  /// Where the child is, from its place at rest.
  final _offset = ValueNotifier<Offset>(Offset.zero);

  /// Where the finger took hold: the child shrinks around it, so it never
  /// slides out from under the finger.
  Offset _grip = Offset.zero;

  /// Where the finger, and the child, were when the drag began.
  Offset _dragStart = Offset.zero;
  Offset _offsetAtStart = Offset.zero;

  /// Set when the system took the touch away, which is not a finger lifting.
  bool _interrupted = false;

  /// Whether the finger last down landed where the system's bars are pulled in
  /// from, and whether the drag under way started there. Full screen on
  /// Android, such a swipe reaches the app as well as showing the bars.
  bool _landedOnEdge = false;
  bool _isSystemSwipe = false;

  /// Runs the child home (1 to 0) or away (0 to 1).
  late final _motion = AnimationController.unbounded(vsync: this)
    ..addListener(_onMotion);
  Offset _motionFrom = Offset.zero;
  Offset _leaveBy = Offset.zero;
  bool _leaving = false;

  @override
  void dispose() {
    _motion.dispose();
    _offset.dispose();
    super.dispose();
  }

  void _moveTo(Offset offset, {double leaving = 0}) {
    _offset.value = offset;
    widget.pull?.value = (down: _downOf(offset), leaving: leaving);
  }

  static double _downOf(Offset offset) =>
      (offset.dy / ImageViewerConfig.dismissFadeDistance).clamp(0.0, 1.0);

  void _onMotion() {
    final t = _motion.value;
    _leaving
        ? _moveTo(_motionFrom + _leaveBy * t, leaving: t.clamp(0.0, 1.0))
        : _moveTo(_motionFrom * t);
  }

  void _onDragStart(DragStartDetails details) {
    // Caught on its way home, the child carries on from where it is.
    if (_leaving) return;
    _isSystemSwipe = _landedOnEdge;
    if (_isSystemSwipe) return;
    _motion.stop();
    _interrupted = false;
    _dragStart = details.globalPosition;
    _offsetAtStart = _offset.value;
    if (_offsetAtStart == Offset.zero) _grip = details.localPosition;
  }

  void _onDragUpdate(DragUpdateDetails details) {
    if (_leaving || _isSystemSwipe) return;
    final by = _offsetAtStart + details.globalPosition - _dragStart;
    if (by.dy <= 0) {
      _moveTo(
        widget.onSwipeUp == null
            ? Offset.zero
            : Offset(0, by.dy * ImageViewerConfig.swipeUpFollow),
      );
      return;
    }
    if (widget.onDismissInfo != null || widget.onSwipeDown == null) return;
    // Sideways movement comes in over the first stretch, so a child pulled
    // back up through its place does not jump across.
    final sideways = (by.dy / ImageViewerConfig.dismissDragDistance).clamp(
      0.0,
      1.0,
    );
    _moveTo(Offset(by.dx * sideways, by.dy));
  }

  void _onDragEnd(DragEndDetails details) {
    if (_leaving || _isSystemSwipe) return;
    final moved = _offsetAtStart.dy + details.globalPosition.dy - _dragStart.dy;
    final velocity = details.primaryVelocity ?? 0;
    if (_interrupted) {
      _springHome(0);
    } else if (_asksFor(
      moved,
      velocity,
      widget.onDismissInfo == null
          ? ImageViewerConfig.dismissDragDistance
          : ImageViewerConfig.infoDragDistance,
    )) {
      final onDismissInfo = widget.onDismissInfo;
      if (onDismissInfo != null) {
        onDismissInfo();
        _springHome(0);
      } else if (widget.onSwipeDown case final onSwipeDown?) {
        _leave(onSwipeDown, velocity);
      }
    } else {
      if (_asksFor(-moved, -velocity, ImageViewerConfig.infoDragDistance)) {
        widget.onSwipeUp?.call();
      }
      _springHome(velocity);
    }
  }

  /// Whether a drag that ended [moved] along its way, at [velocity] along it,
  /// means it: far enough with the finger at rest, or a flick. One that was
  /// already heading back does not.
  bool _asksFor(double moved, double velocity, double distance) =>
      (moved >= distance &&
          velocity > -ImageViewerConfig.dismissCancelVelocity) ||
      (moved >= ImageViewerConfig.flingMinDistance &&
          velocity >= ImageViewerConfig.dismissFlingVelocity);

  /// Brings the child back to its place, starting at the finger's [velocity].
  void _springHome(double velocity) {
    _leaving = false;
    _motionFrom = _offset.value;
    if (_motionFrom.dy.abs() < 1 || reduceMotionOf(context)) {
      _motion.stop();
      _moveTo(Offset.zero);
      return;
    }
    // At most as fast as covers the distance in a twentieth of a second, so a
    // hard flick from close to home does not throw the child past it.
    _motion.animateWith(
      SpringSimulation(
        SpringDescription.withDampingRatio(
          mass: 1,
          stiffness: ImageViewerConfig.springBackStiffness,
        ),
        1,
        0,
        (velocity / _motionFrom.dy).clamp(-20.0, 20.0),
        snapToEnd: true,
      ),
    );
  }

  /// Asks to close with the child where the finger left it, and lets it slide
  /// on and fade out while the route's own transition runs over the top.
  void _leave(VoidCallback close, double velocity) {
    final reduce = reduceMotionOf(context);
    _leaving = true;
    _motionFrom = _offset.value;
    final seconds =
        ImageViewerConfig.dismissLeaveDuration.inMicroseconds /
        Duration.microsecondsPerSecond;
    _leaveBy = reduce
        ? Offset.zero
        : Offset(
            0,
            math.max(
              ImageViewerConfig.dismissLeaveDistance,
              velocity * seconds,
            ),
          );
    _motion.value = 0;
    _motion
        .animateTo(
          1,
          duration: ImageViewerConfig.dismissLeaveDuration,
          curve: Curves.easeOut,
        )
        .whenComplete(() {
          // Still the page on top: whoever was asked did not close it, so the
          // photo comes back rather than leave an empty screen.
          if (mounted && (ModalRoute.of(context)?.isCurrent ?? true)) {
            _springHome(0);
          }
        });
    close();
  }

  @override
  Widget build(BuildContext context) {
    final swipes =
        widget.onSwipeDown != null ||
        widget.onSwipeUp != null ||
        widget.onDismissInfo != null;
    final reduce = reduceMotionOf(context);
    return Listener(
      onPointerDown: (event) => _landedOnEdge =
          event.position.dy < MediaQuery.systemGestureInsetsOf(context).top,
      // Runs before the drag hears of it, so its end can tell the two apart.
      onPointerCancel: (_) => _interrupted = true,
      child: RawGestureDetector(
        gestures: {
          if (swipes)
            SingleFingerVerticalDragGestureRecognizer:
                GestureRecognizerFactoryWithHandlers<
                  SingleFingerVerticalDragGestureRecognizer
                >(
                  // Only a finger or a pen pulls.
                  () => SingleFingerVerticalDragGestureRecognizer(
                    debugOwner: this,
                    supportedDevices: const {
                      PointerDeviceKind.touch,
                      PointerDeviceKind.stylus,
                      PointerDeviceKind.invertedStylus,
                      PointerDeviceKind.unknown,
                    },
                  ),
                  (drag) => drag
                    ..onStart = _onDragStart
                    ..onUpdate = _onDragUpdate
                    ..onEnd = _onDragEnd,
                ),
        },
        child: ListenableBuilder(
          listenable: Listenable.merge([_offset, widget.pull]),
          builder: (_, child) {
            final offset = _offset.value;
            final scale = reduce
                ? 1.0
                : 1 - (1 - ImageViewerConfig.dismissMinScale) * _downOf(offset);
            final held = _grip + offset;
            return Opacity(
              opacity: _leaving && !reduce ? 1 - _motion.value.clamp(0, 1) : 1,
              child: Transform(
                transform: Matrix4.translationValues(held.dx, held.dy, 0)
                  ..multiply(Matrix4.diagonal3Values(scale, scale, 1))
                  ..multiply(
                    Matrix4.translationValues(-_grip.dx, -_grip.dy, 0),
                  ),
                child: child,
              ),
            );
          },
          child: widget.child,
        ),
      ),
    );
  }
}
