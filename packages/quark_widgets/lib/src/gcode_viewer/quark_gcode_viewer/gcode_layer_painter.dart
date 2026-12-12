// cspell:ignore gcode toolpath
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import '../quark_gcode_toolpath.dart';

/// Paints one layer of a `QuarkGcodeViewer`'s toolpath from above: the
/// layer under it faintly, then its travels thin, then its extrusions.
///
/// The toolpath's bounds fit the canvas at a [zoom] of 1, Y up, and [pan]
/// moves them in screen pixels. Lines keep their on-screen width at any
/// zoom, so a dense layer stays readable zoomed out and a single bead stays
/// a line zoomed in.
class GcodeLayerPainter extends CustomPainter {
  /// Creates the painter for [layer] of [toolpath].
  GcodeLayerPainter({
    required this.toolpath,
    required this.layer,
    required this.zoom,
    required this.pan,
    required this.showTravels,
    required this.extrusionColor,
    required this.travelColor,
    required this.belowColor,
  });

  /// What is drawn.
  final QuarkGcodeToolpath toolpath;

  /// The index into the toolpath's layers that is drawn.
  final int layer;

  /// How far in the view is, 1 fitting the toolpath's bounds.
  final double zoom;

  /// How far the view is moved, in screen pixels.
  final Offset pan;

  /// Whether travels are drawn.
  final bool showTravels;

  /// The current layer's extrusions.
  final Color extrusionColor;

  /// The current layer's travels.
  final Color travelColor;

  /// The layer under the current one.
  final Color belowColor;

  /// The space kept around the toolpath at a zoom of 1, in pixels.
  static const double margin = 16;

  /// The scale from millimeters to pixels at [zoom] in a canvas of [size].
  static double scaleFor(Rect bounds, Size size, double zoom) {
    final width = math.max(bounds.width, 1e-3);
    final height = math.max(bounds.height, 1e-3);
    final fit = math.min(
      math.max(size.width - 2 * margin, 1) / width,
      math.max(size.height - 2 * margin, 1) / height,
    );
    return fit * zoom;
  }

  @override
  void paint(Canvas canvas, Size size) {
    final layers = toolpath.layers;
    if (layers.isEmpty) return;
    final bounds = toolpath.bounds;
    final scale = scaleFor(bounds, size, zoom);
    canvas
      ..save()
      ..clipRect(Offset.zero & size)
      ..translate(size.width / 2 + pan.dx, size.height / 2 + pan.dy)
      ..scale(scale, -scale)
      ..translate(-bounds.center.dx, -bounds.center.dy);
    final index = layer.clamp(0, layers.length - 1);
    final current = layers[index];
    Paint stroke(Color color, double pixels) => Paint()
      ..color = color
      ..strokeWidth = pixels / scale
      ..strokeCap = StrokeCap.round;
    if (index > 0) {
      canvas.drawRawPoints(
        ui.PointMode.lines,
        layers[index - 1].extrusions,
        stroke(belowColor, 1.5),
      );
    }
    if (showTravels) {
      canvas.drawRawPoints(
        ui.PointMode.lines,
        current.travels,
        stroke(travelColor, 1),
      );
    }
    canvas
      ..drawRawPoints(
        ui.PointMode.lines,
        current.extrusions,
        stroke(extrusionColor, 1.5),
      )
      ..restore();
  }

  @override
  bool shouldRepaint(GcodeLayerPainter oldDelegate) =>
      !identical(oldDelegate.toolpath, toolpath) ||
      oldDelegate.layer != layer ||
      oldDelegate.zoom != zoom ||
      oldDelegate.pan != pan ||
      oldDelegate.showTravels != showTravels ||
      oldDelegate.extrusionColor != extrusionColor ||
      oldDelegate.travelColor != travelColor ||
      oldDelegate.belowColor != belowColor;
}
