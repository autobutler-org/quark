import 'package:material_ui/material_ui.dart';

import '../../theme/quark_tokens.dart';

/// One labeled slider row of [RawDevelopControls]: a plain-English label,
/// its formatted readout, and a slider bounded from [min] to [max].
///
/// Key: [sliderKey] on the [Slider].
class RawDevelopSlider extends StatelessWidget {
  /// Creates a labeled RAW development slider at [value].
  const RawDevelopSlider({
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

  /// Plain-English name of what the slider controls.
  final String label;

  /// Writes a slider position as it reads beside [label]. A screen reader hears
  /// it after [label], for the current position and one step either way.
  final String Function(double value) formatValue;

  /// Current slider position, between [min] and [max].
  final double value;

  /// Minimum slider value.
  final double min;

  /// Maximum slider value.
  final double max;

  /// Discrete slider steps between [min] and [max].
  final int divisions;

  /// Deterministic key placed on the [Slider] for tests and Flutter Probe.
  final Key sliderKey;

  /// Called with the new value as the slider moves.
  final ValueChanged<double> onChanged;

  /// Called when the person lets go of the slider.
  final VoidCallback? onChangeEnd;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final textTheme = Theme.of(context).textTheme;
    return Padding(
      padding: EdgeInsets.only(top: tokens.spacingXs),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: textTheme.bodyMedium,
                ),
              ),
              SizedBox(width: tokens.spacingSm),
              Text(
                formatValue(value),
                style: textTheme.bodySmall?.copyWith(
                  color: tokens.secondaryForeground,
                ),
              ),
            ],
          ),
          Slider(
            key: sliderKey,
            min: min,
            max: max,
            divisions: divisions,
            value: value.clamp(min, max),
            label: formatValue(value),
            semanticFormatterCallback: (v) => '$label ${formatValue(v)}',
            onChanged: onChanged,
            onChangeEnd: onChangeEnd == null ? null : (_) => onChangeEnd!(),
          ),
        ],
      ),
    );
  }
}
