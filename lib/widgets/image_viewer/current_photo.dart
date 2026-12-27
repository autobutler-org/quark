import 'dart:math' as math;
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/image_viewer_config.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark/controllers/live_photo_controller.dart';
import 'package:quark/widgets/image_viewer/hdr_photo_layer.dart';
import 'package:quark/widgets/image_viewer/key_photo_layer.dart';
import 'package:quark/widgets/image_viewer/live_motion_layer.dart';
import 'package:quark_widgets/quark_widgets.dart' show reduceMotionOf;

/// The photo on screen: the rotatable, zoomable still, with a Live Photo's
/// motion fading in over it while it plays, and its [keyPhoto], when one was
/// chosen, drawn over the still in between (#4159).
///
/// The motion sits inside the still's rotation and zoom and fills the still's
/// own box, so it lines up with the still in every orientation (#4158).
///
/// The zoom fills the space it is given, so a zoomed landscape photo uses all
/// of a portrait screen, and pans only as far as the photo's own edges; across
/// a side it does not fill, it stays centered (#5723). A double-tap zooms in
/// around the point tapped, enough to fill the screen, and back out (#3358).
/// A pinch that ends a hair above 1x settles back to it. Under reduced motion
/// each of those lands at once.
///
/// With [showHdr], the platform's own image of the same bytes lies over
/// Flutter's, inside the same rotation and zoom, to show the photo's HDR gain
/// map (#4193).
///
/// Bytes that will not decode, a JPEG XL among them, show
/// [Errors.photoUnshowable] under a broken-image glyph, keyed
/// `current_photo_unshowable` (#4200).
class CurrentPhoto extends StatefulWidget {
  final Uint8List bytes;
  final Animation<double> rotation;
  final TransformationController zoomController;
  final bool zoomedIn;

  /// The Live Photo motion to draw over the still; null for a photo the
  /// caller knows has none.
  final LivePhotoController? live;

  /// A Live Photo's key photo, drawn over the still and under the motion
  /// (#4159); null shows the camera's still.
  final ImageProvider? keyPhoto;

  /// Whether to draw the photo in HDR over the SDR still: true only where
  /// [screenShowsHdr] says yes and the bytes handed to [HdrPhotoLayer] are an
  /// HDR original.
  final bool showHdr;

  /// The photo's original bytes to hand to [HdrPhotoLayer] when they differ
  /// from [bytes], such as an HDR HEIC whose base image is its JPEG preview
  /// (#4502). When null, [HdrPhotoLayer] draws [bytes].
  final Uint8List? hdrBytes;

  const CurrentPhoto({
    super.key,
    required this.bytes,
    required this.rotation,
    required this.zoomController,
    required this.zoomedIn,
    this.live,
    this.keyPhoto,
    this.showHdr = false,
    this.hdrBytes,
  });

  /// The still at the size [box] calls for, or in full.
  ///
  /// A phone photo is several times wider than the screen showing it, and
  /// decoding one at full sensor resolution costs both the decode and ~48MB of
  /// RGBA held for a frame nobody can see the detail in. Same bytes off the
  /// network either way — this is free speed (#1710).
  ///
  /// The *larger* side of [box] is used because `BoxFit.contain` may add a
  /// letterbox on either axis and the rotation may have turned the photo a
  /// quarter turn, so the smaller side is not a safe bound. Zoomed in, the
  /// downscaled decode is no longer enough and the full-resolution one is what
  /// the user pinched for.
  ///
  /// `NeighborPhoto` asks for the same one, so a photo dragged in is already
  /// decoded when it becomes the photo on screen (#5723).
  static ImageProvider still(
    BuildContext context,
    Uint8List bytes,
    Size box, {
    bool full = false,
  }) {
    final side = math.max(box.width, box.height);
    final width = full || !side.isFinite || side <= 0
        ? null
        : (side * MediaQuery.devicePixelRatioOf(context)).round();
    return ResizeImage.resizeIfNeeded(width, null, MemoryImage(bytes));
  }

  @override
  State<CurrentPhoto> createState() => _CurrentPhotoState();
}

class _CurrentPhotoState extends State<CurrentPhoto>
    with SingleTickerProviderStateMixin {
  /// On the photo itself, whose laid-out size sets how far it can pan.
  final _photoKey = GlobalKey();

  late final AnimationController _zoom = AnimationController(
    vsync: this,
    duration: ImageViewerConfig.zoomDuration,
  )..addListener(_onZoomTick);

  /// The zoom running now, or null. While it runs it is the only thing that
  /// may move the photo: `InteractiveViewer` starts a glide of its own as a
  /// pinch ends, which would fight it.
  Animation<Matrix4>? _zooming;

  Size _viewport = Size.zero;
  Offset _doubleTapAt = Offset.zero;

  /// Whether the gesture under way is fingers or a trackpad pinch rather than
  /// a scroll wheel, whose first notches pass through `zoomSettleScale` on
  /// their way in.
  bool _pinching = false;

  @override
  void initState() {
    super.initState();
    widget.zoomController.addListener(_keepInBounds);
  }

  @override
  void didUpdateWidget(CurrentPhoto oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.zoomController == widget.zoomController) return;
    oldWidget.zoomController.removeListener(_keepInBounds);
    widget.zoomController.addListener(_keepInBounds);
  }

  @override
  void dispose() {
    widget.zoomController.removeListener(_keepInBounds);
    _zoom.dispose();
    super.dispose();
  }

  void _onZoomTick() {
    final zooming = _zooming;
    if (zooming == null) return;
    widget.zoomController.value = zooming.value;
    if (_zoom.isCompleted) _zooming = null;
  }

  /// Holds the zoom to where the photo can go: to the running animation while
  /// there is one, and otherwise to [_bounded].
  void _keepInBounds() {
    final value = widget.zoomController.value;
    // Put back to 1x from outside: the viewer stepped to another photo.
    if (value.isIdentity()) _zooming = null;
    final allowed = _zooming?.value ?? _bounded(value);
    if (allowed != value) widget.zoomController.value = allowed;
  }

  /// The photo's size at 1x, turned as it shows; null before it is laid out.
  Size? get _photoSize {
    final size = _photoKey.currentContext?.size;
    if (size == null || size.isEmpty) return null;
    final quarters = (widget.rotation.value / (math.pi / 2)).round();
    return quarters.isOdd ? size.flipped : size;
  }

  /// [matrix] moved so no edge of the photo comes in past the screen's, and
  /// centered along a side the photo does not fill.
  Matrix4 _bounded(Matrix4 matrix) {
    final photo = _photoSize;
    if (photo == null || _viewport.isEmpty) return matrix;
    final scale = matrix.getMaxScaleOnAxis();
    final at = matrix.getTranslation();
    double along(double at, double viewport, double photo) {
      final margin = scale * (viewport - photo) / 2;
      final spare = viewport - scale * photo;
      if (spare >= 0) return spare / 2 - margin;
      return (at + margin).clamp(spare, 0.0) - margin;
    }

    final x = along(at.x, _viewport.width, photo.width);
    final y = along(at.y, _viewport.height, photo.height);
    // Within rounding: rewriting a matrix that is already right would never
    // settle.
    if ((x - at.x).abs() < 0.001 && (y - at.y).abs() < 0.001) return matrix;
    return matrix.clone()..setTranslationRaw(x, y, 0);
  }

  void _zoomTo(Matrix4 target) {
    _zooming = null;
    if (reduceMotionOf(context)) {
      widget.zoomController.value = target;
      return;
    }
    _zooming = Matrix4Tween(
      begin: widget.zoomController.value,
      end: target,
    ).chain(CurveTween(curve: Curves.easeOutCubic)).animate(_zoom);
    _zoom.forward(from: 0);
  }

  /// Zooms in around the double-tap, keeping the point under the finger where
  /// it is unless that would pull an edge of the photo in, or back out to 1x.
  void _onDoubleTap() {
    if (widget.zoomedIn) {
      _zoomTo(Matrix4.identity());
      return;
    }
    final photo = _photoSize;
    final fill = photo == null
        ? 0.0
        : math.max(
            _viewport.width / photo.width,
            _viewport.height / photo.height,
          );
    final scale = fill.clamp(
      ImageViewerConfig.doubleTapZoomScale,
      ImageViewerConfig.doubleTapMaxScale,
    );
    _zoomTo(
      _bounded(
        Matrix4.translationValues(
          -_doubleTapAt.dx * (scale - 1),
          -_doubleTapAt.dy * (scale - 1),
          0,
        )..multiply(Matrix4.diagonal3Values(scale, scale, 1)),
      ),
    );
  }

  void _onInteractionStart(ScaleStartDetails details) {
    // A finger landing mid-zoom takes the photo from there.
    _zooming = null;
    _pinching = details.pointerCount > 0;
  }

  void _onInteractionEnd(ScaleEndDetails _) {
    final scale = widget.zoomController.value.getMaxScaleOnAxis();
    if (_pinching && scale > 1 && scale < ImageViewerConfig.zoomSettleScale) {
      _zoomTo(Matrix4.identity());
    }
  }

  @override
  Widget build(BuildContext context) {
    final live = widget.live;
    return LayoutBuilder(
      builder: (context, constraints) {
        final viewport = constraints.biggest;
        if (viewport != _viewport) {
          _viewport = viewport;
          // The screen was turned: the old position may be past an edge now.
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) _keepInBounds();
          });
        }
        return GestureDetector(
          onDoubleTapDown: (details) => _doubleTapAt = details.localPosition,
          onDoubleTap: _onDoubleTap,
          child: InteractiveViewer(
            transformationController: widget.zoomController,
            maxScale: ImageViewerConfig.maxZoomScale,
            onInteractionStart: _onInteractionStart,
            onInteractionEnd: _onInteractionEnd,
            child: Center(
              child: AnimatedBuilder(
                animation: widget.rotation,
                builder: (_, child) => Transform.rotate(
                  angle: widget.rotation.value,
                  child: child,
                ),
                // The stack takes the still's size, so the motion filling it
                // lands on exactly the still's rect.
                child: Stack(
                  key: _photoKey,
                  children: [
                    Image(
                      image: CurrentPhoto.still(
                        context,
                        widget.bytes,
                        viewport,
                        full: widget.zoomedIn,
                      ),
                      fit: BoxFit.contain,
                      // Keep the downscaled frame on screen while the
                      // full-resolution one decodes, so starting a pinch
                      // doesn't blank the photo.
                      gaplessPlayback: true,
                      errorBuilder: (context, error, stack) => const Padding(
                        key: ValueKey('current_photo_unshowable'),
                        padding: EdgeInsets.all(24),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              QuarkIcons.broken_image,
                              size: 64,
                              color: Colors.white54,
                            ),
                            SizedBox(height: 16),
                            Text(
                              Errors.photoUnshowable,
                              textAlign: TextAlign.center,
                              style: TextStyle(color: Colors.white70),
                            ),
                          ],
                        ),
                      ),
                    ),
                    if (widget.showHdr)
                      Positioned.fill(
                        child: IgnorePointer(
                          child: HdrPhotoLayer(
                            bytes: widget.hdrBytes ?? widget.bytes,
                          ),
                        ),
                      ),
                    Positioned.fill(
                      child: KeyPhotoLayer(image: widget.keyPhoto),
                    ),
                    if (live != null)
                      Positioned.fill(child: LiveMotionLayer(controller: live)),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
