// cspell:ignore gcode toolpath
import 'dart:typed_data';
import 'dart:ui' show Rect;

/// One layer of a G-code toolpath: the moves made at one height, seen from
/// above.
///
/// Each list holds a move as four numbers, `x0, y0, x1, y1` in millimeters,
/// which is the layout `Canvas.drawRawPoints` takes for `PointMode.lines`.
class QuarkGcodeLayer {
  /// Creates a layer at height [z].
  const QuarkGcodeLayer({
    required this.z,
    required this.extrusions,
    required this.travels,
  });

  /// The layer's height in millimeters.
  final double z;

  /// The moves that lay down material.
  final Float32List extrusions;

  /// The moves that only reposition the head: the travels into this layer
  /// and between its islands.
  final Float32List travels;

  /// How many moves lay down material.
  int get extrusionCount => extrusions.length ~/ 4;

  /// How many moves only reposition the head.
  int get travelCount => travels.length ~/ 4;
}

/// A G-code file's moves grouped by layer, bottom first, as
/// `QuarkGcodeParser` reads them (#3229).
class QuarkGcodeToolpath {
  /// Creates a toolpath from its [layers].
  const QuarkGcodeToolpath({
    required this.layers,
    required this.bounds,
    this.isTruncated = false,
  });

  /// A toolpath with nothing in it.
  static const QuarkGcodeToolpath empty = QuarkGcodeToolpath(
    layers: [],
    bounds: Rect.zero,
  );

  /// The layers, lowest first.
  final List<QuarkGcodeLayer> layers;

  /// The area the extrusions cover on the bed, in millimeters with Y up; the
  /// travels' when nothing is extruded.
  final Rect bounds;

  /// Whether the file goes on past what was read: it hit the parser's
  /// segment cap or the caller's byte cap, so only its lower layers are
  /// here.
  final bool isTruncated;

  /// Whether there is nothing to draw.
  bool get isEmpty => layers.isEmpty;

  /// How many moves there are in every layer, extrusions and travels.
  int get segmentCount => layers.fold(
    0,
    (sum, layer) => sum + layer.extrusionCount + layer.travelCount,
  );

  /// A copy marked as [isTruncated].
  QuarkGcodeToolpath truncated() =>
      QuarkGcodeToolpath(layers: layers, bounds: bounds, isTruncated: true);
}
