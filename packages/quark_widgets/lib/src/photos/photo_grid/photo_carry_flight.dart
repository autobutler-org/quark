import 'package:material_ui/material_ui.dart';

import '../../theme/reduce_motion.dart';

/// Flies the picture of carried photos from where they were let go to where
/// they belong: into the album that took them, or back to their tile.
class PhotoCarryFlight extends StatelessWidget {
  /// Creates a flight of [child] from [from] to [to], in the overlay's space.
  const PhotoCarryFlight({
    required this.from,
    required this.to,
    required this.fades,
    required this.onEnd,
    required this.child,
    super.key,
  });

  /// How long the flight takes.
  static const Duration duration = Duration(milliseconds: 220);

  /// Shows a flight over the whole app and takes it away once it lands. The
  /// rects are global. Does nothing under reduced motion.
  static void show(
    BuildContext context, {
    required Rect from,
    required Rect to,
    required bool fades,
    required Widget child,
  }) {
    if (reduceMotionOf(context)) return;
    final overlay = Overlay.maybeOf(context, rootOverlay: true);
    final box = overlay?.context.findRenderObject();
    if (overlay == null || box is! RenderBox) return;
    final origin = box.localToGlobal(Offset.zero);
    late final OverlayEntry entry;
    entry = OverlayEntry(
      builder: (_) => PhotoCarryFlight(
        from: from.shift(-origin),
        to: to.shift(-origin),
        fades: fades,
        onEnd: () {
          entry
            ..remove()
            ..dispose();
        },
        child: child,
      ),
    );
    overlay.insert(entry);
  }

  /// Where the picture starts.
  final Rect from;

  /// Where it ends, scaled to fit inside.
  final Rect to;

  /// Whether it fades as it goes, for photos going into an album.
  final bool fades;

  /// Called once it has landed.
  final VoidCallback onEnd;

  /// The picture.
  final Widget child;

  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<double>(
    tween: Tween(begin: 0, end: 1),
    duration: duration,
    curve: Curves.easeInOutCubic,
    onEnd: onEnd,
    child: child,
    builder: (context, t, child) {
      final end = (to.shortestSide / from.shortestSide).clamp(0.05, 4.0);
      final center = Offset.lerp(from.center, to.center, t)!;
      return Positioned.fromRect(
        rect: Rect.fromCenter(
          center: center,
          width: from.width,
          height: from.height,
        ),
        child: IgnorePointer(
          child: Opacity(
            opacity: fades ? 1 - t * 0.8 : 1,
            child: Transform.scale(scale: 1 + (end - 1) * t, child: child),
          ),
        ),
      );
    },
  );
}
