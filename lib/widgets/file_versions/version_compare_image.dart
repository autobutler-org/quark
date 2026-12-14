import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_svg/flutter_svg.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/svg_viewport.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// One side of an image comparison (#2992): [bytes] drawn to fit, over a
/// checkerboard so transparency reads as transparency, with pinch and scroll
/// zoom. [isSvg] renders the bytes as SVG markup; otherwise Flutter decodes
/// them as a raster image. Bytes neither can draw say so in place.
class VersionCompareImage extends StatelessWidget {
  const VersionCompareImage({
    required this.bytes,
    required this.isSvg,
    super.key,
  });

  /// The file content to draw.
  final Uint8List bytes;

  /// Whether [bytes] is SVG markup rather than a raster image.
  final bool isSvg;

  @override
  Widget build(BuildContext context) {
    Widget broken(BuildContext context, Object error, StackTrace? stack) =>
        EmptyStateWidget(
          icon: QuarkIcons.broken_image,
          headline: Errors.couldNot('show this version'),
        );
    return QuarkCheckerboard(
      child: InteractiveViewer(
        child: SizedBox.expand(
          child: isSvg
              ? SvgPicture.string(
                  svgWithViewport(utf8.decode(bytes, allowMalformed: true)),
                  errorBuilder: broken,
                )
              : Image.memory(bytes, fit: BoxFit.contain, errorBuilder: broken),
        ),
      ),
    );
  }
}
