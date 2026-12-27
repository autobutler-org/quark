import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../models/photo_tone_channels.dart';
import 'photo_value_slider.dart';

/// The levels of one channel in [PhotoAdjustControls]: the black point and
/// the white point from 0 to 255, each kept a step from the other, and the
/// gamma from 0.10 to 10.00 on a scale that puts 1.00 in the middle.
///
/// Keys: `photo_levels_black`, `photo_levels_white` and `photo_levels_gamma`
/// on the sliders.
class PhotoLevelsPanel extends StatelessWidget {
  /// Creates the sliders at [level].
  const PhotoLevelsPanel({
    required this.level,
    required this.onChanged,
    this.onChangeEnd,
    super.key,
  });

  /// The channel's level.
  final PhotoLevel level;

  /// Called with the whole level as a slider moves.
  final ValueChanged<PhotoLevel> onChanged;

  /// Called as a slider is let go. Null when the caller does not care.
  final VoidCallback? onChangeEnd;

  /// One step of the black and white points: one 8-bit value.
  static const step = 1 / 255;

  @override
  Widget build(BuildContext context) {
    final gammaPosition = math.log(level.gamma) / math.ln10;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        PhotoValueSlider(
          label: 'Black point',
          formatValue: (v) => '${(v * 255).round()}',
          value: level.black,
          min: 0,
          max: 1,
          divisions: 255,
          sliderKey: const ValueKey('photo_levels_black'),
          onChanged: (v) => onChanged(
            level.copyWith(
              black: v.clamp(0.0, (level.white - step).clamp(0.0, 1.0)),
            ),
          ),
          onChangeEnd: onChangeEnd,
        ),
        PhotoValueSlider(
          label: 'White point',
          formatValue: (v) => '${(v * 255).round()}',
          value: level.white,
          min: 0,
          max: 1,
          divisions: 255,
          sliderKey: const ValueKey('photo_levels_white'),
          onChanged: (v) => onChanged(
            level.copyWith(
              white: v.clamp((level.black + step).clamp(0.0, 1.0), 1.0),
            ),
          ),
          onChangeEnd: onChangeEnd,
        ),
        PhotoValueSlider(
          label: 'Gamma',
          formatValue: (v) => math.pow(10, v).toStringAsFixed(2),
          value: gammaPosition,
          min: -1,
          max: 1,
          divisions: 200,
          sliderKey: const ValueKey('photo_levels_gamma'),
          onChanged: (v) => onChanged(
            level.copyWith(
              gamma: (math.pow(10, v) as double).clamp(
                PhotoLevel.minGamma,
                PhotoLevel.maxGamma,
              ),
            ),
          ),
          onChangeEnd: onChangeEnd,
        ),
      ],
    );
  }
}
