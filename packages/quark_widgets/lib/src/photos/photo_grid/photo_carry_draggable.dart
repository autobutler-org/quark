import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';

import '../../models/photo_carry.dart';

/// A [Draggable] for photos that a mouse starts, and that can be called off.
///
/// A finger never starts it, so touch keeps scrolling and selecting. It waits
/// for [slop] of movement, since a plain [Draggable] takes a mouse after a
/// single pixel and would turn a slightly shaky click into a drag.
///
/// [onDrag] is handed the running drag, whose `cancel` ends it as if it had
/// been let go over nothing.
class PhotoCarryDraggable extends Draggable<PhotoCarry> {
  /// Creates a draggable around [child].
  const PhotoCarryDraggable({
    required this.canLift,
    required this.onDrag,
    required super.data,
    required super.feedback,
    required super.child,
    this.anyDevice = false,
    super.dragAnchorStrategy,
    super.onDragEnd,
    super.key,
  });

  /// How far the pointer moves before the photo lifts.
  static const double slop = 6;

  /// Whether the pointer that went down may lift the photo. Read once, when
  /// the widget is first built.
  final bool Function(PointerDownEvent event) canLift;

  /// Called with the drag as it starts. Read once, when the widget is first
  /// built.
  final ValueChanged<Drag> onDrag;

  /// Whether a finger or a pen lifts the photo as well as a mouse.
  final bool anyDevice;

  @override
  MultiDragGestureRecognizer createRecognizer(
    GestureMultiDragStartCallback onStart,
  ) => _CarryRecognizer(
    canLift: canLift,
    supportedDevices: anyDevice ? null : const {PointerDeviceKind.mouse},
  )..onStart = (position) => cancelable(onStart(position), onDrag);

  /// Wraps [drag] so it can be canceled while its pointer is still down, and
  /// hands it to [onDrag].
  static Drag? cancelable(Drag? drag, ValueChanged<Drag> onDrag) {
    if (drag == null) return null;
    final carried = _CancelableDrag(drag);
    onDrag(carried);
    return carried;
  }
}

/// [PhotoCarryDraggable] for a finger: it holds the photo for [delay] first,
/// so a swipe that does not wait still scrolls.
class PhotoCarryHoldDraggable extends LongPressDraggable<PhotoCarry> {
  /// Creates a draggable around [child].
  const PhotoCarryHoldDraggable({
    required this.onDrag,
    required super.data,
    required super.feedback,
    required super.child,
    required super.delay,
    super.dragAnchorStrategy,
    super.onDragEnd,
    super.key,
  });

  /// Called with the drag as it starts. Read once, when the widget is first
  /// built.
  final ValueChanged<Drag> onDrag;

  @override
  DelayedMultiDragGestureRecognizer createRecognizer(
    GestureMultiDragStartCallback onStart,
  ) => super.createRecognizer(
    (position) => PhotoCarryDraggable.cancelable(onStart(position), onDrag),
  );
}

class _CarryRecognizer extends MultiDragGestureRecognizer {
  _CarryRecognizer({required this.canLift, super.supportedDevices})
    : super(
        debugOwner: null,
        allowedButtonsFilter: (buttons) => buttons == kPrimaryButton,
      );

  final bool Function(PointerDownEvent event) canLift;

  @override
  bool isPointerAllowed(PointerDownEvent event) =>
      canLift(event) && super.isPointerAllowed(event);

  @override
  MultiDragPointerState createNewPointerState(PointerDownEvent event) =>
      _CarryPointerState(event.position, event.kind, gestureSettings);

  @override
  String get debugDescription => 'photo carry';
}

class _CarryPointerState extends MultiDragPointerState {
  _CarryPointerState(super.initialPosition, super.kind, super.gestureSettings);

  @override
  void checkForResolutionAfterMove() {
    if (pendingDelta!.distance > PhotoCarryDraggable.slop) {
      resolve(GestureDisposition.accepted);
    }
  }

  @override
  void accepted(GestureMultiDragStartCallback starter) =>
      starter(initialPosition);
}

/// A drag that forgets its pointer once it is canceled.
class _CancelableDrag extends Drag {
  _CancelableDrag(this._drag);

  Drag? _drag;

  @override
  void update(DragUpdateDetails details) => _drag?.update(details);

  @override
  void end(DragEndDetails details) {
    final drag = _drag;
    _drag = null;
    drag?.end(details);
  }

  @override
  void cancel() {
    final drag = _drag;
    _drag = null;
    drag?.cancel();
  }
}
