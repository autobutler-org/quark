import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../theme/quark_tokens.dart';

/// The Rotate & Flip panel of [VideoEditControls]: quarter-turn buttons,
/// sideways/upside-down flip toggles, reset, and a plain-language note about
/// how edits are saved (#4210).
///
/// Key prefixes: `video_edit_turn_left`, `video_edit_turn_right`,
/// `video_edit_flip_h`, `video_edit_flip_v`, `video_edit_rotate_reset`.
class VideoRotatePanel extends StatelessWidget {
  /// Creates the Rotate & Flip panel.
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
        Wrap(
          spacing: tokens.spacingSm,
          runSpacing: tokens.spacingSm,
          alignment: WrapAlignment.center,
          children: [
            OutlinedButton.icon(
              key: const ValueKey('video_edit_turn_left'),
              onPressed: onTurnLeft,
              icon: const Icon(
                QuarkIcons.rotate_90_degrees_ccw_outlined,
                size: 18,
              ),
              label: const Text('Turn left'),
            ),
            OutlinedButton.icon(
              key: const ValueKey('video_edit_turn_right'),
              onPressed: onTurnRight,
              icon: const Icon(
                QuarkIcons.rotate_90_degrees_cw_outlined,
                size: 18,
              ),
              label: const Text('Turn right'),
            ),
            FilterChip(
              key: const ValueKey('video_edit_flip_h'),
              avatar: const Icon(QuarkIcons.flip, size: 18),
              label: const Text('Flip sideways'),
              selected: flipHorizontal,
              onSelected: (_) => onToggleFlipHorizontal(),
            ),
            FilterChip(
              key: const ValueKey('video_edit_flip_v'),
              avatar: const Icon(QuarkIcons.flip, size: 18),
              label: const Text('Flip upside down'),
              selected: flipVertical,
              onSelected: (_) => onToggleFlipVertical(),
            ),
            TextButton.icon(
              key: const ValueKey('video_edit_rotate_reset'),
              onPressed: onReset,
              icon: const Icon(QuarkIcons.restart, size: 18),
              label: const Text('Reset'),
            ),
          ],
        ),
        SizedBox(height: tokens.spacingSm),
        Text(
          _turnSummary,
          textAlign: TextAlign.center,
          style: Theme.of(
            context,
          ).textTheme.bodySmall?.copyWith(color: tokens.mutedForeground),
        ),
        SizedBox(height: tokens.spacingXs),
        Text(
          note,
          textAlign: TextAlign.center,
          style: Theme.of(
            context,
          ).textTheme.bodySmall?.copyWith(color: tokens.mutedForeground),
        ),
      ],
    );
  }
}
