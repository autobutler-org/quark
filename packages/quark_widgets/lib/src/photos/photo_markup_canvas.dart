import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart' show DragStartBehavior;
import 'package:material_ui/material_ui.dart';

import '../core/quark_loader.dart';
import '../models/photo_markup.dart';
import '../models/photo_markup_signature.dart';
import '../theme/quark_tokens.dart';
import 'photo_markup_canvas/photo_markup_painter.dart';

/// The photo in the markup editor (#4196), with its marks drawn on it, where
/// the person draws a new mark or erases one.
///
/// A drag with a [tool] that [PhotoMarkupTool.traces] (pen, highlighter)
/// draws a line along it, and a tap a dot. A drag with an arrow, a rectangle
/// or an ellipse spans from where it starts to where it ends. When it ends,
/// [onMarkDrawn] hears its points in fractions of the photo, unless a shape
/// was too small to mean anything. The mark is drawn in [color] at [width]
/// while the drag goes on. With [PhotoMarkupTool.eraser], a tap or a drag
/// tells [onMarkErased] the index of each topmost mark it touches. With
/// [PhotoMarkupTool.signature] (#4642), a tap places [signature] centered
/// there at [PhotoMarkupSignature.tapWidth] of the photo, and a drag sizes
/// it from where it starts, keeping its shape and showing it as it goes;
/// [onSignaturePlaced] hears the box it fills, in fractions of the photo.
/// With no [signature] the tool does nothing. Mouse, touch and stylus all
/// draw.
///
/// The marks are the caller's: [marks] are drawn as given, in order.
///
/// [image] is null while the photo loads, which shows a [QuarkLoader], and
/// [error] replaces the photo with that sentence.
///
/// Key prefixes: `photo_markup_canvas`.
///
/// ```dart
/// PhotoMarkupCanvas(
///   image: controller.preview,
///   marks: controller.marks,
///   tool: controller.tool,
///   color: controller.color,
///   width: controller.width,
///   onMarkDrawn: controller.addMark,
///   onMarkErased: controller.erase,
///   signature: controller.signature,
///   onSignaturePlaced: controller.placeSignature,
/// );
/// ```
class PhotoMarkupCanvas extends StatefulWidget {
  /// Creates the canvas.
  const PhotoMarkupCanvas({
    required this.image,
    required this.marks,
    required this.tool,
    required this.color,
    required this.onMarkDrawn,
    required this.onMarkErased,
    this.width = PhotoMarkupMark.defaultWidth,
    this.signature,
    this.onSignaturePlaced,
    this.error,
    super.key,
  });

  /// The space kept around the photo, so a drag can start on its edge.
  static const padding = 16.0;

  /// The least an arrow, a rectangle or an ellipse spans on screen to count
  /// as a mark rather than a slip.
  static const minDrawn = 6.0;

  /// How far on screen past a mark's line the eraser still takes it.
  static const eraserReach = 8.0;

  /// How far apart on screen a traced line's points are, at least.
  static const traceStep = 2.0;

  /// The photo, decoded, or null while it loads.
  final ui.Image? image;

  /// Why the photo cannot be shown, or null.
  final String? error;

  /// The marks to draw, in order.
  final List<PhotoMarkupMark> marks;

  /// What a drag does.
  final PhotoMarkupTool tool;

  /// The next mark's color.
  final Color color;

  /// The next mark's width, as a fraction of the photo's long side.
  final double width;

  /// Called with a drawn mark's points, in fractions of the photo: the path
  /// of a pen or a highlighter, or an arrow's tail and tip, or a rectangle's
  /// or an ellipse's opposite corners.
  final ValueChanged<List<Offset>> onMarkDrawn;

  /// Called with the index in [marks] of a mark the eraser touched.
  final ValueChanged<int> onMarkErased;

  /// The saved signature [PhotoMarkupTool.signature] places, or null when
  /// there is none yet.
  final PhotoMarkupSignature? signature;

  /// Called with the box, in fractions of the photo, a placed [signature]
  /// fills. Null places nothing.
  final ValueChanged<Rect>? onSignaturePlaced;

  @override
  State<PhotoMarkupCanvas> createState() => _PhotoMarkupCanvasState();
}

class _PhotoMarkupCanvasState extends State<PhotoMarkupCanvas> {
  List<Offset> _drawing = const [];

  Offset _fraction(Offset local, Rect rect) => Offset(
    ((local.dx - rect.left) / rect.width).clamp(0.0, 1.0),
    ((local.dy - rect.top) / rect.height).clamp(0.0, 1.0),
  );

  /// Erases the topmost mark under [local], if any.
  void _erase(Offset local, Rect rect) {
    final at = local - rect.topLeft;
    for (var i = widget.marks.length - 1; i >= 0; i--) {
      if (widget.marks[i].touches(
        at,
        rect.size,
        reach: PhotoMarkupCanvas.eraserReach,
      )) {
        widget.onMarkErased(i);
        return;
      }
    }
  }

  /// Whether the signature tool has a signature to place.
  bool get _placing =>
      widget.tool == PhotoMarkupTool.signature &&
      widget.signature != null &&
      widget.onSignaturePlaced != null;

  void _start(Offset local, Rect rect) {
    if (widget.tool == PhotoMarkupTool.signature) {
      if (_placing) setState(() => _drawing = [_fraction(local, rect)]);
      return;
    }
    if (!widget.tool.draws) {
      _erase(local, rect);
      return;
    }
    setState(() => _drawing = [_fraction(local, rect)]);
  }

  void _move(Offset local, Rect rect) {
    if (widget.tool == PhotoMarkupTool.signature) {
      if (_drawing.isNotEmpty) {
        setState(() => _drawing = [_drawing.first, _fraction(local, rect)]);
      }
      return;
    }
    if (!widget.tool.draws) {
      _erase(local, rect);
      return;
    }
    if (_drawing.isEmpty) return;
    final p = _fraction(local, rect);
    if (!widget.tool.traces) {
      setState(() => _drawing = [_drawing.first, p]);
      return;
    }
    final last = _drawing.last;
    final moved = Offset(
      (p.dx - last.dx) * rect.width,
      (p.dy - last.dy) * rect.height,
    );
    if (moved.distance >= PhotoMarkupCanvas.traceStep) {
      setState(() => _drawing = [..._drawing, p]);
    }
  }

  void _end(Rect rect) {
    final points = _drawing;
    setState(() => _drawing = const []);
    if (points.isEmpty) return;
    if (widget.tool == PhotoMarkupTool.signature) {
      if (_placing) widget.onSignaturePlaced!(_signatureBox(points, rect)!);
      return;
    }
    if (widget.tool.traces) {
      // A long line is thinned to what the Quark takes.
      final step = (points.length / PhotoMarkupMark.maxPoints).ceil();
      widget.onMarkDrawn([
        for (var i = 0; i < points.length; i += step) points[i],
      ]);
      return;
    }
    if (points.length < 2) return;
    final a = points.first, b = points.last;
    final span = Offset(
      (b.dx - a.dx) * rect.width,
      (b.dy - a.dy) * rect.height,
    );
    final tooSmall = widget.tool == PhotoMarkupTool.arrow
        ? span.distance < PhotoMarkupCanvas.minDrawn
        : span.dx.abs() < PhotoMarkupCanvas.minDrawn ||
              span.dy.abs() < PhotoMarkupCanvas.minDrawn;
    if (!tooSmall) widget.onMarkDrawn([a, b]);
  }

  /// The box a signature placed by [points], a tap's one or a drag's two,
  /// fills in a photo drawn in [rect], or null with nothing to place. A drag
  /// too short to mean a size places it as a tap does.
  Rect? _signatureBox(List<Offset> points, Rect rect) {
    final signature = widget.signature;
    if (signature == null || points.isEmpty) return null;
    final a = points.first, b = points.last;
    final span = Offset(
      (b.dx - a.dx) * rect.width,
      (b.dy - a.dy) * rect.height,
    );
    return span.distance < PhotoMarkupCanvas.minDrawn
        ? signature.boxAt(a, rect.size)
        : signature.boxSpanning(a, b, rect.size);
  }

  void _tap(Offset local, Rect rect) {
    if (!rect.contains(local)) return;
    if (widget.tool == PhotoMarkupTool.signature) {
      if (_placing) {
        widget.onSignaturePlaced!(
          _signatureBox([_fraction(local, rect)], rect)!,
        );
      }
    } else if (!widget.tool.draws) {
      _erase(local, rect);
    } else if (widget.tool.traces) {
      widget.onMarkDrawn([_fraction(local, rect)]);
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final error = widget.error;
    final image = widget.image;
    if (error != null) {
      return Center(
        key: const ValueKey('photo_markup_canvas'),
        child: Padding(
          padding: const EdgeInsets.all(PhotoMarkupCanvas.padding),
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
        key: ValueKey('photo_markup_canvas'),
        child: QuarkLoader(),
      );
    }
    final imageSize = Size(image.width.toDouble(), image.height.toDouble());
    final drawing = _drawing;
    final signature = widget.signature;
    return LayoutBuilder(
      key: const ValueKey('photo_markup_canvas'),
      builder: (context, constraints) {
        const pad = PhotoMarkupCanvas.padding;
        final room = Size(
          math.max(constraints.maxWidth - 2 * pad, 1),
          math.max(constraints.maxHeight - 2 * pad, 1),
        );
        final fitted = applyBoxFit(BoxFit.contain, imageSize, room).destination;
        final rect = Alignment.center.inscribe(
          fitted,
          const Offset(pad, pad) & room,
        );
        final signatureBox = _placing ? _signatureBox(drawing, rect) : null;
        return Semantics(
          label: 'Photo to draw on',
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            // A line starts where the pen went down, not where the drag was
            // recognized.
            dragStartBehavior: DragStartBehavior.down,
            onTapUp: (d) => _tap(d.localPosition, rect),
            onPanStart: (d) => _start(d.localPosition, rect),
            onPanUpdate: (d) => _move(d.localPosition, rect),
            onPanEnd: (_) => _end(rect),
            onPanCancel: () => setState(() => _drawing = const []),
            child: CustomPaint(
              size: Size(constraints.maxWidth, constraints.maxHeight),
              painter: PhotoMarkupPainter(
                image: image,
                rect: rect,
                marks: [
                  ...widget.marks,
                  if (signature != null && signatureBox != null)
                    ...signature.place(signatureBox, rect.size, widget.color),
                ],
                drawing: drawing.isEmpty || !widget.tool.draws
                    ? null
                    : PhotoMarkupMark(
                        tool: widget.tool,
                        points: drawing.length == 1 && !widget.tool.traces
                            ? [drawing.first, drawing.first]
                            : drawing,
                        color: widget.color,
                        width: widget.width,
                      ),
              ),
            ),
          ),
        );
      },
    );
  }
}
