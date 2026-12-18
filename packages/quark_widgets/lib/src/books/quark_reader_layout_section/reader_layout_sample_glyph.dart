import 'dart:ui' show lerpDouble;

import 'package:material_ui/material_ui.dart';

import '../../theme/quark_tokens.dart';

/// Which miniature page diagram [ReaderLayoutSampleGlyph] paints.
enum ReaderLayoutGlyphKind {
  /// Three lines whose vertical spacing opens from tight to double.
  lineSpacing,

  /// A page frame whose inner text lines narrow as side margins widen.
  margin,

  /// Two flush-left paragraphs separated by a blank vertical gap.
  paragraphGap,

  /// Two paragraphs with no vertical gap and an indented first line each.
  paragraphIndent,
}

/// A small visual sample icon for a layout option in
/// `QuarkReaderLayoutSection`: paints lines, margins, or paragraph shapes in
/// the button's foreground color without scaling out of its box.
class ReaderLayoutSampleGlyph extends StatelessWidget {
  /// Paints three lines spaced according to [fraction] (`0` tight, `1` double).
  const ReaderLayoutSampleGlyph.lineSpacing({required this.fraction, super.key})
    : kind = ReaderLayoutGlyphKind.lineSpacing;

  /// Paints a page frame with margins sized by [fraction] (`0` narrow, `1`
  /// wide).
  const ReaderLayoutSampleGlyph.margin({required this.fraction, super.key})
    : kind = ReaderLayoutGlyphKind.margin;

  /// Paints two flush-left paragraphs separated by a vertical gap.
  const ReaderLayoutSampleGlyph.paragraphGap({super.key})
    : kind = ReaderLayoutGlyphKind.paragraphGap,
      fraction = 0;

  /// Paints two consecutive paragraphs with indented first lines.
  const ReaderLayoutSampleGlyph.paragraphIndent({super.key})
    : kind = ReaderLayoutGlyphKind.paragraphIndent,
      fraction = 0;

  /// The square logical size of the diagram.
  static const double glyphSize = 24;

  /// Which diagram to paint.
  final ReaderLayoutGlyphKind kind;

  /// Position along a multi-step scale (`0.0` to `1.0`), used by
  /// [ReaderLayoutGlyphKind.lineSpacing] and [ReaderLayoutGlyphKind.margin].
  final double fraction;

  @override
  Widget build(BuildContext context) {
    final color =
        IconTheme.of(context).color ??
        DefaultTextStyle.of(context).style.color ??
        QuarkTokens.of(context).foreground;
    return SizedBox.square(
      dimension: glyphSize,
      child: CustomPaint(
        painter: _ReaderLayoutGlyphPainter(
          kind: kind,
          fraction: fraction.clamp(0.0, 1.0),
          color: color,
        ),
      ),
    );
  }
}

class _ReaderLayoutGlyphPainter extends CustomPainter {
  const _ReaderLayoutGlyphPainter({
    required this.kind,
    required this.fraction,
    required this.color,
  });

  final ReaderLayoutGlyphKind kind;
  final double fraction;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final stroke = Paint()
      ..color = color
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round
      ..style = PaintingStyle.stroke;

    switch (kind) {
      case ReaderLayoutGlyphKind.lineSpacing:
        final gap = lerpDouble(4.5, 9.5, fraction)!;
        final centerY = size.height / 2;
        final left = size.width * 0.12;
        final right = size.width * 0.88;
        final shortRight = size.width * 0.68;
        canvas.drawLine(
          Offset(left, centerY - gap),
          Offset(right, centerY - gap),
          stroke,
        );
        canvas.drawLine(Offset(left, centerY), Offset(right, centerY), stroke);
        canvas.drawLine(
          Offset(left, centerY + gap),
          Offset(shortRight, centerY + gap),
          stroke,
        );

      case ReaderLayoutGlyphKind.margin:
        final frame = Paint()
          ..color = color.withValues(alpha: 0.38)
          ..strokeWidth = 1.25
          ..style = PaintingStyle.stroke;
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(1, 1, size.width - 2, size.height - 2),
            const Radius.circular(3),
          ),
          frame,
        );
        final inset = lerpDouble(3.5, 8.0, fraction)!;
        final left = inset;
        final right = size.width - inset;
        stroke.strokeWidth = 1.75;
        for (var i = 0; i < 4; i++) {
          final y = 5.5 + i * 4.3;
          final lineEnd = i == 3 ? left + (right - left) * 0.72 : right;
          canvas.drawLine(Offset(left, y), Offset(lineEnd, y), stroke);
        }

      case ReaderLayoutGlyphKind.paragraphGap:
        final left = size.width * 0.12;
        final right = size.width * 0.88;
        final shortRight = size.width * 0.66;
        canvas.drawLine(Offset(left, 4), Offset(right, 4), stroke);
        canvas.drawLine(Offset(left, 8.5), Offset(shortRight, 8.5), stroke);
        canvas.drawLine(Offset(left, 15.5), Offset(right, 15.5), stroke);
        canvas.drawLine(Offset(left, 20), Offset(shortRight, 20), stroke);

      case ReaderLayoutGlyphKind.paragraphIndent:
        final left = size.width * 0.12;
        final indent = size.width * 0.34;
        final right = size.width * 0.88;
        final shortRight = size.width * 0.68;
        canvas.drawLine(Offset(indent, 4.5), Offset(right, 4.5), stroke);
        canvas.drawLine(Offset(left, 9.5), Offset(shortRight, 9.5), stroke);
        canvas.drawLine(Offset(indent, 14.5), Offset(right, 14.5), stroke);
        canvas.drawLine(Offset(left, 19.5), Offset(shortRight, 19.5), stroke);
    }
  }

  @override
  bool shouldRepaint(_ReaderLayoutGlyphPainter oldDelegate) =>
      oldDelegate.kind != kind ||
      oldDelegate.fraction != fraction ||
      oldDelegate.color != color;
}
