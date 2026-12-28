import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show Rect;
import 'package:quark/services/picture_in_picture_channel.dart'
    if (dart.library.js_interop) 'package:quark/services/picture_in_picture_web.dart';
import 'package:video_player/video_player.dart';

/// Told that the system's window opened or went. [closed] is true when the
/// user closed it rather than bringing the video back.
typedef PictureInPictureChanged = void Function(bool isOpen, {bool closed});

/// The system's own small window for a video, over other apps on a phone and
/// over other windows from a browser (#5841). Where there is none,
/// [isSupported] is false and nothing else here is called.
abstract class PictureInPicture {
  /// The running platform's.
  factory PictureInPicture() = PlatformPictureInPicture;

  /// Lets the implementations extend this.
  PictureInPicture.base();

  /// Called as the window opens and goes, whoever did it.
  PictureInPictureChanged? onChanged;

  /// Whether the whole app shrinks into the window, as on Android, so that it
  /// has to draw the video alone.
  bool get shrinksApp;

  /// Whether this device has such a window, and lets Quark use it.
  Future<bool> isSupported();

  /// Opens the window on [player]'s video, shaped [aspectRatio], which shows
  /// at [area] of the screen now. False when the system refused.
  ///
  /// A browser allows it only straight from a tap, so nothing may be awaited
  /// before this is called.
  Future<bool> start(
    VideoPlayerController player, {
    required double aspectRatio,
    Rect? area,
  });

  /// Brings the video back into Quark.
  Future<void> stop();

  /// Lets the system open the window by itself on [player]'s video when the
  /// user goes to the home screen. Browsers don't.
  Future<void> arm(
    VideoPlayerController player, {
    required double aspectRatio,
    Rect? area,
  });

  /// Takes back [arm], as the video pauses or closes.
  Future<void> disarm();
}

/// What a video that can leave the app is opened with. `video_player` would
/// pause it as the app goes to the background, so on phones
/// `VideoWindowController` does that instead, unless it is in the system's
/// window. Null elsewhere.
VideoPlayerOptions? get pictureInPictureOptions =>
    !kIsWeb &&
        (defaultTargetPlatform == TargetPlatform.iOS ||
            defaultTargetPlatform == TargetPlatform.android)
    ? VideoPlayerOptions(allowBackgroundPlayback: true)
    : null;
