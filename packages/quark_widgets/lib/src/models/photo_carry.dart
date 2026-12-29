import 'package:flutter/widgets.dart';

/// The photos a drag out of a `PhotoGrid` carries (#5876): what an album row
/// is handed when they are dropped on it.
@immutable
class PhotoCarry {
  /// Creates a carry of the photos [ids], picked up by the one at [index].
  const PhotoCarry({required this.ids, required this.index, this.onLanded});

  /// The ids of the photos carried: the one picked up, or the whole selection
  /// it is part of.
  final List<String> ids;

  /// The index into the grid's photos of the one picked up.
  final int index;

  /// Called by whatever takes the photos, with the global position the drag's
  /// picture was let go at and the global rect they went into, for the grid
  /// to shrink the picture into it. Null draws nothing.
  final void Function(Offset from, Rect into)? onLanded;
}
