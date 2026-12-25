import 'package:material_ui/material_ui.dart';

import '../models/video_edit.dart';
import '../core/quark_segmented_choice.dart';
import '../theme/quark_tokens.dart';
import 'video_edit_controls/video_color_panel.dart';
import 'video_edit_controls/video_crop_panel.dart';
import 'video_edit_controls/video_rotate_panel.dart';

/// The editing controls panel for a video clip: Rotate, Crop, and Color
/// (#4210).
///
/// Renders a full-width tool selector at the top and the active tool's panel
/// underneath. Each panel is a few short rows that end on the same footer,
/// so the video keeps most of a phone screen. On a wide window the panel
/// stops growing at [maxWidth]. All domain state lives in the caller; every
/// interaction reports out through callbacks.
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

  /// Widest the panel grows, so its rows stay readable on a desktop window.
  static const double maxWidth = 560;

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

  /// Switches between Rotate, Crop, and Color panels.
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
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: maxWidth),
        child: Padding(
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
              QuarkSegmentedChoice<VideoEditTool>(
                segments: [
                  for (final value in VideoEditTool.values)
                    ButtonSegment(
                      value: value,
                      label: Text(
                        value.label,
                        key: ValueKey('video_edit_tab_${value.name}'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                ],
                selected: tool,
                onChanged: onToolChanged,
              ),
              SizedBox(height: tokens.spacingSm),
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
        ),
      ),
    );
  }
}
