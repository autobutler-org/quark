import 'package:material_ui/material_ui.dart';

/// One labeled slider row of [PhotoAdjustControls]: the label, the value as
/// [valueText] shows it, and a slider from [min] to [max].
///
/// Key: [sliderKey] on the slider.
class PhotoValueSlider extends StatelessWidget {
  /// Creates the row at [value].
  const PhotoValueSlider({
    required this.label,
    required this.valueText,
    required this.value,
    required this.min,
    required this.max,
    required this.divisions,
    required this.sliderKey,
    required this.onChanged,
    this.onChangeEnd,
    super.key,
  });

  /// What the slider sets.
  final String label;

  /// The value as it reads beside the label.
  final String valueText;

  /// The slider's position, from [min] to [max].
  final double value;

  /// The slider's left end.
  final double min;

  /// The slider's right end.
  final double max;

  /// How many steps the slider moves in.
  final int divisions;

  /// The slider's key, for a `.probe` script.
  final Key sliderKey;

  /// Called with the new position as the slider moves.
  final ValueChanged<double> onChanged;

  /// Called as the slider is let go. Null when the caller does not care.
  final VoidCallback? onChangeEnd;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(child: Text(label)),
            Text(valueText),
          ],
        ),
        Slider(
          key: sliderKey,
          min: min,
          max: max,
          divisions: divisions,
          value: value.clamp(min, max),
          label: label,
          onChanged: onChanged,
          onChangeEnd: onChangeEnd == null ? null : (_) => onChangeEnd!(),
        ),
      ],
    );
  }
}
