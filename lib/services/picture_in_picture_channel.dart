import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:quark/services/picture_in_picture.dart';
import 'package:quark/utils/app_log.dart';
import 'package:video_player/video_player.dart';

/// The apps' picture-in-picture, on the `org.autobutler.quark/picture_in_picture`
/// channel: `PictureInPictureChannel.kt` on Android and
/// `PictureInPictureChannel.swift` on iOS. The desktop apps play through
/// libmpv and have none.
class PlatformPictureInPicture extends PictureInPicture {
  /// Creates the phone's.
  PlatformPictureInPicture() : super.base();

  /// The channel, for tests to stand in for the phone.
  @visibleForTesting
  static const channel = MethodChannel(
    'org.autobutler.quark/picture_in_picture',
  );

  static bool get _isPhone =>
      defaultTargetPlatform == TargetPlatform.iOS ||
      defaultTargetPlatform == TargetPlatform.android;

  @override
  bool get shrinksApp => defaultTargetPlatform == TargetPlatform.android;

  @override
  Future<bool> isSupported() async {
    if (!_isPhone) return false;
    channel.setMethodCallHandler(_onCall);
    return await _call('isSupported') == true;
  }

  Future<void> _onCall(MethodCall call) async {
    if (call.method != 'changed') return;
    final args = call.arguments as Map<Object?, Object?>;
    onChanged?.call(args['isOpen'] == true, closed: args['closed'] == true);
  }

  @override
  Future<bool> start(
    VideoPlayerController player, {
    required double aspectRatio,
    Rect? area,
  }) async => await _call('start', _video(player, aspectRatio, area)) == true;

  @override
  Future<void> stop() => _call('stop');

  @override
  Future<void> arm(
    VideoPlayerController player, {
    required double aspectRatio,
    Rect? area,
  }) => _call('arm', _video(player, aspectRatio, area));

  @override
  Future<void> disarm() => _call('disarm');

  // iOS finds the plugin's layer by the URL it plays.
  static Map<String, Object?> _video(
    VideoPlayerController player,
    double aspectRatio,
    Rect? area,
  ) => {
    'url': player.dataSource,
    'aspectRatio': aspectRatio,
    if (area != null) 'area': [area.left, area.top, area.width, area.height],
  };

  /// Null when the phone refused, or has no such channel.
  static Future<Object?> _call(String method, [Object? arguments]) async {
    try {
      return await channel.invokeMethod<Object?>(method, arguments);
    } on MissingPluginException {
      return null;
    } on PlatformException catch (e, stack) {
      AppLog.instance.error('Picture-in-picture $method failed', e, stack);
      return null;
    }
  }
}
