import 'package:material_ui/material_ui.dart';

import '../layout/quark_section.dart';
import '../models/replay_gain_mode.dart';
import '../theme/quark_tokens.dart';

/// The Settings section choosing how music evens out loudness between
/// songs (#4765): **Off**, **Each song**, **Each album** or **Automatic**,
/// each with a line saying what it does. A note under the choices says
/// plainly that leveling only turns loud songs down, never quiet ones up, and
/// that songs without ReplayGain tags play as they are.
///
/// The caller owns the value: [mode] in, [onChanged] out. A null [onChanged]
/// disables the choices.
///
/// Keys: `settings_replay_gain_<mode>` on each option, `off`, `track`,
/// `album` or `auto`.
///
/// ```dart
/// ReplayGainSetting(
///   mode: settings.replayGainMode.value,
///   onChanged: settings.setReplayGainMode,
/// )
/// ```
class ReplayGainSetting extends StatelessWidget {
  /// Creates the section showing [mode].
  const ReplayGainSetting({required this.mode, this.onChanged, super.key});

  /// How music is leveled now.
  final ReplayGainMode mode;

  /// Called with the mode the user picked. Null disables the choices.
  final ValueChanged<ReplayGainMode>? onChanged;

  static const _options = [
    (ReplayGainMode.off, 'Off', 'Every song plays at the volume it was made.'),
    (
      ReplayGainMode.track,
      'Each song',
      'Songs play at about the same loudness, whichever album they are from.',
    ),
    (
      ReplayGainMode.album,
      'Each album',
      'Albums play at about the same loudness, and quiet songs on an album '
          'stay quieter than loud ones.',
    ),
    (
      ReplayGainMode.auto,
      'Automatic',
      'Each album while you play one in order, each song when you shuffle '
          'or mix albums.',
    ),
  ];

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = QuarkTokens.of(context);
    final titleStyle = theme.textTheme.bodyMedium?.copyWith(
      fontWeight: FontWeight.w500,
    );
    final subtitleStyle = theme.textTheme.bodySmall?.copyWith(
      color: tokens.mutedForeground,
    );
    final onChanged = this.onChanged;
    return QuarkSection(
      title: 'Music volume leveling',
      child: RadioGroup<ReplayGainMode>(
        groupValue: mode,
        onChanged: (picked) {
          if (picked != null) onChanged?.call(picked);
        },
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final (value, title, subtitle) in _options) ...[
              if (value != _options.first.$1) const Divider(height: 1),
              RadioListTile<ReplayGainMode>(
                key: ValueKey('settings_replay_gain_${value.name}'),
                contentPadding: EdgeInsets.zero,
                minTileHeight: kMinInteractiveDimension,
                minVerticalPadding: tokens.spacingSm,
                horizontalTitleGap: tokens.spacingSm,
                enabled: onChanged != null,
                title: Text(title, style: titleStyle),
                subtitle: Text(subtitle, style: subtitleStyle),
                value: value,
              ),
            ],
            Padding(
              padding: EdgeInsets.only(top: tokens.spacingSm),
              child: Text(
                'Leveling uses the ReplayGain values saved in your music '
                'files. It can only turn loud songs down, never quiet songs '
                'up, and songs without these values play as they are.',
                style: subtitleStyle,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
