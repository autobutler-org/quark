import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../models/video_edit.dart';

enum _CropDragMode {
  none,
  move,
  topLeft,
  topRight,
  bottomLeft,
  bottomRight,
  left,
  right,
  top,
  bottom,
}

/// Interactive crop rectangle drawn over an uncropped video frame (#4210).
///
/// Renders a dimmed scrim outside [crop], a crisp white border with subtle
/// rule-of-thirds guides, and large corner handles so older users can drag
/// corners, edges, or the whole selection comfortably. When [aspect] is locked
/// (anything other than [VideoCropAspect.free]), corner drags preserve that
/// proportion against [sourceAspectRatio].
///
/// Key prefixes: `video_crop_overlay`.
///
/// ```dart
/// VideoCropOverlay(
///   crop: const VideoCropRect(left: 0.1, top: 0.1, right: 0.9, bottom: 0.9),
///   sourceAspectRatio: 16 / 9,
///   aspect: VideoCropAspect.free,
///   onChanged: (next) {},
/// );
/// ```
class VideoCropOverlay extends StatefulWidget {
  /// Creates an interactive crop overlay for [crop].
  const VideoCropOverlay({
    required this.crop,
    required this.sourceAspectRatio,
    required this.aspect,
    required this.onChanged,
    super.key,
  });

  /// The current normalized crop rectangle in `[0, 1] x [0, 1]`.
  final VideoCropRect crop;

  /// Oriented width/height ratio of the video surface underneath.
  final double sourceAspectRatio;

  /// Active aspect preset; [VideoCropAspect.free] allows any rectangle.
  final VideoCropAspect aspect;

  /// Called continuously as the user drags a handle or moves the crop box.
  final ValueChanged<VideoCropRect> onChanged;

  @override
  State<VideoCropOverlay> createState() => _VideoCropOverlayState();
}

class _VideoCropOverlayState extends State<VideoCropOverlay> {
  static const double _hitRadius = 28;

  _CropDragMode _mode = _CropDragMode.none;
  VideoCropRect _startCrop = VideoCropRect.full;
  Offset _startPoint = Offset.zero;

  _CropDragMode _hitTest(Offset point, Size size) {
    final rect = Rect.fromLTRB(
      widget.crop.left * size.width,
      widget.crop.top * size.height,
      widget.crop.right * size.width,
      widget.crop.bottom * size.height,
    );
    bool near(Offset a, Offset b) => (a - b).distance <= _hitRadius;

    if (near(point, rect.topLeft)) return _CropDragMode.topLeft;
    if (near(point, rect.topRight)) return _CropDragMode.topRight;
    if (near(point, rect.bottomLeft)) return _CropDragMode.bottomLeft;
    if (near(point, rect.bottomRight)) return _CropDragMode.bottomRight;

    if (widget.aspect == VideoCropAspect.free) {
      if ((point.dx - rect.left).abs() <= _hitRadius &&
          point.dy >= rect.top &&
          point.dy <= rect.bottom) {
        return _CropDragMode.left;
      }
      if ((point.dx - rect.right).abs() <= _hitRadius &&
          point.dy >= rect.top &&
          point.dy <= rect.bottom) {
        return _CropDragMode.right;
      }
      if ((point.dy - rect.top).abs() <= _hitRadius &&
          point.dx >= rect.left &&
          point.dx <= rect.right) {
        return _CropDragMode.top;
      }
      if ((point.dy - rect.bottom).abs() <= _hitRadius &&
          point.dx >= rect.left &&
          point.dx <= rect.right) {
        return _CropDragMode.bottom;
      }
    }

    if (rect.contains(point)) return _CropDragMode.move;
    return _CropDragMode.none;
  }

  VideoCropRect _applyDrag(Offset delta, Size size) {
    if (size.width <= 0 || size.height <= 0) return _startCrop;
    final dx = delta.dx / size.width;
    final dy = delta.dy / size.height;
    const minE = VideoCropRect.minExtent;

    if (_mode == _CropDragMode.move) {
      final w = _startCrop.width;
      final h = _startCrop.height;
      final l = (_startCrop.left + dx).clamp(0.0, 1.0 - w);
      final t = (_startCrop.top + dy).clamp(0.0, 1.0 - h);
      return VideoCropRect(left: l, top: t, right: l + w, bottom: t + h);
    }

    final locked = widget.aspect.resolvedRatio(widget.sourceAspectRatio);
    if (locked != null && widget.sourceAspectRatio > 0) {
      // Normalized width/height ratio = locked / sourceAspectRatio.
      final normRatio = locked / widget.sourceAspectRatio;
      final anchorRight =
          _mode == _CropDragMode.topLeft || _mode == _CropDragMode.bottomLeft;
      final anchorBottom =
          _mode == _CropDragMode.topLeft || _mode == _CropDragMode.topRight;

      final ax = anchorRight ? _startCrop.right : _startCrop.left;
      final ay = anchorBottom ? _startCrop.bottom : _startCrop.top;
      final maxW = anchorRight ? ax : 1.0 - ax;
      final maxH = anchorBottom ? ay : 1.0 - ay;

      final rawW = anchorRight
          ? (_startCrop.right - (_startCrop.left + dx))
          : ((_startCrop.right + dx) - _startCrop.left);
      final minW = math.max(minE, minE * normRatio);
      final maxFitW = math.min(maxW, maxH * normRatio);
      final w = rawW.clamp(minW, math.max(minW, maxFitW));
      final h = (w / normRatio).clamp(minE, maxH);

      final l = anchorRight ? ax - w : ax;
      final r = anchorRight ? ax : ax + w;
      final t = anchorBottom ? ay - h : ay;
      final b = anchorBottom ? ay : ay + h;
      return VideoCropRect(
        left: l.clamp(0.0, 1.0),
        top: t.clamp(0.0, 1.0),
        right: r.clamp(0.0, 1.0),
        bottom: b.clamp(0.0, 1.0),
      );
    }

    var l = _startCrop.left;
    var t = _startCrop.top;
    var r = _startCrop.right;
    var b = _startCrop.bottom;

    switch (_mode) {
      case _CropDragMode.topLeft:
        l = (l + dx).clamp(0.0, r - minE);
        t = (t + dy).clamp(0.0, b - minE);
      case _CropDragMode.topRight:
        r = (r + dx).clamp(l + minE, 1.0);
        t = (t + dy).clamp(0.0, b - minE);
      case _CropDragMode.bottomLeft:
        l = (l + dx).clamp(0.0, r - minE);
        b = (b + dy).clamp(t + minE, 1.0);
      case _CropDragMode.bottomRight:
        r = (r + dx).clamp(l + minE, 1.0);
        b = (b + dy).clamp(t + minE, 1.0);
      case _CropDragMode.left:
        l = (l + dx).clamp(0.0, r - minE);
      case _CropDragMode.right:
        r = (r + dx).clamp(l + minE, 1.0);
      case _CropDragMode.top:
        t = (t + dy).clamp(0.0, b - minE);
      case _CropDragMode.bottom:
        b = (b + dy).clamp(t + minE, 1.0);
      case _CropDragMode.move:
      case _CropDragMode.none:
        break;
    }

    return VideoCropRect(left: l, top: t, right: r, bottom: b);
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      key: const ValueKey('video_crop_overlay'),
      builder: (context, constraints) {
        final size = constraints.biggest;
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onPanStart: (details) {
            _mode = _hitTest(details.localPosition, size);
            _startCrop = widget.crop;
            _startPoint = details.localPosition;
          },
          onPanUpdate: (details) {
            if (_mode == _CropDragMode.none) return;
            widget.onChanged(
              _applyDrag(details.localPosition - _startPoint, size),
            );
          },
          onPanEnd: (_) => _mode = _CropDragMode.none,
          onPanCancel: () => _mode = _CropDragMode.none,
          child: CustomPaint(
            size: size,
            painter: _VideoCropPainter(crop: widget.crop),
          ),
        );
      },
    );
  }
}

class _VideoCropPainter extends CustomPainter {
  const _VideoCropPainter({required this.crop});

  final VideoCropRect crop;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Rect.fromLTRB(
      crop.left * size.width,
      crop.top * size.height,
      crop.right * size.width,
      crop.bottom * size.height,
    );

    // Dim the region outside the crop selection.
    final scrim = Paint()..color = Colors.black54;
    final outside = Path()
      ..fillType = PathFillType.evenOdd
      ..addRect(Offset.zero & size)
      ..addRect(rect);
    canvas.drawPath(outside, scrim);

    // Subtle rule-of-thirds grid inside the selection.
    final grid = Paint()
      ..color = Colors.white38
      ..strokeWidth = 1;
    for (var i = 1; i <= 2; i++) {
      final x = rect.left + rect.width * (i / 3);
      final y = rect.top + rect.height * (i / 3);
      canvas.drawLine(Offset(x, rect.top), Offset(x, rect.bottom), grid);
      canvas.drawLine(Offset(rect.left, y), Offset(rect.right, y), grid);
    }

    // Crisp outer frame border.
    final border = Paint()
      ..color = Colors.white
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2;
    canvas.drawRect(rect, border);

    // Bold corner brackets for clear touch targets.
    final handleLen = math.min(20.0, math.min(rect.width, rect.height) / 3);
    final corner = Paint()
      ..color = Colors.white
      ..style = PaintingStyle.stroke
      ..strokeWidth = 4
      ..strokeCap = StrokeCap.square;

    // Top-left
    canvas.drawLine(rect.topLeft, rect.topLeft + Offset(handleLen, 0), corner);
    canvas.drawLine(rect.topLeft, rect.topLeft + Offset(0, handleLen), corner);
    // Top-right
    canvas.drawLine(
      rect.topRight,
      rect.topRight + Offset(-handleLen, 0),
      corner,
    );
    canvas.drawLine(
      rect.topRight,
      rect.topRight + Offset(0, handleLen),
      corner,
    );
    // Bottom-left
    canvas.drawLine(
      rect.bottomLeft,
      rect.bottomLeft + Offset(handleLen, 0),
      corner,
    );
    canvas.drawLine(
      rect.bottomLeft,
      rect.bottomLeft + Offset(0, -handleLen),
      corner,
    );
    // Bottom-right
    canvas.drawLine(
      rect.bottomRight,
      rect.bottomRight + Offset(-handleLen, 0),
      corner,
    );
    canvas.drawLine(
      rect.bottomRight,
      rect.bottomRight + Offset(0, -handleLen),
      corner,
    );
  }

  @override
  bool shouldRepaint(covariant _VideoCropPainter oldDelegate) =>
      oldDelegate.crop != crop;
}
