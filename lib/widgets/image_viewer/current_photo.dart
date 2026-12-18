import 'dart:math' as math;
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark/controllers/live_photo_controller.dart';
import 'package:quark/widgets/image_viewer/hdr_photo_layer.dart';
import 'package:quark/widgets/image_viewer/key_photo_layer.dart';
import 'package:quark/widgets/image_viewer/live_motion_layer.dart';

/// The photo on screen: the rotatable, zoomable still, with a Live Photo's
/// motion fading in over it while it plays, and its [keyPhoto], when one was
/// chosen, drawn over the still in between (#4159).
///
/// The motion sits inside the still's rotation and zoom and fills the still's
/// own box, so it lines up with the still in every orientation (#4158).
///
/// A double-tap on the still reports where its second tap went down, in the
/// zoom's own viewport coordinates, through [onDoubleTapDown], then fires
/// [onDoubleTap]: the caller zooms around that point (#3358).
///
/// With [showHdr], the platform's own image of the same bytes lies over
/// Flutter's, inside the same rotation and zoom, to show the photo's HDR gain
/// map (#4193).
///
/// Bytes that will not decode, a JPEG XL among them, show
/// [Errors.photoUnshowable] under a broken-image glyph, keyed
/// `current_photo_unshowable` (#4200).
class CurrentPhoto extends StatelessWidget {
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

  /// Called with the point a double-tap's second tap went down on.
  final ValueChanged<Offset> onDoubleTapDown;

  /// Called when the double-tap completes.
  final VoidCallback onDoubleTap;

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
    required this.onDoubleTapDown,
    required this.onDoubleTap,
  });

  /// Pixel width to decode the photo at, or null for its full resolution.
  ///
  /// A phone photo is several times wider than the screen showing it, and
  /// decoding one at full sensor resolution costs both the decode and ~48MB of
  /// RGBA held for a frame nobody can see the detail in. Same bytes off the
  /// network either way — this is free speed (#1710).
  ///
  /// The *larger* viewport side is used because `BoxFit.contain` may add a
  /// letterbox on either axis and `Transform.rotate` may have turned the
  /// photo a quarter turn, so the smaller side is not a safe bound. Zoomed in,
  /// the downscaled decode is no longer enough and the full-resolution one is
  /// what the user pinched for.
  int? _decodeWidth(BuildContext context, BoxConstraints constraints) {
    if (zoomedIn) return null;
    final side = math.max(constraints.maxWidth, constraints.maxHeight);
    if (!side.isFinite || side <= 0) return null;
    return (side * MediaQuery.devicePixelRatioOf(context)).round();
  }

  @override
  Widget build(BuildContext context) {
    final live = this.live;
    return AnimatedBuilder(
      animation: rotation,
      builder: (_, child) =>
          Transform.rotate(angle: rotation.value, child: child),
      // Inside the rotation and outside the zoom, so the point is in the
      // coordinates the zoom's matrix maps from.
      child: GestureDetector(
        onDoubleTapDown: (details) => onDoubleTapDown(details.localPosition),
        onDoubleTap: onDoubleTap,
        child: InteractiveViewer(
          transformationController: zoomController,
          child: LayoutBuilder(
            // The stack takes the still's size, so the motion filling it
            // lands on exactly the still's rect.
            builder: (context, constraints) => Stack(
              children: [
                Image.memory(
                  bytes,
                  fit: BoxFit.contain,
                  cacheWidth: _decodeWidth(context, constraints),
                  // Keep the downscaled frame on screen while the
                  // full-resolution one decodes, so starting a pinch doesn't
                  // blank the photo.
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
                if (showHdr)
                  Positioned.fill(
                    child: IgnorePointer(
                      child: HdrPhotoLayer(bytes: hdrBytes ?? bytes),
                    ),
                  ),
                Positioned.fill(child: KeyPhotoLayer(image: keyPhoto)),
                if (live != null)
                  Positioned.fill(child: LiveMotionLayer(controller: live)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
