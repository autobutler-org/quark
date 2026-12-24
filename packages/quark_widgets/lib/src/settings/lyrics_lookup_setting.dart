import 'package:material_ui/material_ui.dart';

import '../layout/quark_section.dart';
import 'settings_row.dart';

/// The Settings section with the household's switch for looking up lyrics
/// online. It says, in plain words, what is sent and to whom: [service] is
/// the lyrics service's name and [host] its address.
///
/// The value is the caller's, [enabled] in and [onChanged] out. A null
/// [onChanged] disables the switch, as while the value is loading.
///
/// Keys: `settings_lyrics_lookup` on the switch row.
///
/// ```dart
/// LyricsLookupSetting(
///   enabled: lookup.enabled,
///   service: 'LRCLIB',
///   host: 'lrclib.net',
///   onChanged: lookup.setEnabled,
/// )
/// ```
class LyricsLookupSetting extends StatelessWidget {
  /// Creates the section showing [enabled].
  const LyricsLookupSetting({
    required this.enabled,
    required this.service,
    required this.host,
    this.onChanged,
    super.key,
  });

  /// Whether people may look lyrics up online.
  final bool enabled;

  /// The lyrics service's name, such as `LRCLIB`.
  final String service;

  /// The lyrics service's address, such as `lrclib.net`.
  final String host;

  /// Called with the new value when the switch is flipped. Null disables it.
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    return QuarkSection(
      title: 'Online lyrics',
      child: SettingsRow.toggle(
        key: const ValueKey('settings_lyrics_lookup'),
        title: const Text('Look up lyrics online'),
        subtitle: Text(
          'Off unless you turn it on. When someone asks for the lyrics of a '
          'song that has none, Quark will send the song title, artist, album, '
          'and length to $service ($host). Nothing else is sent, and nothing '
          'is sent until they ask.',
        ),
        value: enabled,
        onChanged: onChanged,
      ),
    );
  }
}
