import 'dart:async' show StreamSubscription;
import 'dart:math' as math;
import 'dart:ui' show PointerDeviceKind;

import 'package:material_ui/material_ui.dart';

import '../theme/reduce_motion.dart';
import 'panorama_view/no_fling_scroll_physics.dart';

/// A panorama at the full height of the space it is given, dragged or swiped
/// left and right to pan along it. It opens on the middle of the photo.
///
/// A mouse drags it as a finger does, and a trackpad or a sideways scroll
/// pans it too. An optional [lookDeltas] stream lets a device's gyroscope pan
/// horizontally as the phone turns, adding seamlessly with touch drags. A
/// fling keeps it sliding, except under reduced motion, from `reduceMotionOf`
/// (Android's "Remove animations", the browser's `prefers-reduced-motion`, or
/// iOS Reduce Motion), where it stops where the drag ends.
///
/// The photo comes in as an [ImageProvider], so the caller chooses its
/// resolution: a `ResizeImage` at the screen's height is all the detail a
/// panorama shown at full height can use.
///
/// Key prefixes: `panorama_view` on the scrolling strip.
///
/// ```dart
/// PanoramaView(image: MemoryImage(bytes));
/// ```
class PanoramaView extends StatefulWidget {
  /// Creates the view of [image].
  const PanoramaView({
    required this.image,
    this.lookDeltas,
    this.semanticLabel,
    super.key,
  });

  /// The panorama to show.
  final ImageProvider image;

  /// Optional stream of incremental `(dYaw, dPitch)` look deltas in radians;
  /// `dx` pans horizontally and `dy` is ignored. Null disables motion look.
  final Stream<Offset>? lookDeltas;

  /// What a screen reader says the photo is; null leaves it unnamed.
  final String? semanticLabel;

  @override
  State<PanoramaView> createState() => _PanoramaViewState();
}

class _PanoramaViewState extends State<PanoramaView>
    with WidgetsBindingObserver {
  /// Vertical field of view used to translate yaw radians to horizontal scroll
  /// pixels at the same angular rate as `SphereView`.
  static const double _verticalFieldOfView = 75 * math.pi / 180;

  final ScrollController _scroll = ScrollController();
  StreamSubscription<Offset>? _lookSub;

  /// Whether the strip has been scrolled to its middle since its photo
  /// arrived; the extent is only known once the photo has decoded.
  bool _centered = false;
  bool _reduceMotion = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _subscribeLookDeltas();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduceMotion = reduceMotionOf(context);
  }

  @override
  void didChangeAccessibilityFeatures() =>
      setState(() => _reduceMotion = reduceMotionOf(context));

  @override
  void didUpdateWidget(PanoramaView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.image != widget.image) _centered = false;
    if (oldWidget.lookDeltas != widget.lookDeltas) _subscribeLookDeltas();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _lookSub?.cancel();
    _scroll.dispose();
    super.dispose();
  }

  void _subscribeLookDeltas() {
    _lookSub?.cancel();
    _lookSub = widget.lookDeltas?.listen(_onLookDelta);
  }

  void _onLookDelta(Offset delta) {
    if (delta.dx == 0 || !_scroll.hasClients) return;
    final height = context.size?.height ?? 0;
    if (height <= 0) return;
    final position = _scroll.position;
    if (position.maxScrollExtent <= 0) return;
    final target = (position.pixels + delta.dx * height / _verticalFieldOfView)
        .clamp(position.minScrollExtent, position.maxScrollExtent);
    if (target == position.pixels) return;
    if (position.isScrollingNotifier.value) {
      position.setPixels(target);
    } else {
      _scroll.jumpTo(target);
    }
  }

  bool _onMetrics(ScrollMetricsNotification notification) {
    final max = notification.metrics.maxScrollExtent;
    if (!_centered && max > 0) {
      _centered = true;
      _scroll.jumpTo(max / 2);
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) =>
          NotificationListener<ScrollMetricsNotification>(
            onNotification: _onMetrics,
            child: ScrollConfiguration(
              // A mouse drags the strip too: it is the only way along it
              // without a trackpad.
              behavior: ScrollConfiguration.of(context).copyWith(
                dragDevices: PointerDeviceKind.values.toSet(),
                scrollbars: false,
              ),
              child: SingleChildScrollView(
                key: const ValueKey('panorama_view'),
                controller: _scroll,
                scrollDirection: Axis.horizontal,
                physics: _reduceMotion
                    ? const NoFlingScrollPhysics()
                    : const ClampingScrollPhysics(),
                child: Image(
                  image: widget.image,
                  height: constraints.maxHeight,
                  fit: BoxFit.fitHeight,
                  semanticLabel: widget.semanticLabel,
                  gaplessPlayback: true,
                ),
              ),
            ),
          ),
    );
  }
}
