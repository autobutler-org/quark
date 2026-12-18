import 'package:material_ui/material_ui.dart';

import '../../theme/quark_tokens.dart';

/// Small ribbon drawn in the top corner of a bookmarked book page (#4870).
///
/// Painted in `QuarkTokens.primary` so it stays legible across light, dark,
/// sepia, black, and custom reader palettes alike. Pointer events pass straight
/// through so tapping the top corner still turns pages or interacts with text.
class BookBookmarkRibbon extends StatelessWidget {
  /// Creates a corner bookmark ribbon.
  const BookBookmarkRibbon({super.key});

  /// Logical size of the ribbon pennant.
  static const Size ribbonSize = Size(16, 26);

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    return Semantics(
      container: true,
      label: 'Bookmarked page',
      child: IgnorePointer(
        child: CustomPaint(
          size: ribbonSize,
          painter: _BookmarkRibbonPainter(color: tokens.primary),
        ),
      ),
    );
  }
}

class _BookmarkRibbonPainter extends CustomPainter {
  const _BookmarkRibbonPainter({required this.color});

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final path = Path()
      ..moveTo(0, 0)
      ..lineTo(size.width, 0)
      ..lineTo(size.width, size.height)
      ..lineTo(size.width / 2, size.height - 6)
      ..lineTo(0, size.height)
      ..close();
    canvas.drawPath(path, Paint()..color = color);
  }

  @override
  bool shouldRepaint(_BookmarkRibbonPainter oldDelegate) =>
      oldDelegate.color != color;
}
