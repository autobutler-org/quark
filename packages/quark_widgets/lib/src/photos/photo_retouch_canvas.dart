import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import '../core/quark_loader.dart';
import '../models/photo_retouch.dart';
import '../theme/quark_tokens.dart';
import 'photo_retouch_canvas/photo_retouch_painter.dart';

/// The photo in the retouch editor (#4207), drawn with its regions blurred or
/// pixelated, where the person draws a new region or picks one.
///
/// A drag draws a region of [shape]: a rectangle or an ellipse from where it
/// starts to where it ends, or a freehand outline or a clone stroke (#4513)
/// along it. When it ends, [onRegionDrawn] hears its points in fractions of
/// the photo, unless an outline was too small to mean anything. A tap picks
/// the topmost region under it, through [onRegionTapped], or null on bare
/// photo; a stroke is under the tap when its brush of [brushSize] covers it.
/// While [pickingSource], a tap instead tells [onSourcePicked] where on the
/// photo a clone copies from, and a drag draws nothing. The [source] is
/// marked with a ring the brush's size, which follows the brush while a
/// stroke is painted. The regions, which one is selected and the photo as
/// retouched are the caller's: [image] is drawn as given, and [regions] are
/// only outlined on it.
///
/// [image] is null while the photo loads, which shows a [QuarkLoader], and
/// [error] replaces the photo with that sentence.
///
/// Key prefixes: `photo_retouch_canvas`.
///
/// ```dart
/// PhotoRetouchCanvas(
///   image: controller.preview,
///   regions: controller.regions,
///   selected: controller.selected,
///   shape: controller.shape,
///   onRegionDrawn: controller.addRegion,
///   onRegionTapped: controller.select,
/// );
/// ```
class PhotoRetouchCanvas extends StatefulWidget {
  /// Creates the canvas.
  const PhotoRetouchCanvas({
    required this.image,
    required this.regions,
    required this.shape,
    required this.onRegionDrawn,
    required this.onRegionTapped,
    this.selected,
    this.error,
    this.source,
    this.brushSize = PhotoRetouchBrush.defaultSize,
    this.pickingSource = false,
    this.onSourcePicked,
    super.key,
  });

  /// The space kept around the photo, so a drag can start on its edge.
  static const padding = 16.0;

  /// The least a drawn rectangle or ellipse spans on screen, each way, to
  /// count as a region rather than a slip.
  static const minDrawn = 6.0;

  /// The photo as retouched, decoded, or null while it loads.
  final ui.Image? image;

  /// Why the photo cannot be shown, or null.
  final String? error;

  /// The regions to outline, in order.
  final List<PhotoRetouchRegion> regions;

  /// The index in [regions] of the one selected, or null.
  final int? selected;

  /// The shape a drag draws.
  final PhotoRetouchShape shape;

  /// Called with a drawn region's points, in fractions of the photo: two
  /// opposite corners for a rectangle or an ellipse, the outline for a
  /// freehand shape.
  final ValueChanged<List<Offset>> onRegionDrawn;

  /// Called with the index of the region tapped, or null for none.
  final ValueChanged<int?> onRegionTapped;

  /// Where a clone copies from, in fractions of the photo, or null.
  final Offset? source;

  /// The clone brush's diameter as a fraction of the photo's long side.
  final double brushSize;

  /// Whether a tap picks the [source] rather than a region.
  final bool pickingSource;

  /// Called with the place tapped, in fractions of the photo, while
  /// [pickingSource].
  final ValueChanged<Offset>? onSourcePicked;

  @override
  State<PhotoRetouchCanvas> createState() => _PhotoRetouchCanvasState();
}

class _PhotoRetouchCanvasState extends State<PhotoRetouchCanvas> {
  List<Offset> _drawing = const [];

  Offset _fraction(Offset local, Rect rect) => Offset(
    ((local.dx - rect.left) / rect.width).clamp(0.0, 1.0),
    ((local.dy - rect.top) / rect.height).clamp(0.0, 1.0),
  );

  bool get _traced =>
      widget.shape == PhotoRetouchShape.freehand ||
      widget.shape == PhotoRetouchShape.stroke;

  void _start(Offset local, Rect rect) {
    if (widget.pickingSource) return;
    setState(() => _drawing = [_fraction(local, rect)]);
  }

  void _move(Offset local, Rect rect) {
    if (_drawing.isEmpty) return;
    final p = _fraction(local, rect);
    setState(() {
      if (_traced) {
        final last = _drawing.last;
        final moved = Offset(
          (p.dx - last.dx) * rect.width,
          (p.dy - last.dy) * rect.height,
        );
        // A point every few pixels is plenty, and keeps a long stroke under
        // what the Quark accepts.
        if (moved.distance >= 3) _drawing = [..._drawing, p];
      } else {
        _drawing = [_drawing.first, p];
      }
    });
  }

  void _end(Rect rect) {
    final points = _drawing;
    setState(() => _drawing = const []);
    if (points.isEmpty) return;
    if (widget.shape == PhotoRetouchShape.stroke) {
      final step = (points.length / PhotoRetouchRegion.maxPoints).ceil();
      widget.onRegionDrawn([
        for (var i = 0; i < points.length; i += step) points[i],
      ]);
      return;
    }
    if (points.length < 2) return;
    if (widget.shape == PhotoRetouchShape.freehand) {
      if (points.length < 3) return;
      var minX = points.first.dx, maxX = minX;
      var minY = points.first.dy, maxY = minY;
      for (final p in points.skip(1)) {
        if (p.dx < minX) minX = p.dx;
        if (p.dx > maxX) maxX = p.dx;
        if (p.dy < minY) minY = p.dy;
        if (p.dy > maxY) maxY = p.dy;
      }
      if ((maxX - minX) * rect.width < PhotoRetouchCanvas.minDrawn ||
          (maxY - minY) * rect.height < PhotoRetouchCanvas.minDrawn) {
        return;
      }
      final step = (points.length / PhotoRetouchRegion.maxPoints).ceil();
      widget.onRegionDrawn([
        for (var i = 0; i < points.length; i += step) points[i],
      ]);
      return;
    }
    final a = points.first, b = points.last;
    if ((a.dx - b.dx).abs() * rect.width < PhotoRetouchCanvas.minDrawn ||
        (a.dy - b.dy).abs() * rect.height < PhotoRetouchCanvas.minDrawn) {
      return;
    }
    widget.onRegionDrawn([a, b]);
  }

  void _tap(Offset local, Rect rect) {
    if (!rect.contains(local)) {
      widget.onRegionTapped(null);
      return;
    }
    final p = _fraction(local, rect);
    if (widget.pickingSource) {
      widget.onSourcePicked?.call(p);
      return;
    }
    final aspect = rect.width / rect.height;
    for (var i = widget.regions.length - 1; i >= 0; i--) {
      if (widget.regions[i].contains(p, aspect: aspect)) {
        widget.onRegionTapped(i);
        return;
      }
    }
    widget.onRegionTapped(null);
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final error = widget.error;
    final image = widget.image;
    if (error != null) {
      return Center(
        key: const ValueKey('photo_retouch_canvas'),
        child: Padding(
          padding: const EdgeInsets.all(PhotoRetouchCanvas.padding),
          child: Text(
            error,
            textAlign: TextAlign.center,
            style: TextStyle(color: tokens.mutedForeground),
          ),
        ),
      );
    }
    if (image == null) {
      return const Center(
        key: ValueKey('photo_retouch_canvas'),
        child: QuarkLoader(),
      );
    }
    final imageSize = Size(image.width.toDouble(), image.height.toDouble());
    return LayoutBuilder(
      key: const ValueKey('photo_retouch_canvas'),
      builder: (context, constraints) {
        const pad = PhotoRetouchCanvas.padding;
        final room = Size(
          math.max(constraints.maxWidth - 2 * pad, 1),
          math.max(constraints.maxHeight - 2 * pad, 1),
        );
        final fitted = applyBoxFit(BoxFit.contain, imageSize, room).destination;
        final rect = Alignment.center.inscribe(
          fitted,
          const Offset(pad, pad) & room,
        );
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapUp: (d) => _tap(d.localPosition, rect),
          onPanStart: (d) => _start(d.localPosition, rect),
          onPanUpdate: (d) => _move(d.localPosition, rect),
          onPanEnd: (_) => _end(rect),
          onPanCancel: () => setState(() => _drawing = const []),
          child: CustomPaint(
            size: Size(constraints.maxWidth, constraints.maxHeight),
            painter: PhotoRetouchPainter(
              image: image,
              rect: rect,
              regions: widget.regions,
              selected: widget.selected,
              drawing: _drawing,
              drawingShape: widget.shape,
              source: widget.source,
              brushSize: widget.brushSize,
              lineColor: tokens.primary,
            ),
          ),
        );
      },
    );
  }
}
