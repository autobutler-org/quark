import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';

import '../../theme/quark_tokens.dart';

/// A pan recognizer that accepts after one touch slop, matching a scroll
/// view's vertical drag so a handle wins vertical drags over its ancestor
/// scroll view.
class _HandlePanGestureRecognizer extends PanGestureRecognizer {
  _HandlePanGestureRecognizer({super.debugOwner});

  @override
  bool hasSufficientGlobalDistanceToAccept(
    PointerDeviceKind pointerDeviceKind,
    double? deviceTouchSlop,
  ) =>
      globalDistanceMoved.abs() >
      computeHitSlop(pointerDeviceKind, gestureSettings);
}

/// One point's handle in [PhotoCurveEditor]: a dot in a touch-sized square
/// that reports where a drag has reached and a double-tap.
class PhotoCurveHandle extends StatelessWidget {
  /// Creates the handle.
  const PhotoCurveHandle({
    required this.onDrag,
    this.onDragEnd,
    this.onRemove,
    super.key,
  });

  /// The side of the square that takes touches.
  static const hitSize = 32.0;

  /// The dot's diameter.
  static const dotSize = 12.0;

  /// Called as a drag moves, with the finger's global position.
  final ValueChanged<Offset> onDrag;

  /// Called as a drag ends.
  final VoidCallback? onDragEnd;

  /// Called on a double-tap; null when the point cannot be removed.
  final VoidCallback? onRemove;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final gestureSettings = MediaQuery.maybeGestureSettingsOf(context);
    return RawGestureDetector(
      behavior: HitTestBehavior.opaque,
      excludeFromSemantics: true,
      gestures: {
        _HandlePanGestureRecognizer:
            GestureRecognizerFactoryWithHandlers<_HandlePanGestureRecognizer>(
              () => _HandlePanGestureRecognizer(debugOwner: this),
              (instance) {
                instance.dragStartBehavior = DragStartBehavior.down;
                instance.onlyAcceptDragOnThreshold = true;
                instance.onUpdate = (details) => onDrag(details.globalPosition);
                instance.onEnd = onDragEnd == null ? null : (_) => onDragEnd!();
                instance.gestureSettings = gestureSettings;
              },
            ),
        if (onRemove != null)
          DoubleTapGestureRecognizer:
              GestureRecognizerFactoryWithHandlers<DoubleTapGestureRecognizer>(
                () => DoubleTapGestureRecognizer(debugOwner: this),
                (instance) {
                  instance
                    ..onDoubleTap = onRemove
                    ..gestureSettings = gestureSettings;
                },
              ),
      },
      child: SizedBox.square(
        dimension: hitSize,
        child: Center(
          child: Container(
            width: dotSize,
            height: dotSize,
            decoration: BoxDecoration(
              color: tokens.primary,
              shape: BoxShape.circle,
              border: Border.all(color: tokens.card, width: 2),
            ),
          ),
        ),
      ),
    );
  }
}
