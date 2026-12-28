// cspell:ignore leavepictureinpicture
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:flutter/widgets.dart' show Rect;
import 'package:quark/services/picture_in_picture.dart';
import 'package:quark/utils/app_log.dart';
import 'package:video_player/video_player.dart';
import 'package:web/web.dart' as web;

/// A browser's picture-in-picture, on the `<video>` element that
/// `video_player_web` plays in.
class PlatformPictureInPicture extends PictureInPicture {
  /// Creates the browser's.
  PlatformPictureInPicture() : super.base();

  @override
  bool get shrinksApp => false;

  // Firefox on Android has neither property, which the typed getter would
  // trip over.
  @override
  Future<bool> isSupported() async =>
      web.document
          .getProperty<JSAny?>('pictureInPictureEnabled'.toJS)
          .isTruthy
          .toDart &&
      web.HTMLVideoElement().has('requestPictureInPicture');

  @override
  Future<bool> start(
    VideoPlayerController player, {
    required double aspectRatio,
    Rect? area,
  }) async {
    // The id video_player_web 2.4.0 gives the element, and the one way to it.
    // ignore: invalid_use_of_visible_for_testing_member
    final id = 'videoElement-${player.playerId}';
    final video = web.document.getElementById(id) as web.HTMLVideoElement?;
    if (video == null) return false;
    try {
      await video.requestPictureInPicture().toDart;
    } catch (e, stack) {
      AppLog.instance.error('Picture-in-picture was refused', e, stack);
      return false;
    }
    video.addEventListener(
      'leavepictureinpicture',
      // A browser doesn't say how the window went, but it stops the video when
      // the user closed it.
      ((web.Event _) => onChanged?.call(false, closed: video.paused)).toJS,
      web.AddEventListenerOptions(once: true),
    );
    onChanged?.call(true);
    return true;
  }

  @override
  Future<void> stop() async {
    if (web.document.pictureInPictureElement == null) return;
    try {
      await web.document.exitPictureInPicture().toDart;
    } catch (e, stack) {
      AppLog.instance.error('Picture-in-picture did not end', e, stack);
    }
  }

  @override
  Future<void> arm(
    VideoPlayerController player, {
    required double aspectRatio,
    Rect? area,
  }) async {}

  @override
  Future<void> disarm() async {}
}
