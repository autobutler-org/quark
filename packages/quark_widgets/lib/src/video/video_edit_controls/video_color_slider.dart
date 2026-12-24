import 'package:material_ui/material_ui.dart';

import '../../models/video_edit.dart';

/// One labeled slider row in [VideoColorPanel] (#4210).
///
/// Key: [sliderKey] on the [Slider].
class VideoColorSlider extends StatelessWidget {
  /// Creates one color slider row.
  const VideoColorSlider({
    required this.label,
    required this.value,
    required this.sliderKey,
    required this.onChanged,
    super.key,
  });

  /// Plain-language slider name (for example "Brightness").
  final String label;

  /// Current adjustment value in `[-1, 1]`.
  final double value;

  /// Deterministic key on the slider widget.
  final Key sliderKey;

  /// Called as the slider moves.
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            Expanded(child: Text(label)),
            Text(
              VideoColorValues.formatSlider(value),
              style: const TextStyle(
                fontFeatures: [FontFeature.tabularFigures()],
              ),
            ),
          ],
        ),
        Slider(
          key: sliderKey,
          min: -1,
          max: 1,
          divisions: 200,
          value: value.clamp(-1.0, 1.0),
          label: label,
          onChanged: onChanged,
        ),
      ],
    );
  }
}
