import 'package:material_ui/material_ui.dart';

import '../layout/quark_section.dart';
import '../models/equalizer_preset.dart';
import '../models/equalizer_settings.dart';
import '../theme/quark_tokens.dart';
import 'music_equalizer_setting/equalizer_band_slider.dart';
import 'settings_row.dart';

/// The Settings section for the music equalizer (#4766): a switch to use
/// it, ready-made [EqualizerPreset]s, ten upright sliders from bass on the
/// left to treble on the right, an overall level, and a button putting
/// everything back to normal.
///
/// The caller owns the value: [settings] in, [onChanged] out with the whole
/// new [EqualizerSettings] on every change, including the reset. A null
/// [onChanged] disables the controls. Off, only the switch shows.
///
/// A note under the sliders says when the music plays quieter than the
/// overall level chosen, to make room for a boost. The help text at the
/// bottom says how loud peaks are handled: with [hasLimiter], a limiter
/// catches what is left; without one, it says plainly that this device has
/// no limiter yet. Nothing in it animates beyond the sliders themselves.
///
/// Keys: `settings_music_eq` on the switch, `settings_music_eq_preset_<name>`
/// on each preset (`flat`, `moreBass`, ...), `settings_music_eq_band_<i>` on
/// band `i` from 0 (31 Hz) to 9 (16 kHz), `settings_music_eq_preamp` on the
/// overall level, `settings_music_eq_headroom` on the quieter-playback note,
/// `settings_music_eq_reset` on the reset button and `settings_music_eq_help`
/// on the help text.
///
/// ```dart
/// MusicEqualizerSetting(
///   settings: settings.musicEqualizer.value,
///   hasLimiter: kIsWeb,
///   onChanged: settings.setMusicEqualizer,
/// )
/// ```
class MusicEqualizerSetting extends StatelessWidget {
  /// Creates the section showing [settings].
  const MusicEqualizerSetting({
    required this.settings,
    this.hasLimiter = false,
    this.onChanged,
    super.key,
  });

  /// The equalizer as it is set now.
  final EqualizerSettings settings;

  /// Whether this device's player has a limiter after the equalizer.
  final bool hasLimiter;

  /// Called with the whole new settings after any change. Null disables
  /// every control.
  final ValueChanged<EqualizerSettings>? onChanged;

  /// A band's center as it reads under its slider: `31`, `1k`, `16k`.
  static String bandLabel(int hz) => hz >= 1000 ? '${hz ~/ 1000}k' : '$hz';

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = QuarkTokens.of(context);
    final muted = theme.textTheme.bodySmall?.copyWith(
      color: tokens.mutedForeground,
    );
    final onChanged = this.onChanged;
    final preset = EqualizerPreset.matching(settings);
    final headroom = settings.headroomDb.round();
    return QuarkSection(
      title: 'Equalizer',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SettingsRow.toggle(
            key: const ValueKey('settings_music_eq'),
            title: const Text('Use the equalizer'),
            subtitle: const Text(
              'Turn the bass, the middle and the treble of your music up or '
              'down on this device. Off, music plays as it was made.',
            ),
            value: settings.enabled,
            onChanged: onChanged == null
                ? null
                : (on) => onChanged(settings.copyWith(enabled: on)),
          ),
          if (settings.enabled) ...[
            SizedBox(height: tokens.spacingSm),
            Wrap(
              spacing: tokens.spacingSm,
              runSpacing: tokens.spacingSm,
              children: [
                for (final p in EqualizerPreset.values)
                  ChoiceChip(
                    key: ValueKey('settings_music_eq_preset_${p.name}'),
                    label: Text(p.label),
                    selected: p == preset,
                    onSelected: onChanged == null
                        ? null
                        : (_) =>
                              onChanged(settings.copyWith(gainsDb: p.gainsDb)),
                  ),
              ],
            ),
            SizedBox(height: tokens.spacingMd),
            Row(
              children: [
                for (final (i, hz) in EqualizerSettings.bandHz.indexed)
                  Expanded(
                    child: EqualizerBandSlider(
                      key: ValueKey('settings_music_eq_band_$i'),
                      value: settings.gainsDb[i],
                      label: bandLabel(hz),
                      semanticsLabel: '$hz hertz',
                      onChanged: onChanged == null
                          ? null
                          : (db) => onChanged(settings.withBand(i, db)),
                    ),
                  ),
              ],
            ),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text('Bass', style: muted),
                Text('Treble', style: muted),
              ],
            ),
            SizedBox(height: tokens.spacingMd),
            Text(
              'Overall level: '
              '${EqualizerBandSlider.formatDb(settings.preampDb)} dB',
              style: theme.textTheme.bodyMedium,
            ),
            Slider(
              key: const ValueKey('settings_music_eq_preamp'),
              value: settings.preampDb,
              min: -EqualizerSettings.maxGainDb,
              max: EqualizerSettings.maxGainDb,
              divisions: (EqualizerSettings.maxGainDb * 2).round(),
              semanticFormatterCallback: (db) =>
                  'Overall level ${EqualizerBandSlider.formatDb(db)} decibels',
              onChanged: onChanged == null
                  ? null
                  : (db) => onChanged(settings.copyWith(preampDb: db)),
            ),
            if (headroom > 0)
              Text(
                'Playing $headroom dB quieter than this, so the boosted '
                'sounds have room and do not crackle.',
                key: const ValueKey('settings_music_eq_headroom'),
                style: muted,
              ),
            SizedBox(height: tokens.spacingSm),
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: OutlinedButton(
                key: const ValueKey('settings_music_eq_reset'),
                onPressed: onChanged == null || settings.isFlat
                    ? null
                    : () => onChanged(EqualizerSettings(enabled: true)),
                child: const Text('Reset to normal'),
              ),
            ),
            SizedBox(height: tokens.spacingSm),
            Text(
              hasLimiter
                  ? 'Turning a sound up can make the loudest moments crackle. '
                        'To stop that, music plays quieter by as much as your '
                        'biggest boost, and a limiter softens any peak that '
                        'is still too loud.'
                  : 'Turning a sound up can make the loudest moments crackle. '
                        'To stop that, music plays quieter by as much as your '
                        'biggest boost. This device has no limiter yet to '
                        'soften the loudest peaks, so if you hear crackling, '
                        'turn the boost down a little.',
              key: const ValueKey('settings_music_eq_help'),
              style: muted,
            ),
          ],
        ],
      ),
    );
  }
}
