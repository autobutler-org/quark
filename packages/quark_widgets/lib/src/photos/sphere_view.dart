import 'dart:async' show StreamSubscription;
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart'
    show PointerScrollEvent, PointerSignalEvent;
import 'package:flutter/scheduler.dart' show Ticker;
import 'package:material_ui/material_ui.dart';

import '../core/quark_loader.dart';
import '../theme/reduce_motion.dart';
import 'sphere_view/sphere_painter.dart';

/// A 360 photo seen from inside its sphere: drag to look around, all the way
/// round, pinch or scroll the mouse wheel to zoom, and optionally feed
/// [lookDeltas] from a device gyroscope so turning the phone turns the view
/// too. Dragging and [lookDeltas] add together.
///
/// The image is equirectangular, the shape a Photo Sphere, an Insta360 or a
/// Ricoh Theta writes: twice as wide as tall, longitude across and latitude
/// down. It is drawn on the device, as a sphere of small triangles with the
/// photo as their texture, so no viewer service ever sees it. A phone's
/// photo sphere often leaves out the sky and the ground: [coverTop] and
/// [coverBottom] say which band of the sphere the image fills, and the rest
/// stays black.
///
/// It opens looking at the middle of the photo. A drag that ends moving keeps
/// turning and slows to a stop, except under reduced motion, from
/// `reduceMotionOf` (Android's "Remove animations", the browser's
/// `prefers-reduced-motion`, or iOS Reduce Motion), where it stops where the
/// drag ends. A spinner shows while the photo decodes.
///
/// The photo comes in as an [ImageProvider], so the caller picks its
/// resolution: a phone cannot hold a texture much over 4096 pixels wide, so a
/// `ResizeImage` that keeps it under that is the safe choice.
///
/// Key prefixes: `sphere_view` on the view.
///
/// ```dart
/// SphereView(
///   image: ResizeImage(MemoryImage(bytes), width: 4096, allowUpscaling: false),
///   coverTop: projection.coverTop,
///   coverBottom: projection.coverBottom,
/// );
/// ```
class SphereView extends StatefulWidget {
  /// Creates the view of [image].
  const SphereView({
    required this.image,
    this.coverTop = 0,
    this.coverBottom = 1,
    this.lookDeltas,
    this.semanticLabel,
    super.key,
  });

  /// The equirectangular photo to look around in.
  final ImageProvider image;

  /// How far down the full sphere the image starts, from 0 at the zenith to
  /// 1 at the nadir.
  final double coverTop;

  /// How far down the full sphere the image ends, from 0 to 1.
  final double coverBottom;

  /// Optional stream of incremental `(dYaw, dPitch)` camera deltas in radians,
  /// such as from a phone's gyroscope; null disables motion look.
  final Stream<Offset>? lookDeltas;

  /// What a screen reader says the photo is; null leaves it unnamed.
  final String? semanticLabel;

  /// The vertical field of view it opens at, in degrees.
  static const double initialFieldOfView = 75;

  /// The narrowest field of view a pinch zooms in to, in degrees.
  static const double minFieldOfView = 30;

  /// The widest field of view a pinch zooms out to, in degrees. Wider bends
  /// the edges of the screen past what reads as a photo.
  static const double maxFieldOfView = 100;

  @override
  State<SphereView> createState() => SphereViewState();
}

/// The camera of a [SphereView]: where it looks and how wide, and the photo
/// once decoded. Public for tests to read the camera; callers never need it.
class SphereViewState extends State<SphereView>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  /// How far the camera has turned right from the photo's middle, in
  /// radians, kept within one turn either way.
  double get yaw => _yaw;

  /// How far the camera has tilted up, in radians.
  double get pitch => _pitch;

  /// The vertical field of view, in radians.
  double get fieldOfView => _fov;

  double _yaw = 0;
  double _pitch = 0;
  double _fov = SphereView.initialFieldOfView * math.pi / 180;
  double _scaleStartFov = 0;
  bool _reduceMotion = false;

  ui.Image? _image;
  ImageStream? _stream;
  late final ImageStreamListener _listener = ImageStreamListener(_onImage);
  StreamSubscription<Offset>? _lookSub;

  /// The turn still left from a drag that ended moving, in radians a second.
  Offset _spin = Offset.zero;
  Duration _lastTick = Duration.zero;
  late final Ticker _ticker = createTicker(_onTick);

  /// How fast the spin a drag leaves slows: the share of it kept after a
  /// second.
  static const double _spinKeptPerSecond = 0.05;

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
    _resolve();
  }

  @override
  void didUpdateWidget(SphereView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.image != widget.image) {
      _yaw = 0;
      _pitch = 0;
      _resolve();
    }
    if (oldWidget.lookDeltas != widget.lookDeltas) {
      _subscribeLookDeltas();
    }
  }

  @override
  void didChangeAccessibilityFeatures() {
    setState(() => _reduceMotion = reduceMotionOf(context));
    if (_reduceMotion) _stopSpin();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _lookSub?.cancel();
    _ticker.dispose();
    _stream?.removeListener(_listener);
    _image?.dispose();
    super.dispose();
  }

  void _subscribeLookDeltas() {
    _lookSub?.cancel();
    _lookSub = widget.lookDeltas?.listen(
      (delta) => _applyAngles(delta.dx, delta.dy),
    );
  }

  void _resolve() {
    final stream = widget.image.resolve(createLocalImageConfiguration(context));
    if (stream.key == _stream?.key) return;
    _stream?.removeListener(_listener);
    _stream = stream..addListener(_listener);
  }

  void _onImage(ImageInfo info, bool _) {
    if (!mounted) {
      info.dispose();
      return;
    }
    setState(() {
      _image?.dispose();
      _image = info.image;
    });
  }

  /// Radians the camera turns for each pixel a finger moves, so the photo
  /// under the finger stays under it.
  double _radiansPerPixel(Size size) =>
      size.height > 0 ? _fov / size.height : 0;

  void _look(Offset delta) {
    final size = context.size ?? Size.zero;
    final perPixel = _radiansPerPixel(size);
    _applyAngles(-delta.dx * perPixel, delta.dy * perPixel);
  }

  void _applyAngles(double dYaw, double dPitch) {
    if (dYaw == 0 && dPitch == 0) return;
    // Within the sphere: never past straight up or straight down.
    const limit = math.pi / 2 - 0.01;
    setState(() {
      _yaw = (_yaw + dYaw + math.pi) % (2 * math.pi) - math.pi;
      _pitch = (_pitch + dPitch).clamp(-limit, limit);
    });
  }

  void _zoomTo(double fov) {
    const degrees = math.pi / 180;
    setState(
      () => _fov = fov.clamp(
        SphereView.minFieldOfView * degrees,
        SphereView.maxFieldOfView * degrees,
      ),
    );
  }

  void _onScaleStart(ScaleStartDetails details) {
    _stopSpin();
    _scaleStartFov = _fov;
  }

  void _onScaleUpdate(ScaleUpdateDetails details) {
    _look(details.focalPointDelta);
    if (details.pointerCount > 1) _zoomTo(_scaleStartFov / details.scale);
  }

  void _onScaleEnd(ScaleEndDetails details) {
    if (_reduceMotion || details.pointerCount > 0) return;
    _spin = details.velocity.pixelsPerSecond;
    if (_spin.distance < 1) return;
    _lastTick = Duration.zero;
    _ticker.start();
  }

  void _onTick(Duration elapsed) {
    final seconds = (elapsed - _lastTick).inMicroseconds / 1e6;
    _lastTick = elapsed;
    _look(_spin * seconds);
    _spin *= math.pow(_spinKeptPerSecond, seconds).toDouble();
    if (_spin.distance < 5) _stopSpin();
  }

  void _stopSpin() {
    _spin = Offset.zero;
    if (_ticker.isActive) _ticker.stop();
  }

  void _onPointerSignal(PointerSignalEvent event) {
    if (event is PointerScrollEvent) {
      _zoomTo(_fov * math.exp(event.scrollDelta.dy * 0.002));
    }
  }

  @override
  Widget build(BuildContext context) {
    final image = _image;
    return Semantics(
      image: true,
      label: widget.semanticLabel,
      child: Listener(
        key: const ValueKey('sphere_view'),
        onPointerSignal: _onPointerSignal,
        child: GestureDetector(
          onScaleStart: _onScaleStart,
          onScaleUpdate: _onScaleUpdate,
          onScaleEnd: _onScaleEnd,
          child: image == null
              ? const SizedBox.expand(
                  child: ColoredBox(
                    color: Colors.black,
                    child: Center(child: QuarkLoader()),
                  ),
                )
              : CustomPaint(
                  painter: SpherePainter(
                    image: image,
                    yaw: _yaw,
                    pitch: _pitch,
                    fieldOfView: _fov,
                    coverTop: widget.coverTop,
                    coverBottom: widget.coverBottom,
                  ),
                  size: Size.infinite,
                ),
        ),
      ),
    );
  }
}
