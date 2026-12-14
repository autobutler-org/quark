import 'package:material_ui/material_ui.dart';

import '../../models/photo_adjustments.dart';
import 'photo_value_slider.dart';

/// One row of [PhotoAdjustControls]: an adjustment's label, its value from
/// -100 to 100, or 0 to 100 for an amount with no opposite, and a slider over
/// the adjustment's range.
///
/// Key prefix: `photo_adjust_slider_<jsonKey>`, the [PhotoAdjustment.jsonKey].
class PhotoAdjustSlider extends StatelessWidget {
  /// Creates the row for [adjustment] at [value].
  const PhotoAdjustSlider({
    required this.adjustment,
    required this.value,
    required this.onChanged,
    this.onChangeEnd,
    super.key,
  });

  /// The adjustment the row sets.
  final PhotoAdjustment adjustment;

  /// Its value, from [PhotoAdjustment.min] to 1.
  final double value;

  /// Called with the new value as the slider moves.
  final ValueChanged<double> onChanged;

  /// Called as the slider is let go. Null when the caller does not care.
  final VoidCallback? onChangeEnd;

  @override
  Widget build(BuildContext context) {
    return PhotoValueSlider(
      label: adjustment.label,
      valueText: adjustment.format(value),
      value: value,
      min: adjustment.min,
      max: 1,
      divisions: ((1 - adjustment.min) * 100).round(),
      sliderKey: ValueKey('photo_adjust_slider_${adjustment.jsonKey}'),
      onChanged: onChanged,
      onChangeEnd: onChangeEnd,
    );
  }
}
