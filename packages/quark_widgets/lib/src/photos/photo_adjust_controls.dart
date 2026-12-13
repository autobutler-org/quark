import 'package:material_ui/material_ui.dart';

import '../models/photo_adjustments.dart';
import '../models/photo_color_bands.dart';
import '../models/photo_tone_channels.dart';
import '../theme/quark_tokens.dart';
import 'photo_adjust_controls/photo_adjust_slider.dart';
import 'photo_adjust_controls/photo_channel_choice.dart';
import 'photo_adjust_controls/photo_levels_panel.dart';
import 'photo_curve_editor.dart';
import 'photo_hsl_panel.dart';

/// The adjustment panels of the photo editor: highlights, shadows, whites,
/// blacks and local contrast under **Light**, vibrance and tint under
/// **Color**, each from -100 to 100 around 0 (#4204); and under **Levels**
/// and **Curves** (#4536), a channel picker (RGB, Red, Green, Blue) over
/// that channel's black point, white point and gamma, or its curve in a
/// [PhotoCurveEditor]; and under **Color by hue** (#4537), a
/// [PhotoHslPanel] of eight color bands; under **Detail** (#4538), clarity,
/// sharpening with its radius and threshold, and luminance and color noise
/// reduction; and under **Effects**, the vignette with its midpoint,
/// roundness and feather, and grain with its size. An amount with no
/// opposite (sharpening, threshold, noise, grain) runs from 0 to 100.
///
/// The adjustments are the caller's: [adjustments] in, [onChanged] out with
/// the whole new set as a slider or a curve moves. So is the channel each
/// panel shows: [channels] in, [onChannelChanged] out; and the band the
/// color panel shows: [hslBand] in, [onHslBandChanged] out. **Reset** sets
/// everything back through [onChanged], and shows only while something is
/// set. The widget lays out its rows in a column and does not scroll; the
/// caller puts it in a scroll view when the room is short.
///
/// Key prefixes: `photo_adjust_slider_<jsonKey>` on each slider (for example
/// `photo_adjust_slider_shadows`), `photo_adjust_group_<group>` on each
/// heading, `photo_adjust_reset`, `photo_adjust_channel_<group>_<channel>`
/// on each channel (for example `photo_adjust_channel_levels_red`),
/// `photo_levels_black`, `photo_levels_white` and `photo_levels_gamma`, and
/// the [PhotoCurveEditor]'s `photo_curve_editor` and `photo_curve_point_<i>`,
/// and the [PhotoHslPanel]'s `photo_hsl_band_<band>`, `photo_hsl_band_label`,
/// `photo_hsl_hue`, `photo_hsl_saturation` and `photo_hsl_luminance`.
///
/// ```dart
/// PhotoAdjustControls(
///   adjustments: controller.adjustments,
///   onChanged: controller.setAdjustments,
///   channels: controller.channels,
///   onChannelChanged: controller.setChannel,
///   hslBand: controller.hslBand,
///   onHslBandChanged: controller.setHslBand,
/// );
/// ```
class PhotoAdjustControls extends StatelessWidget {
  /// Creates the sliders at [adjustments].
  const PhotoAdjustControls({
    required this.adjustments,
    required this.onChanged,
    this.onChangeEnd,
    this.channels = const {},
    this.onChannelChanged,
    this.hslBand = PhotoColorBand.red,
    this.onHslBandChanged,
    super.key,
  });

  /// The value of every slider.
  final PhotoAdjustments adjustments;

  /// Called with the adjustments after a slider moves or Reset.
  final ValueChanged<PhotoAdjustments> onChanged;

  /// Called as a slider is let go, which closes one drag into one step of
  /// the editor's history. Null when the caller does not care.
  final VoidCallback? onChangeEnd;

  /// The channel the levels and the curves panels show, by group; RGB for a
  /// group missing.
  final Map<PhotoAdjustmentGroup, PhotoChannel> channels;

  /// Called with a panel and the channel picked in it. Null leaves the
  /// panels on [channels].
  final void Function(PhotoAdjustmentGroup group, PhotoChannel channel)?
  onChannelChanged;

  /// The band the color panel shows.
  final PhotoColorBand hslBand;

  /// Called with the band picked in the color panel. Null leaves the panel
  /// on [hslBand].
  final ValueChanged<PhotoColorBand>? onHslBandChanged;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final heading = Theme.of(context).textTheme.titleSmall;
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: tokens.spacingMd),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final group in PhotoAdjustmentGroup.values) ...[
            Padding(
              padding: EdgeInsets.only(top: tokens.spacingSm),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      group.label,
                      key: ValueKey('photo_adjust_group_${group.name}'),
                      style: heading,
                    ),
                  ),
                  if (group == PhotoAdjustmentGroup.values.first &&
                      !adjustments.isIdentity)
                    TextButton(
                      key: const ValueKey('photo_adjust_reset'),
                      onPressed: () => onChanged(const PhotoAdjustments()),
                      child: const Text('Reset'),
                    ),
                ],
              ),
            ),
            for (final adjustment in PhotoAdjustment.values)
              if (adjustment.group == group)
                PhotoAdjustSlider(
                  adjustment: adjustment,
                  value: adjustments[adjustment],
                  onChanged: (value) =>
                      onChanged(adjustments.withValue(adjustment, value)),
                  onChangeEnd: onChangeEnd,
                ),
            if (group == PhotoAdjustmentGroup.levels ||
                group == PhotoAdjustmentGroup.curves) ...[
              Padding(
                padding: EdgeInsets.symmetric(vertical: tokens.spacingSm),
                child: PhotoChannelChoice(
                  group: group,
                  channel: _channel(group),
                  onChanged: (channel) =>
                      onChannelChanged?.call(group, channel),
                ),
              ),
              if (group == PhotoAdjustmentGroup.levels)
                PhotoLevelsPanel(
                  level: adjustments.level(_channel(group)),
                  onChanged: (level) =>
                      onChanged(adjustments.withLevel(_channel(group), level)),
                  onChangeEnd: onChangeEnd,
                )
              else
                PhotoCurveEditor(
                  curve: adjustments.curve(_channel(group)),
                  onChanged: (curve) =>
                      onChanged(adjustments.withCurve(_channel(group), curve)),
                  onChangeEnd: onChangeEnd,
                ),
            ],
            if (group == PhotoAdjustmentGroup.hsl)
              PhotoHslPanel(
                values: {
                  for (final band in PhotoColorBand.values)
                    band: adjustments.hsl(band),
                },
                band: hslBand,
                onBandChanged: (band) => onHslBandChanged?.call(band),
                onChanged: (band, hsl) =>
                    onChanged(adjustments.withHsl(band, hsl)),
                onChangeEnd: onChangeEnd,
              ),
          ],
        ],
      ),
    );
  }

  PhotoChannel _channel(PhotoAdjustmentGroup group) =>
      channels[group] ?? PhotoChannel.rgb;
}
