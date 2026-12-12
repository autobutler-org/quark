// cspell:ignore loadeddata

import 'dart:async';
import 'dart:typed_data';

import 'package:quark/services/client_thumbnails_web.dart';
import 'package:quark/services/video_frames.dart';
import 'package:web/web.dart' as web;

/// Every browser can draw a video it plays into a canvas.
bool get canReadVideoFramesPlatform => true;

/// Opens [url] in a hidden `<video>` element, once its first frame can be
/// read.
Future<VideoFrames> openVideoFramesPlatform(Uri url) async {
  final video = web.HTMLVideoElement()
    // As for an upload thumbnail: a Quark on another origin than the app
    // would taint the canvas without it.
    ..crossOrigin = 'anonymous'
    ..muted = true
    ..preload = 'auto'
    ..playsInline = true;
  video.src = url.toString();
  try {
    await nextVideoEvent(video, 'loadeddata');
  } catch (_) {
    _release(video);
    rethrow;
  }
  return BrowserVideoFrames(video);
}

/// Frames drawn from one `<video>` element, seeked for each read.
class BrowserVideoFrames implements VideoFrames {
  BrowserVideoFrames(this._video);

  final web.HTMLVideoElement _video;

  // Each read waits for the one before it: there is one element to seek.
  Future<void> _queue = Future.value();

  @override
  Future<Uint8List?> frameAt(Duration at, {required int longEdge}) {
    final read = _queue.then((_) => _read(at, longEdge));
    _queue = read.then((_) {}, onError: (_) {});
    return read;
  }

  Future<Uint8List?> _read(Duration at, int longEdge) async {
    final width = _video.videoWidth;
    final height = _video.videoHeight;
    if (width == 0 || height == 0) return null;
    final seconds = at.inMicroseconds / Duration.microsecondsPerSecond;
    if ((_video.currentTime - seconds).abs() > 0.0005) {
      final seeked = nextVideoEvent(_video, 'seeked');
      _video.currentTime = seconds;
      await seeked;
    }
    return encodeCanvasJpeg(
      _video,
      width,
      height,
      longEdge: longEdge,
      quality: 0.92,
    );
  }

  @override
  Future<void> close() async {
    await _queue;
    _release(_video);
  }
}

/// Drops the element's hold on the source, and any stream it had open.
void _release(web.HTMLVideoElement video) {
  video.removeAttribute('src');
  video.load();
}
