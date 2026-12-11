import 'package:material_ui/material_ui.dart';

import '../models/photo_color_bands.dart';
import '../theme/quark_tokens.dart';
import 'photo_adjust_controls/photo_value_slider.dart';
import 'photo_hsl_panel/photo_band_swatch.dart';

/// The hue, saturation and luminance of one color band (#4537): a picker of
/// the eight [PhotoColorBand]s as swatches of their hue, the picked one
/// ringed and named beneath, over its **Hue**, **Saturation** and
/// **Luminance** sliders, each from -100 to 100 around 0. A swatch whose
/// band is set carries a dot, so a change to a band not shown is not lost
/// from sight.
///
/// Everything is the caller's: [values] and [band] in; [onBandChanged] out
/// with a swatch tapped, and [onChanged] out with the band and its whole new
/// shift as a slider moves.
///
/// Keys: `photo_hsl_band_<jsonKey>` on each swatch (for example
/// `photo_hsl_band_blue`), `photo_hsl_band_label` on the picked band's name,
/// and `photo_hsl_hue`, `photo_hsl_saturation` and `photo_hsl_luminance` on
/// the sliders.
///
/// ```dart
/// PhotoHslPanel(
///   values: {for (final b in PhotoColorBand.values) b: adjustments.hsl(b)},
///   band: controller.hslBand,
///   onBandChanged: controller.setHslBand,
///   onChanged: (band, hsl) =>
///       controller.setAdjustments(adjustments.withHsl(band, hsl)),
/// );
/// ```
class PhotoHslPanel extends StatelessWidget {
  /// Creates the panel showing [band].
  const PhotoHslPanel({
    required this.values,
    required this.band,
    required this.onBandChanged,
    required this.onChanged,
    this.onChangeEnd,
    super.key,
  });

  /// Each band's shift; a band missing changes nothing.
  final Map<PhotoColorBand, PhotoHsl> values;

  /// The band the sliders show.
  final PhotoColorBand band;

  /// Called with the band whose swatch was tapped.
  final ValueChanged<PhotoColorBand> onBandChanged;

  /// Called with [band] and its whole new shift as a slider moves.
  final void Function(PhotoColorBand band, PhotoHsl hsl) onChanged;

  /// Called as a slider is let go. Null when the caller does not care.
  final VoidCallback? onChangeEnd;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final shift = values[band] ?? const PhotoHsl();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          children: [
            for (final b in PhotoColorBand.values)
              PhotoBandSwatch(
                band: b,
                selected: b == band,
                isSet: !(values[b]?.isIdentity ?? true),
                onTap: () => onBandChanged(b),
              ),
          ],
        ),
        Padding(
          padding: EdgeInsets.symmetric(vertical: tokens.spacingXs),
          child: Text(
            band.label,
            key: const ValueKey('photo_hsl_band_label'),
            style: Theme.of(context).textTheme.labelLarge,
          ),
        ),
        for (final (key, label, value, update) in [
          ('hue', 'Hue', shift.hue, (double v) => shift.copyWith(hue: v)),
          (
            'saturation',
            'Saturation',
            shift.saturation,
            (double v) => shift.copyWith(saturation: v),
          ),
          (
            'luminance',
            'Luminance',
            shift.luminance,
            (double v) => shift.copyWith(luminance: v),
          ),
        ])
          PhotoValueSlider(
            label: label,
            valueText: _signed(value),
            value: value,
            min: -1,
            max: 1,
            divisions: 200,
            sliderKey: ValueKey('photo_hsl_$key'),
            onChanged: (v) => onChanged(band, update(v)),
            onChangeEnd: onChangeEnd,
          ),
      ],
    );
  }

  /// A value as it reads beside its slider: "+30", "-5".
  static String _signed(double value) {
    final shown = (value * 100).round();
    return shown > 0 ? '+$shown' : '$shown';
  }
}
