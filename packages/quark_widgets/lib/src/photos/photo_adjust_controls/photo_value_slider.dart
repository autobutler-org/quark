import 'package:material_ui/material_ui.dart';

/// One labeled slider row of [PhotoAdjustControls]: the label, a slider from
/// [min] to [max] and the value as [formatValue] writes it, on a single line
/// with fixed label and value widths so the sliders of every row start and
/// end together (#5492). A label too long for its width wraps onto a second
/// line beside the slider rather than pushing it down.
///
/// Key: [sliderKey] on the slider.
class PhotoValueSlider extends StatelessWidget {
  /// Creates the row at [value].
  const PhotoValueSlider({
    required this.label,
    required this.formatValue,
    required this.value,
    required this.min,
    required this.max,
    required this.divisions,
    required this.sliderKey,
    required this.onChanged,
    this.onChangeEnd,
    super.key,
  });

  /// Width kept for the label, wide enough for "Local contrast" on one line.
  static const double labelWidth = 104;

  /// Width kept for the value, wide enough for a gamma of "10.00".
  static const double valueWidth = 40;

  /// What the slider sets.
  final String label;

  /// Writes a slider position as it reads beside the label. A screen reader hears
  /// it after [label], for the current position and one step either way.
  final String Function(double value) formatValue;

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
    return Row(
      children: [
        SizedBox(
          width: labelWidth,
          child: Text(label, maxLines: 2, overflow: TextOverflow.ellipsis),
        ),
        Expanded(
          child: Slider(
            key: sliderKey,
            min: min,
            max: max,
            divisions: divisions,
            value: value.clamp(min, max),
            label: label,
            semanticFormatterCallback: (v) => '$label ${formatValue(v)}',
            onChanged: onChanged,
            onChangeEnd: onChangeEnd == null ? null : (_) => onChangeEnd!(),
          ),
        ),
        SizedBox(
          width: valueWidth,
          child: Text(
            formatValue(value),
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
