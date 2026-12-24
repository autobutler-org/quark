import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../models/video_edit.dart';
import '../theme/quark_tokens.dart';
import 'video_edit_controls/video_color_panel.dart';
import 'video_edit_controls/video_crop_panel.dart';
import 'video_edit_controls/video_rotate_panel.dart';

/// The editing controls panel for a video clip: Rotate & Flip, Crop, and
/// Color (#4210).
///
/// Renders a segmented tool selector at the top and the active tool's panel
/// underneath. All domain state lives in the caller; every interaction reports
/// out through callbacks.
///
/// Key prefixes: `video_edit_tab_rotate`, `video_edit_tab_crop`,
/// `video_edit_tab_color`, `video_edit_turn_left`, `video_edit_turn_right`,
/// `video_edit_flip_h`, `video_edit_flip_v`, `video_edit_rotate_reset`,
/// `video_edit_crop_preset_<name>`, `video_edit_crop_reset`,
/// `video_edit_slider_exposure`, `video_edit_slider_contrast`,
/// `video_edit_slider_saturation`, `video_edit_slider_warmth`,
/// `video_edit_color_reset`.
///
/// ```dart
/// VideoEditControls(
///   tool: VideoEditTool.rotate,
///   turnDegrees: 0,
///   edits: VideoPlaybackEdits.none,
///   cropAspect: VideoCropAspect.free,
///   canBakeRotation: true,
///   onToolChanged: (tool) {},
///   onTurnLeft: () {},
///   onTurnRight: () {},
///   onToggleFlipHorizontal: () {},
///   onToggleFlipVertical: () {},
///   onResetRotate: null,
///   onCropAspectChanged: (aspect) {},
///   onResetCrop: null,
///   onColorChanged: (color) {},
///   onResetColor: null,
/// );
/// ```
class VideoEditControls extends StatelessWidget {
  /// Creates the video editing controls panel.
  const VideoEditControls({
    required this.tool,
    required this.turnDegrees,
    required this.edits,
    required this.cropAspect,
    required this.canBakeRotation,
    required this.onToolChanged,
    required this.onTurnLeft,
    required this.onTurnRight,
    required this.onToggleFlipHorizontal,
    required this.onToggleFlipVertical,
    required this.onResetRotate,
    required this.onCropAspectChanged,
    required this.onResetCrop,
    required this.onColorChanged,
    required this.onResetColor,
    super.key,
  });

  /// Currently open tool panel.
  final VideoEditTool tool;

  /// Clockwise degrees added in this session (`0`, `90`, `180`, `270`).
  final int turnDegrees;

  /// Current draft playback edits (flip, crop, color).
  final VideoPlaybackEdits edits;

  /// Active crop aspect preset.
  final VideoCropAspect cropAspect;

  /// Whether quarter turns save into the video file for every player.
  final bool canBakeRotation;

  /// Switches between Rotate & Flip, Crop, and Color panels.
  final ValueChanged<VideoEditTool> onToolChanged;

  /// Turns the video 90 degrees counterclockwise.
  final VoidCallback onTurnLeft;

  /// Turns the video 90 degrees clockwise.
  final VoidCallback onTurnRight;

  /// Toggles left-to-right flip.
  final VoidCallback onToggleFlipHorizontal;

  /// Toggles top-to-bottom flip.
  final VoidCallback onToggleFlipVertical;

  /// Resets rotation and flips. Null when nothing to reset.
  final VoidCallback? onResetRotate;

  /// Selects a crop aspect preset.
  final ValueChanged<VideoCropAspect> onCropAspectChanged;

  /// Resets crop to the full frame. Null when already uncropped.
  final VoidCallback? onResetCrop;

  /// Updates the color sliders.
  final ValueChanged<VideoColorValues> onColorChanged;

  /// Resets all color sliders to zero. Null when already unchanged.
  final VoidCallback? onResetColor;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    return Padding(
      padding: EdgeInsets.fromLTRB(
        tokens.spacingMd,
        tokens.spacingSm,
        tokens.spacingMd,
        tokens.spacingXs,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Center(
            child: SegmentedButton<VideoEditTool>(
              showSelectedIcon: false,
              segments: const [
                ButtonSegment(
                  value: VideoEditTool.rotate,
                  icon: Icon(
                    QuarkIcons.rotate_90_degrees_cw_outlined,
                    size: 16,
                  ),
                  label: Text(
                    'Rotate & Flip',
                    key: ValueKey('video_edit_tab_rotate'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                ButtonSegment(
                  value: VideoEditTool.crop,
                  icon: Icon(QuarkIcons.crop, size: 16),
                  label: Text(
                    'Crop',
                    key: ValueKey('video_edit_tab_crop'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                ButtonSegment(
                  value: VideoEditTool.color,
                  icon: Icon(QuarkIcons.tune, size: 16),
                  label: Text(
                    'Color',
                    key: ValueKey('video_edit_tab_color'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
              selected: {tool},
              onSelectionChanged: (selected) {
                if (selected.isNotEmpty) onToolChanged(selected.first);
              },
            ),
          ),
          SizedBox(height: tokens.spacingMd),
          switch (tool) {
            VideoEditTool.rotate => VideoRotatePanel(
              turnDegrees: turnDegrees,
              flipHorizontal: edits.flipHorizontal,
              flipVertical: edits.flipVertical,
              canBakeRotation: canBakeRotation,
              onTurnLeft: onTurnLeft,
              onTurnRight: onTurnRight,
              onToggleFlipHorizontal: onToggleFlipHorizontal,
              onToggleFlipVertical: onToggleFlipVertical,
              onReset: onResetRotate,
            ),
            VideoEditTool.crop => VideoCropPanel(
              aspect: cropAspect,
              hasCrop: !edits.crop.isFull,
              onAspectChanged: onCropAspectChanged,
              onReset: onResetCrop,
            ),
            VideoEditTool.color => VideoColorPanel(
              color: edits.color,
              onChanged: onColorChanged,
              onReset: onResetColor,
            ),
          },
        ],
      ),
    );
  }
}
