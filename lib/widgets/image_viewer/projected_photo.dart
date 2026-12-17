import 'dart:math' as math;
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:quark/models/photo_metadata.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// A panorama or a 360 photo in the viewer, looked around in rather than
/// shown flat (#4192): a [SphereView] for a 360 photo, a [PanoramaView] at
/// the screen's height for a panorama.
///
/// Both decode the photo at a display-size rendition, never at its full
/// resolution: a panorama at the screen's height, which is all the detail a
/// strip shown at full height can use, and a sphere at most [maxSphereWidth]
/// wide. Either also stays within [maxTextureWidth], the widest texture a
/// phone's GPU is sure to hold.
class ProjectedPhoto extends StatelessWidget {
  /// The widest a decoded panorama is allowed to be, in pixels.
  static const int maxTextureWidth = 8192;

  /// The widest a decoded 360 photo is allowed to be, in pixels. A sphere's
  /// texture stretches across every direction, so this is plenty and stays
  /// clear of older phones' 4096-pixel limit.
  static const int maxSphereWidth = 4096;

  /// The photo's file bytes.
  final Uint8List bytes;

  /// How the photo is projected.
  final PhotoProjection projection;

  /// The file name, for a screen reader.
  final String name;

  /// Optional gyroscope look deltas in radians (`dYaw`, `dPitch`); null while
  /// phone motion is off or unavailable.
  final Stream<Offset>? lookDeltas;

  const ProjectedPhoto({
    super.key,
    required this.bytes,
    required this.projection,
    required this.name,
    this.lookDeltas,
  });

  @override
  Widget build(BuildContext context) {
    final source = MemoryImage(bytes);
    if (projection.isSphere) {
      return SphereView(
        image: ResizeImage(
          source,
          width: maxSphereWidth,
          policy: ResizeImagePolicy.fit,
          allowUpscaling: false,
        ),
        coverTop: projection.coverTop,
        coverBottom: projection.coverBottom,
        lookDeltas: lookDeltas,
        semanticLabel: name,
      );
    }
    final screenHeight =
        MediaQuery.sizeOf(context).height *
        MediaQuery.devicePixelRatioOf(context);
    return PanoramaView(
      image: ResizeImage(
        source,
        width: maxTextureWidth,
        height: math.max(1, screenHeight.round()),
        policy: ResizeImagePolicy.fit,
        allowUpscaling: false,
      ),
      lookDeltas: lookDeltas,
      semanticLabel: name,
    );
  }
}
