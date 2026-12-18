import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';

import '../../theme/quark_tokens.dart';

/// Paints a single teardrop selection handle stem and knob.
class BookSelectionHandlePainter extends CustomPainter {
  /// Creates a handle painter in [color] for the start or end handle.
  const BookSelectionHandlePainter({
    required this.color,
    required this.stemHeight,
    required this.knobRadius,
    required this.isStart,
  });

  /// Fill color of the stem and knob.
  final Color color;

  /// Height of the vertical caret bar matching the line height.
  final double stemHeight;

  /// Radius of the circular/teardrop knob below the stem.
  final double knobRadius;

  /// Whether this is the leading (start) handle rather than the trailing one.
  final bool isStart;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..color = color;
    final stemX = size.width / 2;
    canvas.drawRect(Rect.fromLTWH(stemX - 1, 0, 2, stemHeight), paint);

    // Draw a teardrop pointing up toward the selection edge.
    final centerY = stemHeight + knobRadius;
    final centerX = isStart
        ? stemX - knobRadius * 0.65
        : stemX + knobRadius * 0.65;
    canvas.drawCircle(Offset(centerX, centerY), knobRadius, paint);
    final path = Path()
      ..moveTo(stemX, stemHeight)
      ..lineTo(centerX, centerY - knobRadius)
      ..lineTo(centerX, centerY)
      ..close();
    canvas.drawPath(path, paint);
  }

  @override
  bool shouldRepaint(BookSelectionHandlePainter oldDelegate) =>
      oldDelegate.color != color ||
      oldDelegate.stemHeight != stemHeight ||
      oldDelegate.knobRadius != knobRadius ||
      oldDelegate.isStart != isStart;
}

/// One draggable selection handle (start or end) drawn on `BookSelectionOverlay`.
///
/// Offers a 48dp hit target centered on the teardrop knob so dragging with a
/// finger or mouse starts immediately and cleanly.
class BookSelectionHandle extends StatelessWidget {
  /// Creates a selection handle anchored at [caretRect].
  const BookSelectionHandle({
    required this.caretRect,
    required this.isStart,
    required this.onDragStart,
    required this.onDragUpdate,
    required this.onDragEnd,
    super.key,
  });

  /// Minimum interactive hit-target width and height.
  static const double hitSize = 48;

  /// Radius of the visible handle knob below the line.
  static const double knobRadius = 7;

  /// Vertical offset from the knob center up into the text line.
  static const double textSampleOffset = 10;

  /// The caret edge in overlay coordinates.
  final Rect caretRect;

  /// Whether this is the start handle (`true`) or end handle (`false`).
  final bool isStart;

  /// Called when the reader begins dragging this handle.
  final VoidCallback onDragStart;

  /// Called with the adjusted global text point as the handle moves.
  final ValueChanged<Offset> onDragUpdate;

  /// Called when dragging ends or cancels.
  final VoidCallback onDragEnd;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final color =
        Theme.of(context).textSelectionTheme.selectionHandleColor ??
        tokens.primary;
    final stemHeight = math.max(12.0, caretRect.height);
    final totalHeight = math.max(hitSize, stemHeight + knobRadius * 2 + 8);
    final left = caretRect.left - hitSize / 2;
    final top = caretRect.top;

    return Positioned(
      left: left,
      top: top,
      width: hitSize,
      height: totalHeight,
      child: Semantics(
        label: isStart ? 'Selection start handle' : 'Selection end handle',
        child: MouseRegion(
          cursor: SystemMouseCursors.grab,
          child: GestureDetector(
            key: ValueKey(
              isStart
                  ? 'book_selection_handle_start'
                  : 'book_selection_handle_end',
            ),
            behavior: HitTestBehavior.opaque,
            dragStartBehavior: DragStartBehavior.down,
            onPanStart: (_) => onDragStart(),
            onPanUpdate: (details) => onDragUpdate(
              details.globalPosition - const Offset(0, textSampleOffset),
            ),
            onPanEnd: (_) => onDragEnd(),
            onPanCancel: onDragEnd,
            child: CustomPaint(
              painter: BookSelectionHandlePainter(
                color: color,
                stemHeight: stemHeight,
                knobRadius: knobRadius,
                isStart: isStart,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
