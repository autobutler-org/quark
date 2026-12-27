import 'package:flutter/gestures.dart';

/// A vertical drag that gives up the moment a second finger lands.
///
/// The photo viewer closes on a swipe down, and its photo zooms on a pinch.
/// A pinch whose lower finger does the moving crosses the drag's slop before
/// the zoom's, so a plain [VerticalDragGestureRecognizer] would win it and
/// close the viewer mid-pinch (#3358). Rejecting as soon as two pointers are
/// down leaves the pinch to the zoom.
///
/// Once it has won, the drag is the first finger's until that lifts. A second
/// finger landing then is claimed and ignored, so it neither takes the photo
/// over nor turns the page under it (#5723).
class SingleFingerVerticalDragGestureRecognizer
    extends VerticalDragGestureRecognizer {
  /// Creates the recognizer for the [supportedDevices] given.
  SingleFingerVerticalDragGestureRecognizer({
    super.debugOwner,
    super.supportedDevices,
  });

  final Set<int> _pointers = {};
  bool _won = false;

  @override
  void addAllowedPointer(PointerDownEvent event) {
    if (_won) {
      GestureBinding.instance.gestureArena
          .add(event.pointer, this)
          .resolve(GestureDisposition.accepted);
      return;
    }
    super.addAllowedPointer(event);
    _pointers.add(event.pointer);
    if (_pointers.length > 1) resolve(GestureDisposition.rejected);
  }

  @override
  void acceptGesture(int pointer) {
    if (!_pointers.contains(pointer)) return;
    _won = true;
    super.acceptGesture(pointer);
  }

  @override
  void rejectGesture(int pointer) {
    if (_pointers.contains(pointer)) super.rejectGesture(pointer);
  }

  @override
  void handleEvent(PointerEvent event) {
    if (event is PointerUpEvent || event is PointerCancelEvent) {
      _pointers.remove(event.pointer);
    }
    super.handleEvent(event);
  }

  @override
  void didStopTrackingLastPointer(int pointer) {
    _pointers.clear();
    _won = false;
    super.didStopTrackingLastPointer(pointer);
  }
}
