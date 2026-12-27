import 'package:material_ui/material_ui.dart';

/// One slider of a photo editor's controls on a single line: its name, then
/// the slider.
///
/// The name takes [labelWidth] whatever it says, so the sliders of stacked
/// rows start and end together.
///
/// Key: [sliderKey] on the [Slider].
///
/// ```dart
/// PhotoEditSliderRow(
///   label: 'Strength',
///   sliderKey: const ValueKey('photo_retouch_strength'),
///   value: strength,
///   onChanged: onStrengthChanged,
/// );
/// ```
class PhotoEditSliderRow extends StatelessWidget {
  /// Creates the slider row.
  const PhotoEditSliderRow({
    required this.label,
    required this.sliderKey,
    required this.value,
    required this.onChanged,
    this.min = 0,
    this.max = 1,
    super.key,
  });

  /// Width kept for the name, wide enough for the longest one.
  static const double labelWidth = 84;

  /// Height of the row.
  static const double height = 40;

  /// The slider's name, as a person reads it.
  final String label;

  /// Deterministic key on the slider.
  final Key sliderKey;

  /// The slider's value, clamped into [min] to [max].
  final double value;

  /// The lowest value.
  final double min;

  /// The highest value.
  final double max;

  /// Called with the value as the slider moves. Null disables it.
  final ValueChanged<double>? onChanged;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: height,
      child: Row(
        children: [
          SizedBox(
            width: labelWidth,
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.bodyMedium,
            ),
          ),
          Expanded(
            child: Slider(
              key: sliderKey,
              value: value.clamp(min, max),
              min: min,
              max: max,
              semanticFormatterCallback: (v) =>
                  '$label ${((v - min) / (max - min) * 100).round()}%',
              onChanged: onChanged,
            ),
          ),
        ],
      ),
    );
  }
}
