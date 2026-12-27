import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:quark/services/desktop_thumbnail_renderer.dart';
import 'package:quark/services/local_media_proxy.dart';
import 'package:quark/services/mobile_thumbnail_renderer.dart';
import 'package:quark/services/video_frames.dart';

/// The app's own Android channel, which asks for the closest frame rather
/// than the sync frame the thumbnail plugin settles for.
const videoFramesChannel = MethodChannel('org.autobutler.quark/video_frames');

/// iOS and Android read frames with their own decoders, desktop with libmpv.
bool get canReadVideoFramesPlatform =>
    Platform.isIOS || Platform.isAndroid || hasDesktopVideoRenderer;

/// Opens [url], through the loopback proxy when the native decoders would
/// not trust the Quark's self-signed certificate.
Future<VideoFrames> openVideoFramesPlatform(Uri url) async {
  final proxy = mediaNeedsLocalProxy(url)
      ? await LocalMediaProxy.start(url)
      : null;
  return NativeVideoFrames((proxy?.localUrl ?? url).toString(), proxy);
}

/// Frames read by the platform's decoder from [source].
class NativeVideoFrames implements VideoFrames {
  NativeVideoFrames(this.source, this._proxy);

  /// The URL the decoder reads.
  final String source;
  final LocalMediaProxy? _proxy;

  // Each read waits for the one before it.
  Future<void> _queue = Future.value();

  @override
  Future<Uint8List?> frameAt(Duration at, {required int longEdge}) {
    final read = _queue.then((_) => _read(at, longEdge));
    _queue = read.then((_) {}, onError: (_) {});
    return read;
  }

  Future<Uint8List?> _read(Duration at, int longEdge) async {
    if (Platform.isAndroid) {
      return videoFramesChannel.invokeMethod<Uint8List>('frameAt', {
        'url': source,
        'atMs': at.inMilliseconds,
        'longEdge': longEdge,
      });
    }
    if (hasDesktopVideoRenderer) {
      return DesktopThumbnailCodecs.platform.videoFrame(
        source,
        longEdge: longEdge,
        at: at,
      );
    }
    return MobileThumbnailCodecs.platform.videoFrame(
      source,
      longEdge: longEdge,
      at: at,
    );
  }

  @override
  Future<void> close() async {
    await _queue;
    if (Platform.isAndroid) {
      await videoFramesChannel.invokeMethod<void>('close', {'url': source});
    }
    await _proxy?.close();
  }
}
