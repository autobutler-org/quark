import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';

/// Lifts a `QuarkDrawer` app row for reordering once it has been held for
/// [holdDuration] (#5264).
///
/// The hold is longer than the platform's long press, so a slow tap or the
/// start of a scroll never moves an app by accident.
///
/// A part of `QuarkDrawer`, with no keys of its own, and tested through it.
class QuarkDrawerDragListener extends ReorderableDelayedDragStartListener {
  /// Makes [child], the row at [index] of its reorderable list, draggable.
  const QuarkDrawerDragListener({
    required super.index,
    required super.child,
    super.key,
  });

  /// How long a row is held before it lifts.
  static const holdDuration = Duration(milliseconds: 800);

  @override
  MultiDragGestureRecognizer createRecognizer() =>
      DelayedMultiDragGestureRecognizer(delay: holdDuration, debugOwner: this);
}
