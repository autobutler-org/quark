import 'package:video_player/video_player.dart';

/// A build with nowhere to hand a decrypted video to the player.
bool get chatVideoPlaybackSupportedPlatform => false;

/// Throws [UnsupportedError].
VideoPlayerController chatVideoPlayerPlatform(Uri uri) =>
    throw UnsupportedError('This platform cannot play a chat video');
