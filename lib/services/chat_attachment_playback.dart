import 'package:material_ui/material_ui.dart';
import 'package:quark/services/chat_attachment_playback_stub.dart'
    if (dart.library.io) 'package:quark/services/chat_attachment_playback_io.dart'
    if (dart.library.js_interop) 'package:quark/services/chat_attachment_playback_web.dart';
import 'package:quark/services/decrypted_media.dart';
import 'package:quark/widgets/chat/chat_local_video_page.dart';

/// Whether a decrypted chat video can be played on this device.
///
/// A native build writes a temporary file. The web plays a blob URL. A
/// platform with neither cannot play one.
bool get chatVideoPlaybackSupported => chatVideoPlaybackSupportedPlatform;

/// Plays [plaintext] and returns when the player route is popped.
///
/// The player's bar saves the video with [onSaveToDevice] and
/// [onSaveToFiles]; a null one is left out.
///
/// [mime] is the blob type on the web. The temporary file, or the blob URL,
/// is released after the route pops. Throws [UnsupportedError] where
/// [chatVideoPlaybackSupported] is false; check that before opening
/// [plaintext], so a video is not decrypted only to be thrown away.
Future<void> playChatAttachmentVideo({
  required BuildContext context,
  required String name,
  required Stream<List<int>> plaintext,
  String mime = 'video/mp4',
  VoidCallback? onSaveToDevice,
  VoidCallback? onSaveToFiles,
}) async {
  final media = await openDecryptedMedia(
    name: name,
    mime: mime,
    plaintext: plaintext,
  );
  try {
    if (!context.mounted) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ChatLocalVideoPage(
          name: name,
          onSaveToDevice: onSaveToDevice,
          onSaveToFiles: onSaveToFiles,
          open: () => chatVideoPlayerPlatform(media.uri),
        ),
      ),
    );
  } finally {
    await media.release();
  }
}
