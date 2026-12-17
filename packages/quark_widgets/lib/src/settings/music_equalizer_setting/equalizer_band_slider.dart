import 'package:material_ui/material_ui.dart';

import '../../models/equalizer_settings.dart';
import '../../theme/quark_tokens.dart';

/// One upright slider of `MusicEqualizerSetting` (#4766): a band's gain in
/// dB, its value above and its [label] below.
///
/// [value] in, [onChanged] out, in whole dB from minus to plus
/// [EqualizerSettings.maxGainDb]. A null [onChanged] disables it.
class EqualizerBandSlider extends StatelessWidget {
  /// Creates the slider showing [value].
  const EqualizerBandSlider({
    required this.value,
    required this.label,
    required this.semanticsLabel,
    this.onChanged,
    super.key,
  });

  /// The gain in dB.
  final double value;

  /// The short name under the slider, such as `1k`.
  final String label;

  /// What a screen reader calls the slider, such as `1000 hertz`.
  final String semanticsLabel;

  /// Called with the gain in dB as the slider moves.
  final ValueChanged<double>? onChanged;

  /// [db] as `+3`, `0` or `-3`.
  static String formatDb(double db) {
    final whole = db.round();
    return whole > 0 ? '+$whole' : '$whole';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = QuarkTokens.of(context);
    final small = theme.textTheme.bodySmall?.copyWith(
      color: tokens.mutedForeground,
    );
    return Column(
      children: [
        FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(formatDb(value), style: small),
        ),
        SizedBox(
          height: 160,
          child: RotatedBox(
            quarterTurns: 3,
            child: SliderTheme(
              data: SliderTheme.of(context).copyWith(
                trackHeight: 4,
                thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 8),
                overlayShape: const RoundSliderOverlayShape(overlayRadius: 14),
              ),
              child: Semantics(
                label: semanticsLabel,
                child: Slider(
                  value: value,
                  min: -EqualizerSettings.maxGainDb,
                  max: EqualizerSettings.maxGainDb,
                  divisions: (EqualizerSettings.maxGainDb * 2).round(),
                  semanticFormatterCallback: (db) => '${formatDb(db)} decibels',
                  onChanged: onChanged,
                ),
              ),
            ),
          ),
        ),
        FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(label, style: small),
        ),
      ],
    );
  }
}
