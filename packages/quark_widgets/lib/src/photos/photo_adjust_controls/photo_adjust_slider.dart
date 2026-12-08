import 'package:material_ui/material_ui.dart';

import '../../models/photo_adjustments.dart';

/// One row of [PhotoAdjustControls]: an adjustment's label, its value from
/// -100 to 100, and a slider from -1 to 1 centered on 0.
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

  /// Its value, from -1 to 1.
  final double value;

  /// Called with the new value as the slider moves.
  final ValueChanged<double> onChanged;

  /// Called as the slider is let go. Null when the caller does not care.
  final VoidCallback? onChangeEnd;

  @override
  Widget build(BuildContext context) {
    final shown = (value * 100).round();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(child: Text(adjustment.label)),
            Text(shown > 0 ? '+$shown' : '$shown'),
          ],
        ),
        Slider(
          key: ValueKey('photo_adjust_slider_${adjustment.jsonKey}'),
          min: -1,
          max: 1,
          divisions: 200,
          value: value.clamp(-1.0, 1.0),
          label: adjustment.label,
          onChanged: onChanged,
          onChangeEnd: onChangeEnd == null ? null : (_) => onChangeEnd!(),
        ),
      ],
    );
  }
}
