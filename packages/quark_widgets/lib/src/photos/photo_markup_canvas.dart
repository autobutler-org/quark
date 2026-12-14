import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart'
    show DragStartBehavior, PointerDeviceKind;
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
/// A pen or a highlighter drawn with a stylus that reports pressure (#4643)
/// is as wide at each point as it pressed there, from nothing at the least
/// pressure to [width] at the most, and [onMarkDrawn] hears those pressures
/// too. A mouse, a finger, or a stylus without pressure draws at [width] and
/// sends none.
///
/// With [PhotoMarkupTool.text] (#4641), each text box is outlined. A tap on
/// one tells [onTextTapped] its index, so the caller can change what it
/// says, and a tap elsewhere tells [onTextPlaced] where, in fractions of the
/// photo, a new box's top-left goes. A drag that starts on a box moves it,
/// and [onTextMoved] hears its index and its new top-left when the drag
/// ends.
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
///   onMarkDrawn: (points, pressures) =>
///       controller.addMark(points, pressures),
///   onMarkErased: controller.erase,
///   signature: controller.signature,
///   onSignaturePlaced: controller.placeSignature,
///   onTextPlaced: placeText,
///   onTextTapped: editText,
///   onTextMoved: controller.moveText,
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
    this.onTextPlaced,
    this.onTextTapped,
    this.onTextMoved,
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
  /// or an ellipse's opposite corners. The second argument is how hard a
  /// stylus pressed at each point of a pen or a highlighter, from 0 to 1, or
  /// null when the input reports no pressure.
  final void Function(List<Offset> points, List<double>? pressures) onMarkDrawn;

  /// Called with the index in [marks] of a mark the eraser touched.
  final ValueChanged<int> onMarkErased;

  /// The saved signature [PhotoMarkupTool.signature] places, or null when
  /// there is none yet.
  final PhotoMarkupSignature? signature;

  /// Called with the box, in fractions of the photo, a placed [signature]
  /// fills. Null places nothing.
  final ValueChanged<Rect>? onSignaturePlaced;

  /// Called, with the text tool, with where a tap off every text box was,
  /// in fractions of the photo: the top-left of a new box. Null places none.
  final ValueChanged<Offset>? onTextPlaced;

  /// Called, with the text tool, with the index in [marks] of the text box
  /// tapped. Null does nothing.
  final ValueChanged<int>? onTextTapped;

  /// Called, with the text tool, when a drag that moved a text box ends:
  /// its index in [marks] and its new top-left, in fractions of the photo.
  /// Null moves none.
  final void Function(int index, Offset topLeft)? onTextMoved;

  @override
  State<PhotoMarkupCanvas> createState() => _PhotoMarkupCanvasState();
}

class _PhotoMarkupCanvasState extends State<PhotoMarkupCanvas> {
  List<Offset> _drawing = const [];

  /// The pressure at each point of [_drawing], or null without pressure.
  List<double>? _pressures;

  /// The pressure where the pointer went down, and where it is now, from 0
  /// to 1, or null when it reports none.
  double? _downPressure, _pressure;

  /// [event]'s pressure from 0 to 1, or null unless it is a stylus that
  /// reports a range of pressures.
  static double? _pressureOf(PointerEvent event) {
    final stylus =
        event.kind == PointerDeviceKind.stylus ||
        event.kind == PointerDeviceKind.invertedStylus;
    final range = event.pressureMax - event.pressureMin;
    if (!stylus || range <= 0) return null;
    return ((event.pressure - event.pressureMin) / range).clamp(0.0, 1.0);
  }

  /// The text box a drag is moving, how far from its top-left the drag
  /// took hold of it, and where its top-left is now, all in fractions.
  int? _moving;
  Offset _grab = Offset.zero;
  Offset? _movedTo;

  bool get _isText => widget.tool == PhotoMarkupTool.text;

  Offset _unclamped(Offset local, Rect rect) => Offset(
    (local.dx - rect.left) / rect.width,
    (local.dy - rect.top) / rect.height,
  );

  /// The index of the topmost text box under [local], or null.
  int? _textAt(Offset local, Rect rect) {
    final at = local - rect.topLeft;
    for (var i = widget.marks.length - 1; i >= 0; i--) {
      final mark = widget.marks[i];
      if (mark.isText && mark.touches(at, rect.size)) return i;
    }
    return null;
  }

  void _stopMoving() {
    _moving = null;
    _movedTo = null;
  }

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
    if (_isText) {
      final i = _textAt(local, rect);
      if (i == null || widget.onTextMoved == null) return;
      setState(() {
        _moving = i;
        _grab = _unclamped(local, rect) - widget.marks[i].points.first;
        _movedTo = null;
      });
      return;
    }
    if (!widget.tool.draws) {
      _erase(local, rect);
      return;
    }
    final pressure = _downPressure;
    setState(() {
      _drawing = [_fraction(local, rect)];
      _pressures = pressure == null || !widget.tool.traces ? null : [pressure];
    });
  }

  void _move(Offset local, Rect rect) {
    if (widget.tool == PhotoMarkupTool.signature) {
      if (_drawing.isNotEmpty) {
        setState(() => _drawing = [_drawing.first, _fraction(local, rect)]);
      }
      return;
    }
    if (_isText) {
      if (_moving == null) return;
      final p = _unclamped(local, rect) - _grab;
      setState(
        () => _movedTo = Offset(p.dx.clamp(0.0, 1.0), p.dy.clamp(0.0, 1.0)),
      );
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
      final pressures = _pressures, pressure = _pressure;
      setState(() {
        _drawing = [..._drawing, p];
        _pressures = pressures == null || pressure == null
            ? null
            : [...pressures, pressure];
      });
    }
  }

  void _clear() => setState(() {
    _drawing = const [];
    _pressures = null;
    _stopMoving();
  });

  void _end(Rect rect) {
    final moving = _moving, movedTo = _movedTo;
    if (moving != null) {
      setState(_stopMoving);
      if (movedTo != null && movedTo != widget.marks[moving].points.first) {
        widget.onTextMoved?.call(moving, movedTo);
      }
      return;
    }
    final points = _drawing;
    final pressures = _pressures;
    _clear();
    if (points.isEmpty) return;
    if (widget.tool == PhotoMarkupTool.signature) {
      if (_placing) widget.onSignaturePlaced!(_signatureBox(points, rect)!);
      return;
    }
    if (widget.tool.traces) {
      // A long line is thinned to what the Quark takes.
      final step = (points.length / PhotoMarkupMark.maxPoints).ceil();
      widget.onMarkDrawn(
        [for (var i = 0; i < points.length; i += step) points[i]],
        pressures == null
            ? null
            : [for (var i = 0; i < pressures.length; i += step) pressures[i]],
      );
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
    if (!tooSmall) widget.onMarkDrawn([a, b], null);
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
    } else if (_isText) {
      final i = _textAt(local, rect);
      if (i != null) {
        widget.onTextTapped?.call(i);
      } else {
        widget.onTextPlaced?.call(_fraction(local, rect));
      }
    } else if (!widget.tool.draws) {
      _erase(local, rect);
    } else if (widget.tool.traces) {
      final pressure = _downPressure;
      widget.onMarkDrawn([
        _fraction(local, rect),
      ], pressure == null ? null : [pressure]);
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
    final moving = _moving, movedTo = _movedTo;
    final marks = moving == null || movedTo == null
        ? widget.marks
        : [
            for (final (i, m) in widget.marks.indexed)
              i == moving ? m.copyWith(points: [movedTo]) : m,
          ];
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
          // The Listener hears each pointer event before the GestureDetector
          // acts on it, so a point is drawn with the pressure it came with.
          child: Listener(
            onPointerDown: (e) => _downPressure = _pressure = _pressureOf(e),
            onPointerMove: (e) => _pressure = _pressureOf(e),
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              // A line starts where the pen went down, not where the drag was
              // recognized.
              dragStartBehavior: DragStartBehavior.down,
              onTapUp: (d) => _tap(d.localPosition, rect),
              onPanStart: (d) => _start(d.localPosition, rect),
              onPanUpdate: (d) => _move(d.localPosition, rect),
              onPanEnd: (_) => _end(rect),
              onPanCancel: _clear,
              child: CustomPaint(
                size: Size(constraints.maxWidth, constraints.maxHeight),
                painter: PhotoMarkupPainter(
                  image: image,
                  rect: rect,
                  marks: [
                    ...marks,
                    if (signature != null && signatureBox != null)
                      ...signature.place(signatureBox, rect.size, widget.color),
                  ],
                  textBoxColor: _isText
                      ? tokens.primary.withValues(alpha: 0.6)
                      : null,
                  drawing: drawing.isEmpty || !widget.tool.draws
                      ? null
                      : PhotoMarkupMark(
                          tool: widget.tool,
                          points: drawing.length == 1 && !widget.tool.traces
                              ? [drawing.first, drawing.first]
                              : drawing,
                          color: widget.color,
                          width: widget.width,
                          pressures: _pressures,
                        ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
