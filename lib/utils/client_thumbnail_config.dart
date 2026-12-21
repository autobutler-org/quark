import 'dart:math' as math;

import 'package:quark/utils/file_kind.dart';
import 'package:quark_widgets/quark_widgets.dart' show QuarkTokens;

/// Size and timing for the thumbnails a client renders for the photos and
/// videos it uploads (#2379), and the small rules that go with them.
abstract final class ClientThumbnailConfig {
  /// Long edge of the thumbnail. The Quark serves 96, 240 and 400 and resizes
  /// all three from this, so it is the largest of them.
  static const int longEdge = 400;

  /// Long edge of the screen-sized preview a client renders of a HEIC or a
  /// video (#4470), the Quark's own preview tier. A smaller file is never
  /// enlarged to it.
  static const int previewLongEdge = 2048;

  /// JPEG quality, as the 0–1 the browser's encoder takes.
  static const double jpegQuality = 0.85;

  /// How far into a video its frame is taken, matching the Quark's own rule.
  static const Duration videoFrameAt = Duration(seconds: 2);

  /// Below this length a video's frame is a tenth of the way in instead, so a
  /// short clip does not land on its last frame or past it.
  static const Duration shortVideo = Duration(seconds: 20);

  /// How long rendering one file may take before it is skipped. The file
  /// still uploads; it goes without a thumbnail, as from an older client.
  static const Duration renderTimeout = Duration(seconds: 20);

  /// JPEG quality of a full-size "Download as JPEG" conversion (#4188), the
  /// 0.92 the Quark's own conversions use.
  static const double downloadJpegQuality = 0.92;

  /// How long converting one photo for download may take before the original
  /// is saved instead. A full-size photo takes longer than a thumbnail.
  static const Duration downloadConvertTimeout = Duration(seconds: 60);

  /// The color a 3D model's thumbnail is shaded in (#3227). One picture is
  /// stored for every client and theme, so it uses the dark theme's, which
  /// the grid's dark placeholder matches.
  static final modelColor = QuarkTokens.dark.primary;

  /// The background a 3D model's thumbnail is drawn over.
  static final modelBackground = QuarkTokens.dark.card;
}

/// Whether [name] is a 3D model whose thumbnail a client renders (#3227):
/// STL, OBJ or PLY, the formats read from the file alone. A glTF or 3MF may
/// need the files beside it and goes without.
bool isRenderedModel(String name) =>
    const {'.stl', '.obj', '.ply'}.contains(fileExtension(name));

/// Whether [name] is a PDF, whose cover a client renders from its first page
/// (#4888): the Quark renders no PDF.
bool isRenderedPdf(String name) => fileKindForName(name) == FileKind.pdf;

/// Whether the client renders a thumbnail for [name]: every photo and every
/// video. A platform that cannot decode one simply renders nothing.
bool wantsClientThumbnail(String name) {
  final kind = fileKindForName(name);
  return kind == FileKind.image || kind == FileKind.video;
}

/// Whether the client renders a screen-sized preview for [name] (#4470): a
/// video, whose preview the Quark cannot make itself, or a HEIC, for one the
/// Quark cannot decode (#4202). Every other photo's preview the Quark makes
/// from the file.
bool wantsClientPreview(String name) {
  final ext = fileExtension(name);
  return ext == '.heic' ||
      ext == '.heif' ||
      fileKindForName(name) == FileKind.video;
}

/// Whether [name] is a file a client may have to make the thumbnail for: a
/// video, whose H.264 and HEVC frames the Quark does not decode, a HEIC the
/// Quark could not decode (#4202), a 3D model ([isRenderedModel]), which it
/// does not draw, or a PDF ([isRenderedPdf]), which it does not render. The Quark marks a missing thumbnail for these
/// with `clientRender` (#2381).
bool needsClientRender(String name) {
  final ext = fileExtension(name);
  return ext == '.heic' ||
      ext == '.heif' ||
      fileKindForName(name) == FileKind.video ||
      isRenderedModel(name) ||
      isRenderedPdf(name);
}

/// The size of a [width] x [height] image scaled so its long edge is at most
/// [longEdge], never enlarged, and never below one pixel on a side.
({int width, int height}) scaledToLongEdge(
  int width,
  int height,
  int longEdge,
) {
  final long = math.max(width, height);
  if (long <= longEdge || long == 0) {
    return (width: width, height: height);
  }
  final scale = longEdge / long;
  return (
    width: math.max(1, (width * scale).round()),
    height: math.max(1, (height * scale).round()),
  );
}

/// Where in a video of [duration] its thumbnail frame is taken: two seconds
/// in, or a tenth of the way through a clip shorter than twenty seconds.
Duration videoFrameTime(Duration duration) {
  if (duration < ClientThumbnailConfig.shortVideo) {
    return duration ~/ 10;
  }
  return ClientThumbnailConfig.videoFrameAt;
}
