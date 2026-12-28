import 'dart:io';

import 'package:quark/services/picture_in_picture.dart';
import 'package:video_player/video_player.dart';

/// A decrypted chat video can be written to a temp file and played.
bool get chatVideoPlaybackSupportedPlatform => true;

/// A player for the temporary file at [uri].
VideoPlayerController chatVideoPlayerPlatform(Uri uri) =>
    VideoPlayerController.file(
      File.fromUri(uri),
      videoPlayerOptions: pictureInPictureOptions,
    );
