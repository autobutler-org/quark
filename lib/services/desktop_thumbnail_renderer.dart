import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as img;
import 'package:media_kit/media_kit.dart';
import 'package:quark/utils/client_thumbnail_config.dart';
import 'package:quark/utils/file_kind.dart';

/// Whether this is a desktop build, which reads video frames with libmpv.
final bool hasDesktopVideoRenderer =
    Platform.isLinux || Platform.isMacOS || Platform.isWindows;

/// The platform calls the desktop video thumbnail renderer makes, one field
/// each, so a test can swap them for fakes.
class DesktopThumbnailCodecs {
  const DesktopThumbnailCodecs({
    required this.videoDuration,
    required this.videoFrame,
  });

  /// The length of the video at [source] (a file path or an http(s) URL), or
  /// null when it cannot be read.
  final Future<Duration?> Function(String source) videoDuration;

  /// A JPEG of the video at [source] at [at], fit within a [longEdge] square
  /// and never enlarged to it.
  final Future<Uint8List?> Function(
    String source, {
    required int longEdge,
    required Duration at,
  })
  videoFrame;

  /// The real calls, through libmpv: the player the desktop apps already play
  /// video with (`installVideoPlaybackBackend`), so it decodes whatever the
  /// viewer can play and the Quark never has to (#2378).
  static const DesktopThumbnailCodecs platform = DesktopThumbnailCodecs(
    videoDuration: _videoDuration,
    videoFrame: _videoFrame,
  );
}

/// Renders the thumbnail of the video [name] at [source] (a file path or an
/// http(s) URL) with the desktop player, a JPEG with a long edge of 400
/// (#3421). Anything but a video renders nothing.
///
/// Returns null rather than throwing, and gives up after [timeout]: the file
/// uploads either way, without a thumbnail, as from an older client.
Future<Uint8List?> renderDesktopVideoThumbnail({
  required String name,
  required String source,
  DesktopThumbnailCodecs codecs = DesktopThumbnailCodecs.platform,
  Duration timeout = ClientThumbnailConfig.renderTimeout,
}) async {
  if (fileKindForName(name) != FileKind.video) return null;
  try {
    return await _render(codecs, source).timeout(timeout);
  } catch (e) {
    debugPrint('[desktop_thumbnail_renderer.dart] No thumbnail for $name: $e');
    return null;
  }
}

Future<Uint8List?> _render(DesktopThumbnailCodecs codecs, String source) async {
  final duration = await codecs.videoDuration(source);
  final at = duration == null
      ? ClientThumbnailConfig.videoFrameAt
      : videoFrameTime(duration);
  return codecs.videoFrame(
    source,
    longEdge: ClientThumbnailConfig.longEdge,
    at: at,
  );
}

/// Opens [source] paused in a player with no video output and waits for its
/// length to be known.
Future<Player> _open(String source) async {
  final player = Player();
  try {
    await player.open(Media(source), play: false);
    await player.stream.duration.firstWhere((d) => d > Duration.zero);
    return player;
  } catch (_) {
    await player.dispose();
    rethrow;
  }
}

Future<Duration?> _videoDuration(String source) async {
  final player = await _open(source);
  try {
    return player.state.duration;
  } finally {
    await player.dispose();
  }
}

Future<Uint8List?> _videoFrame(
  String source, {
  required int longEdge,
  required Duration at,
}) async {
  final player = Player();
  final mpv = player.platform! as NativePlayer;
  try {
    // media_kit leaves the video track off until something shows it.
    await mpv.setProperty('vid', 'auto');
    await mpv.setProperty('start', '${at.inMilliseconds / 1000}');
    await player.open(Media(source), play: false);
    // mpv counts as seeking until the frame at `start` is decoded.
    final waited = Stopwatch()..start();
    while (await mpv.getProperty('seeking') != 'no') {
      if (waited.elapsed > ClientThumbnailConfig.renderTimeout) {
        throw TimeoutException('No frame at $at');
      }
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    final width = int.tryParse(await mpv.getProperty('video-out-params/dw'));
    final height = int.tryParse(await mpv.getProperty('video-out-params/dh'));
    if (width == null || height == null) return null;
    // Zero where libmpv has turned the frame upright itself. The one bundled
    // with the macOS app has no filter for it.
    final rotate = await mpv.getProperty('video-out-params/rotate');
    final bgra = await player.screenshot(format: null);
    if (bgra == null) return null;
    return await compute(encodeVideoFrame, (
      bgra: bgra,
      width: width,
      height: height,
      rotate: int.tryParse(rotate) ?? 0,
      longEdge: longEdge,
    ));
  } finally {
    await player.dispose();
  }
}

/// A frame as libmpv hands it over: rows of BGRA pixels, possibly padded at
/// the end, to be turned [rotate] degrees clockwise for display.
typedef RawVideoFrame = ({
  Uint8List bgra,
  int width,
  int height,
  int rotate,
  int longEdge,
});

/// A JPEG of [frame], upright and fit within its `longEdge` square.
@visibleForTesting
Uint8List encodeVideoFrame(RawVideoFrame frame) {
  final full = img.Image.fromBytes(
    width: frame.width,
    height: frame.height,
    bytes: frame.bgra.buffer,
    bytesOffset: frame.bgra.offsetInBytes,
    rowStride: frame.bgra.length ~/ frame.height,
    numChannels: 4,
    order: img.ChannelOrder.bgra,
  );
  final longest = math.max(frame.width, frame.height);
  final scale = math.min(1, frame.longEdge / longest);
  final fitted = scale == 1
      ? full
      : img.copyResize(
          full,
          width: math.max(1, (frame.width * scale).round()),
          height: math.max(1, (frame.height * scale).round()),
          interpolation: img.Interpolation.average,
        );
  // libmpv leaves the fourth byte unset, and the encoder would read it as alpha.
  final opaque = fitted.convert(numChannels: 3);
  return img.encodeJpg(
    frame.rotate == 0 ? opaque : img.copyRotate(opaque, angle: frame.rotate),
    quality: (ClientThumbnailConfig.jpegQuality * 100).round(),
  );
}
