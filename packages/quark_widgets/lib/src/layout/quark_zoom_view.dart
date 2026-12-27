import 'package:material_ui/material_ui.dart';

import '../theme/reduce_motion.dart';

/// A picture that zooms the way a phone's photos do: a pinch or a scroll wheel
/// zooms, a drag pans while zoomed in, and a double-tap zooms in around the
/// point tapped and back out (#5730).
///
/// It fills the space it is given, and so does [child], which is centered by
/// whoever builds it. The zoom is this widget's own, as a scroll position is;
/// [onZoomedInChanged] tells a caller that has another use for a drag, such as
/// a swipe down to close, when the drags belong to the picture. A pinch that
/// ends a hair above life size settles back to it, so that a picture that
/// looks its usual size is.
///
/// The double-tap and the settle animate over [zoomDuration]. Under reduced
/// motion they land at once.
///
/// Key prefixes: none. Pass a key to address it from a `.probe` script.
///
/// ```dart
/// QuarkZoomView(
///   maxScale: 8,
///   onZoomedInChanged: (zoomedIn) => setState(() => _zoomedIn = zoomedIn),
///   child: Center(child: picture),
/// );
/// ```
class QuarkZoomView extends StatefulWidget {
  /// Creates a zoomable view of [child].
  const QuarkZoomView({
    required this.child,
    this.minScale = 1,
    this.maxScale = 5,
    this.onZoomedInChanged,
    super.key,
  }) : assert(minScale > 0, 'minScale must be positive'),
       assert(maxScale >= minScale, 'maxScale cannot be below minScale');

  /// How far a double-tap zooms in, up to [maxScale].
  static const double doubleTapScale = 2;

  /// How long a double-tap's zoom, or the settle back to life size, takes.
  static const Duration zoomDuration = Duration(milliseconds: 220);

  /// The scale above which the picture counts as zoomed in. Just over 1, since
  /// a scale worked out from two fingers is rarely 1 to the last bit.
  static const double zoomedInScale = 1.01;

  /// A pinch that ends between life size and this settles back to it.
  static const double settleScale = 1.1;

  /// The picture.
  final Widget child;

  /// The smallest zoom allowed.
  final double minScale;

  /// The largest zoom allowed.
  final double maxScale;

  /// Called when the picture becomes zoomed in, and when it stops being.
  final ValueChanged<bool>? onZoomedInChanged;

  @override
  State<QuarkZoomView> createState() => _QuarkZoomViewState();
}

class _QuarkZoomViewState extends State<QuarkZoomView>
    with SingleTickerProviderStateMixin {
  final _transform = TransformationController();
  late final _animation = AnimationController(
    vsync: this,
    duration: QuarkZoomView.zoomDuration,
  )..addListener(_onTick);

  /// The zoom running now, or null. While it runs nothing else moves the
  /// picture: [InteractiveViewer] starts a glide of its own as a pinch ends.
  Animation<Matrix4>? _zooming;
  Offset _doubleTapAt = Offset.zero;
  bool _zoomedIn = false;

  /// Whether the gesture under way is a pinch rather than a scroll wheel,
  /// whose first notches pass through [QuarkZoomView.settleScale].
  bool _pinching = false;

  double get _scale => _transform.value.getMaxScaleOnAxis();

  @override
  void initState() {
    super.initState();
    _transform.addListener(_onTransform);
  }

  @override
  void dispose() {
    _animation.dispose();
    _transform.dispose();
    super.dispose();
  }

  void _onTick() {
    final zooming = _zooming;
    if (zooming == null) return;
    _transform.value = zooming.value;
    if (_animation.isCompleted) _zooming = null;
  }

  void _onTransform() {
    final held = _zooming?.value;
    if (held != null && held != _transform.value) {
      _transform.value = held;
      return;
    }
    final zoomedIn = _scale > QuarkZoomView.zoomedInScale;
    if (zoomedIn == _zoomedIn) return;
    _zoomedIn = zoomedIn;
    widget.onZoomedInChanged?.call(zoomedIn);
  }

  void _zoomTo(Matrix4 target) {
    _zooming = null;
    if (reduceMotionOf(context)) {
      _transform.value = target;
      return;
    }
    _zooming = Matrix4Tween(
      begin: _transform.value,
      end: target,
    ).chain(CurveTween(curve: Curves.easeOutCubic)).animate(_animation);
    _animation.forward(from: 0);
  }

  void _onDoubleTap() {
    if (_zoomedIn) {
      _zoomTo(Matrix4.identity());
      return;
    }
    final scale = QuarkZoomView.doubleTapScale.clamp(
      widget.minScale,
      widget.maxScale,
    );
    // Keeps the point tapped under the finger.
    final by = -_doubleTapAt * (scale - 1);
    _zoomTo(
      Matrix4.translationValues(by.dx, by.dy, 0)
        ..multiply(Matrix4.diagonal3Values(scale, scale, 1)),
    );
  }

  void _onInteractionStart(ScaleStartDetails details) {
    // A finger landing mid-zoom takes the picture from there.
    _zooming = null;
    _pinching = details.pointerCount > 0;
  }

  void _onInteractionEnd(ScaleEndDetails _) {
    if (_pinching && _scale > 1 && _scale < QuarkZoomView.settleScale) {
      _zoomTo(Matrix4.identity());
    }
  }

  @override
  Widget build(BuildContext context) => GestureDetector(
    onDoubleTapDown: (details) => _doubleTapAt = details.localPosition,
    onDoubleTap: _onDoubleTap,
    child: InteractiveViewer(
      transformationController: _transform,
      minScale: widget.minScale,
      maxScale: widget.maxScale,
      onInteractionStart: _onInteractionStart,
      onInteractionEnd: _onInteractionEnd,
      child: SizedBox.expand(child: widget.child),
    ),
  );
}
