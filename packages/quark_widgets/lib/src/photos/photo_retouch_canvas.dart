import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart' show DragStartBehavior;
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
/// stroke is painted. A selected clone or heal stroke (#4514) shows a ring
/// where it copies from; a drag that starts on that ring moves it, and
/// [onSourceMoved] hears the stroke's new offset when the drag ends. The
/// regions, which one is selected and the photo as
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
    this.onSourceMoved,
    super.key,
  });

  /// The space kept around the photo, so a drag can start on its edge.
  static const padding = 16.0;

  /// The least a drawn rectangle or ellipse spans on screen, each way, to
  /// count as a region rather than a slip.
  static const minDrawn = 6.0;

  /// The least radius on screen a selected stroke's source ring answers a
  /// drag within, so a small brush's ring can still be grabbed.
  static const minGrab = 16.0;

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

  /// Called with the selected stroke's new offset, in fractions of the
  /// photo, when its source ring is dragged somewhere else. Null leaves the
  /// ring where it is.
  final ValueChanged<Offset>? onSourceMoved;

  @override
  State<PhotoRetouchCanvas> createState() => _PhotoRetouchCanvasState();
}

class _PhotoRetouchCanvasState extends State<PhotoRetouchCanvas> {
  List<Offset> _drawing = const [];

  /// While the selected stroke's source ring is dragged: its offset as the
  /// drag has it, and where the drag started, in fractions of the photo.
  Offset? _moving;
  Offset _grabbed = Offset.zero;

  @override
  void didUpdateWidget(covariant PhotoRetouchCanvas oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.selected != oldWidget.selected ||
        widget.regions != oldWidget.regions) {
      _moving = null;
    }
  }

  /// The selected region, when it is a stroke with a source to move.
  PhotoRetouchRegion? get _selectedStroke {
    final i = widget.selected;
    if (i == null || i >= widget.regions.length) return null;
    final region = widget.regions[i];
    return region.offset == null || region.brush == null ? null : region;
  }

  Offset _fraction(Offset local, Rect rect) => Offset(
    ((local.dx - rect.left) / rect.width).clamp(0.0, 1.0),
    ((local.dy - rect.top) / rect.height).clamp(0.0, 1.0),
  );

  bool get _traced =>
      widget.shape == PhotoRetouchShape.freehand ||
      widget.shape == PhotoRetouchShape.stroke;

  void _start(Offset local, Rect rect) {
    if (widget.pickingSource) return;
    final stroke = _selectedStroke;
    if (stroke != null && widget.onSourceMoved != null) {
      final at =
          rect.topLeft +
          Offset(
            stroke.source!.dx * rect.width,
            stroke.source!.dy * rect.height,
          );
      final grab = math.max(
        stroke.brush!.size * math.max(rect.width, rect.height) / 2,
        PhotoRetouchCanvas.minGrab,
      );
      if ((local - at).distance <= grab) {
        setState(() {
          _moving = stroke.offset;
          _grabbed = _fraction(local, rect);
        });
        return;
      }
    }
    setState(() => _drawing = [_fraction(local, rect)]);
  }

  void _move(Offset local, Rect rect) {
    final stroke = _selectedStroke;
    if (_moving != null && stroke != null) {
      // The source stays on the photo, so the offset stays one the Quark
      // takes.
      final first = stroke.points.first;
      final to = stroke.source! + (_fraction(local, rect) - _grabbed);
      setState(
        () => _moving = Offset(
          to.dx.clamp(0.0, 1.0) - first.dx,
          to.dy.clamp(0.0, 1.0) - first.dy,
        ),
      );
      return;
    }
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
    final moved = _moving;
    if (moved != null) {
      setState(() => _moving = null);
      if (moved != _selectedStroke?.offset) widget.onSourceMoved?.call(moved);
      return;
    }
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
    final stroke = _selectedStroke;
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
          // A drag starts where the finger went down, so a grab of a source
          // ring lands on the ring and a shape starts where it was aimed.
          dragStartBehavior: DragStartBehavior.down,
          onTapUp: (d) => _tap(d.localPosition, rect),
          onPanStart: (d) => _start(d.localPosition, rect),
          onPanUpdate: (d) => _move(d.localPosition, rect),
          onPanEnd: (_) => _end(rect),
          onPanCancel: () => setState(() {
            _drawing = const [];
            _moving = null;
          }),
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
              selectedSource: stroke == null
                  ? null
                  : stroke.points.first + (_moving ?? stroke.offset!),
              selectedBrushSize: stroke?.brush?.size ?? 0,
              lineColor: tokens.primary,
            ),
          ),
        );
      },
    );
  }
}
