import 'dart:async';
import 'dart:js_interop';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/foundation.dart';
import 'package:quark/utils/client_thumbnail_config.dart';
import 'package:quark/utils/file_kind.dart';
import 'package:web/web.dart' as web;

/// Renders the thumbnail of [blob], the file [name], with the browser's
/// decoders: `createImageBitmap` for a photo, which applies its EXIF
/// orientation, and a `<video>` element seeked to the Quark's frame for a
/// video. A format the browser cannot decode — HEIC outside Safari, HEVC in
/// most of them — renders nothing. [longEdge] renders a preview instead.
Future<Uint8List?> renderBlobThumbnail(
  web.Blob blob,
  String name, {
  int longEdge = ClientThumbnailConfig.longEdge,
}) async {
  if (!wantsClientThumbnail(name)) {
    return null;
  }
  try {
    final render = fileKindForName(name) == FileKind.video
        ? _renderVideo(blob, longEdge)
        : _renderImage(blob, longEdge: longEdge);
    return await render.timeout(ClientThumbnailConfig.renderTimeout);
  } catch (e) {
    debugPrint('[client_thumbnails_web.dart] No thumbnail for $name: $e');
    return null;
  }
}

/// The screen-sized preview of [blob], a HEIC or a video (#4470), or null
/// for anything else and for what the browser cannot decode.
Future<Uint8List?> renderBlobPreview(web.Blob blob, String name) async {
  if (!wantsClientPreview(name)) return null;
  return renderBlobThumbnail(
    blob,
    name,
    longEdge: ClientThumbnailConfig.previewLongEdge,
  );
}

Future<Uint8List?> renderPreviewFromBytesPlatform(
  String name,
  Uint8List bytes,
) {
  return renderBlobPreview(web.Blob([bytes.toJS].toJS), name);
}

/// The web has no file paths.
Future<Uint8List?> renderPreviewFromPathPlatform(
  String name,
  String path,
) async => null;

Future<Uint8List?> renderVideoPreviewFromUrlPlatform(
  String name,
  Uri url,
) async {
  if (fileKindForName(name) != FileKind.video) return null;
  try {
    return await _renderVideoFrom(
      url.toString(),
      ClientThumbnailConfig.previewLongEdge,
    ).timeout(ClientThumbnailConfig.renderTimeout);
  } catch (e) {
    debugPrint('[client_thumbnails_web.dart] No preview for $name: $e');
    return null;
  }
}

Future<Uint8List?> renderThumbnailFromBytesPlatform(
  String name,
  Uint8List bytes,
) {
  return renderBlobThumbnail(web.Blob([bytes.toJS].toJS), name);
}

Future<Uint8List?> renderVideoThumbnailFromUrlPlatform(
  String name,
  Uri url,
) async {
  if (fileKindForName(name) != FileKind.video) return null;
  try {
    return await _renderVideoFrom(
      url.toString(),
      ClientThumbnailConfig.longEdge,
    ).timeout(ClientThumbnailConfig.renderTimeout);
  } catch (e) {
    debugPrint('[client_thumbnails_web.dart] No thumbnail for $name: $e');
    return null;
  }
}

/// A full-size JPEG of [bytes] through `createImageBitmap`, which applies
/// the EXIF rotation. Null where the browser cannot decode the format.
Future<Uint8List?> convertImageToJpegPlatform(
  String name,
  Uint8List bytes,
) async {
  try {
    return await _renderImage(
      web.Blob([bytes.toJS].toJS),
      longEdge: null,
      quality: ClientThumbnailConfig.downloadJpegQuality,
    ).timeout(ClientThumbnailConfig.downloadConvertTimeout);
  } catch (e) {
    debugPrint('[client_thumbnails_web.dart] Cannot convert $name: $e');
    return null;
  }
}

/// A browser converts whatever it can decode, so it always tries.
const canConvertImageToJpegPlatform = true;

/// The web has no file paths.
Future<Uint8List?> renderThumbnailFromPathPlatform(
  String name,
  String path,
) async => null;

/// api: none
Future<Uint8List?> renderDroppedFileThumbnailPlatform(DropItemFile file) async {
  if (!wantsClientThumbnail(file.name) || file.path.isEmpty) {
    return null;
  }
  try {
    // The dropped item is an object URL for a Blob the browser already holds;
    // fetching it hands back that Blob, not a copy of its bytes.
    final response = await web.window.fetch(file.path.toJS).toDart;
    return await renderBlobThumbnail(await response.blob().toDart, file.name);
  } catch (e) {
    debugPrint('[client_thumbnails_web.dart] Cannot open ${file.name}: $e');
    return null;
  }
}

/// Encodes [blob] as JPEG, scaled to [longEdge] (the thumbnail's by default)
/// or at full size when it is null.
Future<Uint8List> _renderImage(
  web.Blob blob, {
  int? longEdge = ClientThumbnailConfig.longEdge,
  double quality = ClientThumbnailConfig.jpegQuality,
}) async {
  final bitmap = await web.window.createImageBitmap(blob).toDart;
  try {
    return await encodeCanvasJpeg(
      bitmap,
      bitmap.width,
      bitmap.height,
      longEdge: longEdge,
      quality: quality,
    );
  } finally {
    bitmap.close();
  }
}

Future<Uint8List?> _renderVideo(web.Blob blob, int longEdge) async {
  final url = web.URL.createObjectURL(blob);
  try {
    return await _renderVideoFrom(url, longEdge);
  } finally {
    web.URL.revokeObjectURL(url);
  }
}

/// Renders the frame of the video at [src], an object URL or a streamed one,
/// scaled to [longEdge] and never enlarged.
Future<Uint8List?> _renderVideoFrom(String src, int longEdge) async {
  final video = web.HTMLVideoElement()
    // A Quark on another origin than the app (a dev server) would taint the
    // canvas and fail the export. Its CORS allows any origin, and the token
    // rides in the URL, so an anonymous request reads it.
    ..crossOrigin = 'anonymous'
    ..muted = true
    ..preload = 'auto'
    ..playsInline = true;
  try {
    video.src = src;
    await nextVideoEvent(video, 'loadedmetadata');
    final seconds = video.duration;
    final duration = seconds.isFinite
        ? Duration(milliseconds: (seconds * 1000).round())
        : ClientThumbnailConfig.shortVideo;
    video.currentTime = videoFrameTime(duration).inMilliseconds / 1000;
    await nextVideoEvent(video, 'seeked');

    final width = video.videoWidth;
    final height = video.videoHeight;
    if (width == 0 || height == 0) {
      // Audio only, or a container the browser opens but cannot decode.
      return null;
    }
    return await encodeCanvasJpeg(video, width, height, longEdge: longEdge);
  } finally {
    // Drop the element's hold on the source, and any stream it had open.
    video.removeAttribute('src');
    video.load();
  }
}

/// Completes when [video] fires [event], or fails when it fires `error`.
Future<void> nextVideoEvent(web.HTMLVideoElement video, String event) {
  final completer = Completer<void>();
  late final JSFunction onEvent;
  late final JSFunction onError;
  void detach() {
    video.removeEventListener(event, onEvent);
    video.removeEventListener('error', onError);
  }

  onEvent = ((web.Event _) {
    detach();
    if (!completer.isCompleted) completer.complete();
  }).toJS;
  onError = ((web.Event _) {
    detach();
    if (!completer.isCompleted) {
      completer.completeError(
        Exception(
          'the browser cannot decode this video (${video.error?.code})',
        ),
      );
    }
  }).toJS;
  video.addEventListener(event, onEvent);
  video.addEventListener('error', onError);
  return completer.future;
}

/// Draws [source], [width] x [height], scaled to [longEdge] (unscaled when
/// null) and encoded as JPEG at [quality] by the browser.
Future<Uint8List> encodeCanvasJpeg(
  web.CanvasImageSource source,
  int width,
  int height, {
  int? longEdge = ClientThumbnailConfig.longEdge,
  double quality = ClientThumbnailConfig.jpegQuality,
}) async {
  final size = longEdge == null
      ? (width: width, height: height)
      : scaledToLongEdge(width, height, longEdge);
  final canvas = web.HTMLCanvasElement()
    ..width = size.width
    ..height = size.height;
  final context = canvas.getContext('2d')! as web.CanvasRenderingContext2D;
  context.drawImage(source, 0, 0, size.width, size.height);

  final encoded = Completer<web.Blob?>();
  canvas.toBlob(
    ((web.Blob? blob) => encoded.complete(blob)).toJS,
    'image/jpeg',
    quality.toJS,
  );
  final jpeg = await encoded.future;
  if (jpeg == null) {
    throw Exception('the browser would not encode a JPEG');
  }
  final buffer = await jpeg.arrayBuffer().toDart;
  return buffer.toDart.asUint8List();
}
