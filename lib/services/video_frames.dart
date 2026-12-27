/// Reads exact frames out of a video streamed from the Quark, as JPEGs, for
/// picking a Live Photo's key photo (#4159). The Quark decodes no video, so
/// the frame a person picks is rendered here and uploaded.
///
/// The web seeks one `<video>` element and draws it to a canvas. Android asks
/// MediaMetadataRetriever for the closest frame, not the sync frame before
/// it, through the app's `org.autobutler.quark/video_frames` channel. iOS
/// uses AVAssetImageGenerator with no time tolerance through
/// `fc_native_video_thumbnail`, and desktop opens libmpv at the moment
/// asked for (#5678), the renderers the upload thumbnails already use (#2379).
library;

import 'dart:typed_data';

import 'package:quark/services/video_frames_io.dart'
    if (dart.library.js_interop) 'package:quark/services/video_frames_web.dart'
    as platform;

/// Whether this platform can read frames out of a video at all.
bool get canReadVideoFrames => platform.canReadVideoFramesPlatform;

/// A video opened for reading frames. Reads run one at a time, in the order
/// they were asked for; [close] lets the source go.
abstract interface class VideoFrames {
  /// A JPEG of the frame at [at], fit within a [longEdge] square with the
  /// video's rotation applied, or null when the frame cannot be read.
  Future<Uint8List?> frameAt(Duration at, {required int longEdge});

  /// Lets the source go. No read may follow.
  Future<void> close();
}

/// Opens the video at [url], which carries its own authentication
/// (`FilesService.constructMediaUrl`), for reading frames.
Future<VideoFrames> openVideoFrames(Uri url) =>
    platform.openVideoFramesPlatform(url);
