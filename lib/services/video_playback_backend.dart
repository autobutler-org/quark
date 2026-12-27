import 'package:flutter/foundation.dart';
import 'package:quark/utils/app_log.dart';
import 'package:video_player_media_kit/video_player_media_kit.dart';

/// Makes `video_player` play through libmpv on desktop: media_kit's player is
/// registered as the `VideoPlayerPlatform`, so every `VideoPlayerController`
/// in the app uses it unchanged. Linux (#3151) and Windows have no
/// implementation of their own. macOS has AVFoundation, which cannot play
/// Matroska or WebM, so it uses libmpv too (#5678). Everywhere else this does
/// nothing, and Android, iOS and web keep the backends `video_player`
/// endorses.
///
/// [isWeb], [platform] and [initialize] exist for tests; the defaults are the
/// running platform and the real media_kit setup. A libmpv that fails to load
/// is logged rather than thrown, so the app still launches without playback.
void installVideoPlaybackBackend({
  bool isWeb = kIsWeb,
  TargetPlatform? platform,
  void Function() initialize = _initializeMediaKit,
}) {
  final isDesktop = switch (platform ?? defaultTargetPlatform) {
    TargetPlatform.linux ||
    TargetPlatform.macOS ||
    TargetPlatform.windows => true,
    TargetPlatform.android ||
    TargetPlatform.iOS ||
    TargetPlatform.fuchsia => false,
  };
  if (isWeb || !isDesktop) return;
  try {
    initialize();
  } catch (e, stack) {
    AppLog.instance.error('Video playback is unavailable', e, stack);
  }
}

void _initializeMediaKit() => VideoPlayerMediaKit.ensureInitialized(
  linux: true,
  macOS: true,
  windows: true,
);
