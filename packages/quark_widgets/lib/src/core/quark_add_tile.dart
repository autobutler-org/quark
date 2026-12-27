import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../theme/quark_tokens.dart';

/// A tile that adds one more of a row of things, such as a new slide at the
/// end of a strip of slide thumbnails: a dashed outline the size of its
/// neighbors around a plus.
///
/// It fills the box its parent gives it, so the caller sizes it to match
/// the tiles beside it. A null [onPressed] draws it disabled.
///
/// Key prefixes: none of its own; the caller's key is on the tile, which is
/// what a test or a `.probe` script taps.
///
/// ```dart
/// SizedBox(
///   width: 96,
///   height: 54,
///   child: QuarkAddTile(
///     key: const ValueKey('slide_panel_add'),
///     tooltip: 'New slide',
///     onPressed: addSlide,
///   ),
/// );
/// ```
class QuarkAddTile extends StatelessWidget {
  /// Creates a tile that does [onPressed], described by [tooltip].
  const QuarkAddTile({required this.tooltip, this.onPressed, super.key});

  /// What the tile adds, for hover and screen readers, such as "New slide".
  final String tooltip;

  /// Adds the thing; null draws the tile disabled.
  final VoidCallback? onPressed;

  /// The length of each dash and of each gap between them.
  static const double dash = 4;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final color = onPressed == null ? tokens.border : tokens.mutedForeground;
    final radius = BorderRadius.circular(tokens.radiusSm);
    return Semantics(
      button: true,
      enabled: onPressed != null,
      label: tooltip,
      onTap: onPressed,
      excludeSemantics: true,
      child: Tooltip(
        message: tooltip,
        excludeFromSemantics: true,
        child: InkWell(
          mouseCursor: WidgetStateMouseCursor.clickable,
          onTap: onPressed,
          borderRadius: radius,
          child: CustomPaint(
            painter: _DashedOutlinePainter(
              color: color,
              radius: tokens.radiusSm,
            ),
            child: Center(child: Icon(QuarkIcons.add, color: color)),
          ),
        ),
      ),
    );
  }
}

/// Paints a dashed rounded rectangle just inside the box.
class _DashedOutlinePainter extends CustomPainter {
  const _DashedOutlinePainter({required this.color, required this.radius});

  final Color color;
  final double radius;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5;
    final outline = Path()
      ..addRRect(
        RRect.fromRectAndRadius(
          (Offset.zero & size).deflate(1),
          Radius.circular(radius),
        ),
      );
    for (final metric in outline.computeMetrics()) {
      for (var d = 0.0; d < metric.length; d += 2 * QuarkAddTile.dash) {
        canvas.drawPath(metric.extractPath(d, d + QuarkAddTile.dash), paint);
      }
    }
  }

  @override
  bool shouldRepaint(_DashedOutlinePainter oldDelegate) =>
      oldDelegate.color != color || oldDelegate.radius != radius;
}
