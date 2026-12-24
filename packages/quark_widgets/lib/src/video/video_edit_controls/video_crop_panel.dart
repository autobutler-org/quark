import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../models/video_edit.dart';
import '../../theme/quark_tokens.dart';

/// The Crop panel of [VideoEditControls]: aspect ratio preset chips and a
/// Reset button (#4210).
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
        Wrap(
          spacing: tokens.spacingSm,
          runSpacing: tokens.spacingXs,
          alignment: WrapAlignment.center,
          children: [
            for (final preset in VideoCropAspect.values)
              ChoiceChip(
                key: ValueKey('video_edit_crop_preset_${preset.name}'),
                label: Text(preset.label),
                selected: aspect == preset,
                onSelected: (_) => onAspectChanged(preset),
              ),
            TextButton.icon(
              key: const ValueKey('video_edit_crop_reset'),
              onPressed: hasCrop ? onReset : null,
              icon: const Icon(QuarkIcons.restart, size: 18),
              label: const Text('Reset crop'),
            ),
          ],
        ),
        SizedBox(height: tokens.spacingSm),
        Text(
          'Drag the corners on the video to frame it.',
          textAlign: TextAlign.center,
          style: Theme.of(
            context,
          ).textTheme.bodySmall?.copyWith(color: tokens.mutedForeground),
        ),
      ],
    );
  }
}
