import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../theme/quark_tokens.dart';
import 'video_edit_action_tile.dart';
import 'video_edit_panel_footer.dart';

/// The Rotate panel of [VideoEditControls]: one row of four equal tiles, the
/// two quarter turns then the two flip toggles, above a line that says how
/// the video is turned, Reset, and a plain-language note about how edits are
/// saved (#4210).
///
/// Key prefixes: `video_edit_turn_left`, `video_edit_turn_right`,
/// `video_edit_flip_h`, `video_edit_flip_v`, `video_edit_rotate_reset`.
class VideoRotatePanel extends StatelessWidget {
  /// Creates the Rotate panel.
  const VideoRotatePanel({
    required this.turnDegrees,
    required this.flipHorizontal,
    required this.flipVertical,
    required this.canBakeRotation,
    required this.onTurnLeft,
    required this.onTurnRight,
    required this.onToggleFlipHorizontal,
    required this.onToggleFlipVertical,
    required this.onReset,
    super.key,
  });

  /// Clockwise degrees added in this edit session (`0`, `90`, `180`, `270`).
  final int turnDegrees;

  /// Whether the picture is mirrored sideways.
  final bool flipHorizontal;

  /// Whether the picture is mirrored upside down.
  final bool flipVertical;

  /// Whether the file's container saves quarter turns into the video file for
  /// every player (MP4/MOV/M4V/3GP/3G2).
  final bool canBakeRotation;

  /// Turns the video 90 degrees left (counterclockwise).
  final VoidCallback onTurnLeft;

  /// Turns the video 90 degrees right (clockwise).
  final VoidCallback onTurnRight;

  /// Mirrors the video left-to-right.
  final VoidCallback onToggleFlipHorizontal;

  /// Mirrors the video top-to-bottom.
  final VoidCallback onToggleFlipVertical;

  /// Resets rotation and flips back to unchanged. Null when nothing changed.
  final VoidCallback? onReset;

  String get _turnSummary => switch (turnDegrees % 360) {
    90 => 'Turned 90° right',
    180 => 'Turned upside down (180°)',
    270 => 'Turned 90° left',
    _ => 'Original orientation',
  };

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final note = canBakeRotation
        ? 'Turns save into the video file for every player. Crop, flip, and '
              'color show inside Quark.'
        : 'Edits to this video format show inside Quark. The original file '
              'stays unchanged.';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: tokens.spacingSm,
            children: [
              Expanded(
                child: VideoEditActionTile(
                  key: const ValueKey('video_edit_turn_left'),
                  icon: QuarkIcons.rotate_90_degrees_ccw_outlined,
                  label: 'Turn left',
                  onPressed: onTurnLeft,
                ),
              ),
              Expanded(
                child: VideoEditActionTile(
                  key: const ValueKey('video_edit_turn_right'),
                  icon: QuarkIcons.rotate_90_degrees_cw_outlined,
                  label: 'Turn right',
                  onPressed: onTurnRight,
                ),
              ),
              Expanded(
                child: VideoEditActionTile(
                  key: const ValueKey('video_edit_flip_h'),
                  icon: QuarkIcons.flip,
                  label: 'Flip sideways',
                  selected: flipHorizontal,
                  onPressed: onToggleFlipHorizontal,
                ),
              ),
              Expanded(
                child: VideoEditActionTile(
                  key: const ValueKey('video_edit_flip_v'),
                  icon: QuarkIcons.flip,
                  iconQuarterTurns: 1,
                  label: 'Flip upside down',
                  selected: flipVertical,
                  onPressed: onToggleFlipVertical,
                ),
              ),
            ],
          ),
        ),
        SizedBox(height: tokens.spacingXs),
        VideoEditPanelFooter(
          message: _turnSummary,
          resetKey: const ValueKey('video_edit_rotate_reset'),
          onReset: onReset,
        ),
        Text(
          note,
          style: Theme.of(
            context,
          ).textTheme.bodySmall?.copyWith(color: tokens.mutedForeground),
        ),
      ],
    );
  }
}
