import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/video_window_controller.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/file_browser_dialog_utils.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:video_player/video_player.dart';

/// Takes the video on [player] out of Quark into the system's own window, and
/// brings it back (#5841). Not there where the platform has no such window.
///
/// Key: `video_picture_in_picture_button`.
class PictureInPictureButton extends StatelessWidget {
  /// Creates the button for [player], calling [onInteraction] on a tap.
  const PictureInPictureButton({
    required this.player,
    required this.onInteraction,
    super.key,
  });

  /// The player whose controls this is in.
  final VideoPlayerController player;

  /// Keeps the controls from fading.
  final VoidCallback onInteraction;

  @override
  Widget build(BuildContext context) {
    final video = VideoWindowController.instance;
    return ListenableBuilder(
      listenable: video,
      builder: (context, _) => !video.canPopOut(player)
          ? const SizedBox.shrink()
          : IconButton(
              key: const ValueKey('video_picture_in_picture_button'),
              tooltip: video.poppedOut == null
                  ? 'Picture-in-picture'
                  : 'Exit picture-in-picture',
              onPressed: () async {
                onInteraction();
                final done = await video.togglePoppedOut();
                if (!done && context.mounted) {
                  showMessage(context, Errors.pictureInPictureRefused);
                }
              },
              icon: const Icon(QuarkIcons.open_in_new, color: Colors.white),
            ),
    );
  }
}
