import 'package:flutter/widgets.dart' show Rect;
import 'package:quark/services/picture_in_picture.dart';
import 'package:video_player/video_player.dart';

/// A system's picture-in-picture that opens and goes as asked, or as [change]
/// says the user did it.
class FakePictureInPicture extends PictureInPicture {
  FakePictureInPicture() : super.base();

  /// Whether there is one at all.
  bool supported = true;

  /// Whether [start] is refused.
  bool refuses = false;

  /// Whether the window is open.
  bool isOpen = false;

  /// The player the system may open the window on by itself.
  VideoPlayerController? armed;

  @override
  bool shrinksApp = false;

  /// The window opens or goes.
  void change(bool open, {bool closed = false}) {
    isOpen = open;
    onChanged?.call(open, closed: closed);
  }

  @override
  Future<bool> isSupported() async => supported;

  @override
  Future<bool> start(
    VideoPlayerController player, {
    required double aspectRatio,
    Rect? area,
  }) async {
    if (!refuses) change(true);
    return !refuses;
  }

  @override
  Future<void> stop() async => change(false);

  @override
  Future<void> arm(
    VideoPlayerController player, {
    required double aspectRatio,
    Rect? area,
  }) async => armed = player;

  @override
  Future<void> disarm() async => armed = null;
}
