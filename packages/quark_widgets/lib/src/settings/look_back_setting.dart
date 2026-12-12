import 'package:material_ui/material_ui.dart';

import '../layout/quark_section.dart';
import 'settings_row.dart';

/// The Settings section with the switch for **Looking back** in Photos: the
/// row of photos taken on this day, and in this week, in earlier years. Off
/// removes the row from Photos completely.
///
/// The value is the caller's, [enabled] in and [onChanged] out. A null
/// [onChanged] disables the switch, as while the value is loading.
///
/// Keys: `settings_look_back` on the switch row.
///
/// ```dart
/// LookBackSetting(enabled: lookBack.enabled, onChanged: lookBack.setEnabled)
/// ```
class LookBackSetting extends StatelessWidget {
  /// Creates the section showing [enabled].
  const LookBackSetting({required this.enabled, this.onChanged, super.key});

  /// Whether Photos shows the look-back.
  final bool enabled;

  /// Called with the new value when the switch is flipped. Null disables it.
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    return QuarkSection(
      title: 'Looking back',
      child: SettingsRow.toggle(
        key: const ValueKey('settings_look_back'),
        title: const Text('Show photos from this day in earlier years'),
        subtitle: const Text(
          'A row at the top of Photos with photos taken on this day and '
          'this week in past years, picked by the date they were taken and '
          'nothing else. Archived and private photos never appear.',
        ),
        value: enabled,
        onChanged: onChanged,
        flush: true,
      ),
    );
  }
}
