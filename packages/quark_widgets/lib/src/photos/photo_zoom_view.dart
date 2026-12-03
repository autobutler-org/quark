import 'package:material_ui/material_ui.dart';

import '../models/photo_zoom_level.dart';
import '../theme/reduce_motion.dart';

/// Switches a photo library between its zoom levels on a pinch, and
/// animates the change (#4173).
///
/// [child] is what the caller draws at [level]: the scroll view holding a
/// `PhotoYearsView`, a `PhotoMonthsView` or a `PhotoGrid` under day headers.
/// A pinch that ends with the fingers closer together calls [onLevelChanged]
/// with the level one step out (days, then months, then years), and one that
/// ends with them spread calls it with the level one step in. A trackpad
/// pinch does the same. A pinch past the outermost or innermost level, or
/// too small to count, calls nothing.
///
/// The pinch is watched rather than claimed: the pointers still reach
/// [child], so the scroll view under two fingers scrolls as it always did,
/// and a one-finger drag is never mistaken for a pinch. The caller decides
/// whether to follow the request, and a level set any other way (a tap on a
/// year, a toolbar toggle) animates the same.
///
/// The new level fades and settles in from slightly larger or smaller,
/// matching the direction of the zoom. Under reduced motion it swaps at once.
///
/// Keys: `photo_zoom_view` on the view, `photo_zoom_<level>` on the subtree
/// shown at each level (`photo_zoom_years`, `photo_zoom_months`,
/// `photo_zoom_days`).
///
/// ```dart
/// PhotoZoomView(
///   level: controller.zoomLevel,
///   onLevelChanged: controller.setZoomLevel,
///   child: CustomScrollView(slivers: [levelSliver]),
/// );
/// ```
class PhotoZoomView extends StatefulWidget {
  /// Creates a view showing [child] at [level].
  const PhotoZoomView({
    required this.level,
    required this.onLevelChanged,
    required this.child,
    super.key,
  });

  /// How a pinch has to end, as the ratio of the finger spread at the end to
  /// the start, to zoom out: closer than this.
  static const double zoomOutScale = 0.75;

  /// How a pinch has to end to zoom in: spread wider than this.
  static const double zoomInScale = 1.33;

  /// How long the change between levels animates.
  static const Duration transition = Duration(milliseconds: 220);

  /// The level [child] is drawn at.
  final PhotoZoomLevel level;

  /// Called with the level a pinch asks for.
  final ValueChanged<PhotoZoomLevel> onLevelChanged;

  /// The library at [level].
  final Widget child;

  @override
  State<PhotoZoomView> createState() => _PhotoZoomViewState();
}

class _PhotoZoomViewState extends State<PhotoZoomView> {
  final Map<int, Offset> _touches = {};

  /// The spread of the first two fingers when the second came down, or null
  /// with no pinch running.
  double? _startSpan;
  double _scale = 1;

  /// Whether the last change of level zoomed in, which way the new level
  /// settles from.
  bool _zoomedIn = false;

  @override
  void didUpdateWidget(PhotoZoomView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.level != widget.level) {
      _zoomedIn = widget.level.index > oldWidget.level.index;
    }
  }

  double get _span {
    final points = _touches.values.take(2).toList();
    return (points[0] - points[1]).distance;
  }

  void _down(PointerDownEvent event) {
    _touches[event.pointer] = event.localPosition;
    if (_touches.length == 2) {
      _startSpan = _span;
      _scale = 1;
    }
  }

  void _move(PointerMoveEvent event) {
    if (!_touches.containsKey(event.pointer)) return;
    _touches[event.pointer] = event.localPosition;
    final start = _startSpan;
    if (start != null && start > 0 && _touches.length >= 2) {
      _scale = _span / start;
    }
  }

  void _lift(PointerEvent event) {
    if (_touches.remove(event.pointer) == null) return;
    if (_startSpan != null && _touches.length < 2) {
      _startSpan = null;
      _finish();
    }
  }

  void _finish() {
    final scale = _scale;
    _scale = 1;
    final next = scale <= PhotoZoomView.zoomOutScale
        ? widget.level.zoomedOut
        : scale >= PhotoZoomView.zoomInScale
        ? widget.level.zoomedIn
        : null;
    if (next != null) widget.onLevelChanged(next);
  }

  @override
  Widget build(BuildContext context) {
    final reduce = reduceMotionOf(context);
    return Listener(
      key: const ValueKey('photo_zoom_view'),
      onPointerDown: _down,
      onPointerMove: _move,
      onPointerUp: _lift,
      onPointerCancel: _lift,
      onPointerPanZoomStart: (_) => _scale = 1,
      onPointerPanZoomUpdate: (event) => _scale = event.scale,
      onPointerPanZoomEnd: (_) => _finish(),
      child: AnimatedSwitcher(
        duration: reduce ? Duration.zero : PhotoZoomView.transition,
        switchInCurve: Curves.easeOutCubic,
        switchOutCurve: Curves.easeInCubic,
        transitionBuilder: (child, animation) {
          // Zooming in, the new level grows into place; zooming out, it
          // shrinks into place.
          final from = _zoomedIn ? 0.92 : 1.08;
          return FadeTransition(
            opacity: animation,
            child: ScaleTransition(
              scale: Tween<double>(begin: from, end: 1).animate(animation),
              child: child,
            ),
          );
        },
        child: KeyedSubtree(
          key: ValueKey('photo_zoom_${widget.level.name}'),
          child: widget.child,
        ),
      ),
    );
  }
}
