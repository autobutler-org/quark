import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../models/video_edit.dart';
import 'video_color_slider.dart';

/// The Color panel of [VideoEditControls]: plain-language sliders for
/// Brightness, Contrast, Color, and Warmth, plus Reset color (#4210).
///
/// Key prefixes: `video_edit_slider_exposure`, `video_edit_slider_contrast`,
/// `video_edit_slider_saturation`, `video_edit_slider_warmth`,
/// `video_edit_color_reset`.
class VideoColorPanel extends StatelessWidget {
  /// Creates the Color panel.
  const VideoColorPanel({
    required this.color,
    required this.onChanged,
    required this.onReset,
    super.key,
  });

  /// Current color values in `[-1, 1]`.
  final VideoColorValues color;

  /// Called with updated [VideoColorValues] as any slider moves.
  final ValueChanged<VideoColorValues> onChanged;

  /// Resets all color sliders to zero. Null when already unchanged.
  final VoidCallback? onReset;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        VideoColorSlider(
          label: 'Brightness',
          value: color.exposure,
          sliderKey: const ValueKey('video_edit_slider_exposure'),
          onChanged: (v) => onChanged(color.copyWith(exposure: v)),
        ),
        VideoColorSlider(
          label: 'Contrast',
          value: color.contrast,
          sliderKey: const ValueKey('video_edit_slider_contrast'),
          onChanged: (v) => onChanged(color.copyWith(contrast: v)),
        ),
        VideoColorSlider(
          label: 'Color',
          value: color.saturation,
          sliderKey: const ValueKey('video_edit_slider_saturation'),
          onChanged: (v) => onChanged(color.copyWith(saturation: v)),
        ),
        VideoColorSlider(
          label: 'Warmth',
          value: color.warmth,
          sliderKey: const ValueKey('video_edit_slider_warmth'),
          onChanged: (v) => onChanged(color.copyWith(warmth: v)),
        ),
        Align(
          alignment: AlignmentDirectional.centerEnd,
          child: TextButton.icon(
            key: const ValueKey('video_edit_color_reset'),
            onPressed: color.isIdentity ? null : onReset,
            icon: const Icon(QuarkIcons.restart, size: 18),
            label: const Text('Reset color'),
          ),
        ),
      ],
    );
  }
}
