import 'package:video_player/video_player.dart';

/// The web plays a decrypted video from a blob URL.
bool get chatVideoPlaybackSupportedPlatform => true;

/// A player for the blob URL [uri].
VideoPlayerController chatVideoPlayerPlatform(Uri uri) =>
    VideoPlayerController.networkUrl(uri);
