import 'package:material_ui/material_ui.dart';

import '../../models/video_edit.dart';
import '../../theme/quark_tokens.dart';
import 'video_edit_panel_footer.dart';

/// The Crop panel of [VideoEditControls]: one row of aspect ratio chips that
/// scrolls sideways when it runs out of room, above the drag hint and Reset
/// (#4210).
///
/// Key prefixes: `video_edit_crop_preset_<name>`, `video_edit_crop_reset`.
class VideoCropPanel extends StatelessWidget {
  /// Creates the Crop panel.
  const VideoCropPanel({
    required this.aspect,
    required this.hasCrop,
    required this.onAspectChanged,
    required this.onReset,
    super.key,
  });

  /// Currently selected crop aspect preset.
  final VideoCropAspect aspect;

  /// Whether the crop rectangle differs from the full frame.
  final bool hasCrop;

  /// Called when the user selects an aspect preset chip.
  final ValueChanged<VideoCropAspect> onAspectChanged;

  /// Resets the crop to the full frame. Null when already uncropped.
  final VoidCallback? onReset;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            spacing: tokens.spacingSm,
            children: [
              for (final preset in VideoCropAspect.values)
                ChoiceChip(
                  mouseCursor: WidgetStateMouseCursor.clickable,
                  key: ValueKey('video_edit_crop_preset_${preset.name}'),
                  label: Text(preset.label),
                  selected: aspect == preset,
                  onSelected: (_) => onAspectChanged(preset),
                ),
            ],
          ),
        ),
        SizedBox(height: tokens.spacingXs),
        VideoEditPanelFooter(
          message: 'Drag the corners on the video to frame it.',
          resetKey: const ValueKey('video_edit_crop_reset'),
          onReset: hasCrop ? onReset : null,
        ),
      ],
    );
  }
}
