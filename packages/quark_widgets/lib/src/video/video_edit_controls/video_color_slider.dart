import 'package:material_ui/material_ui.dart';

import '../../models/video_edit.dart';

/// One slider row in [VideoColorPanel]: the name, the slider and its value
/// on a single line, with fixed name and value widths so the sliders of
/// every row start and end together (#4210).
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

  /// Width kept for the name, wide enough for the longest one.
  static const double labelWidth = 84;

  /// Width kept for the value, wide enough for a signed three-digit number.
  static const double valueWidth = 40;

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
    return Row(
      children: [
        SizedBox(width: labelWidth, child: Text(label)),
        Expanded(
          child: Slider(
            key: sliderKey,
            min: -1,
            max: 1,
            divisions: 200,
            value: value.clamp(-1.0, 1.0),
            label: label,
            semanticFormatterCallback: (v) =>
                '$label ${VideoColorValues.formatSlider(v)}',
            onChanged: onChanged,
          ),
        ),
        SizedBox(
          width: valueWidth,
          child: Text(
            VideoColorValues.formatSlider(value),
            textAlign: TextAlign.end,
            style: const TextStyle(
              fontFeatures: [FontFeature.tabularFigures()],
            ),
          ),
        ),
      ],
    );
  }
}
