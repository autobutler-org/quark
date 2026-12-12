import 'package:material_ui/material_ui.dart';
import 'package:quark/utils/image_viewer_config.dart';
import 'package:quark/widgets/image_viewer/live_motion_copy.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:video_player/video_player.dart';

/// The key photo picker's picture (#4159): the photo as the viewer shows it,
/// with the paused motion over it once [player] is ready, so the frame under
/// the strip's handle sits exactly where the still does.
///
/// The motion covers the still's own box and fades in over
/// [ImageViewerConfig.keyPhotoFadeDuration], or at once under reduced
/// motion. Both turn by the photo's saved [rotationQuarters]. A motion that
/// will not play leaves the still with [liveMotionUnavailableMessage] under
/// it, keyed `live_key_photo_unplayable`.
class KeyPhotoPreview extends StatelessWidget {
  /// The photo as the viewer shows it, drawn until the motion is ready.
  final ImageProvider still;

  /// The paused motion, or null while it loads.
  final VideoPlayerController? player;

  /// Whether the motion could not be loaded.
  final bool unplayable;

  /// The photo's saved rotation, in quarter turns clockwise.
  final int rotationQuarters;

  const KeyPhotoPreview({
    super.key,
    required this.still,
    required this.player,
    required this.rotationQuarters,
    this.unplayable = false,
  });

  @override
  Widget build(BuildContext context) {
    final player = this.player;
    final picture = RotatedBox(
      quarterTurns: rotationQuarters,
      child: Stack(
        children: [
          Image(image: still, fit: BoxFit.contain, gaplessPlayback: true),
          Positioned.fill(
            child: AnimatedOpacity(
              opacity: player == null ? 0 : 1,
              duration: reduceMotionOf(context)
                  ? Duration.zero
                  : ImageViewerConfig.keyPhotoFadeDuration,
              child: player == null
                  ? const SizedBox.shrink()
                  : FittedBox(
                      fit: BoxFit.cover,
                      clipBehavior: Clip.hardEdge,
                      child: SizedBox.fromSize(
                        size: player.value.size,
                        child: VideoPlayer(player),
                      ),
                    ),
            ),
          ),
        ],
      ),
    );
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Flexible(child: Center(child: picture)),
        if (unplayable)
          const Padding(
            key: ValueKey('live_key_photo_unplayable'),
            padding: EdgeInsets.all(16),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(QuarkIcons.error_outline, size: 18),
                SizedBox(width: 8),
                Flexible(
                  child: Text(
                    liveMotionUnavailableMessage,
                    textAlign: TextAlign.center,
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }
}
