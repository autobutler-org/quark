import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/video_window_controller.dart';
import 'package:quark/models/video_session.dart';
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

/// Plays the attachment [id], whose bytes are [plaintext], and returns when
/// the player route is popped. One playing in the small window goes back to
/// its full page instead (#5840).
///
/// The player's bar saves the video with [onSaveToDevice] and
/// [onSaveToFiles]; a null one is left out, and both are while [canSave] says
/// no, since the small window outlives the chat page.
///
/// [mime] is the blob type on the web. The temporary file, or the blob URL,
/// is released when the video is closed, on its page or in the small window.
/// Throws [UnsupportedError] where [chatVideoPlaybackSupported] is false; check
/// that before opening [plaintext], so a video is not decrypted only to be
/// thrown away.
Future<void> playChatAttachmentVideo({
  required BuildContext context,
  required String id,
  required String name,
  required Stream<List<int>> plaintext,
  String mime = 'video/mp4',
  VoidCallback? onSaveToDevice,
  VoidCallback? onSaveToFiles,
  bool Function() canSave = _always,
}) async {
  final sessionId = ('chat', id);
  final windowed = VideoWindowController.instance.windowed;
  if (windowed?.id == sessionId) return windowed!.expand?.call();
  final media = await openDecryptedMedia(
    name: name,
    mime: mime,
    plaintext: plaintext,
  );
  if (!context.mounted) return media.release();
  final session = VideoSession(
    id: sessionId,
    name: name,
    player: chatVideoPlayerPlatform(media.uri),
    release: media.release,
    isChat: true,
  );
  // The page disposes the session, or leaves it to the small window.
  await Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => ChatLocalVideoPage(
        session: session,
        onSaveToDevice: onSaveToDevice,
        onSaveToFiles: onSaveToFiles,
        canSave: canSave,
      ),
    ),
  );
}

bool _always() => true;
