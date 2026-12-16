import 'package:material_ui/material_ui.dart';

import '../layout/quark_section.dart';
import 'settings_row.dart';

/// The Settings section with the switch for **Calendar alerts** on this phone
/// (#4845): whether the phone itself alerts when a calendar reminder is due,
/// even with the app closed. Off cancels every alert this phone has waiting.
///
/// The value is the caller's, [enabled] in and [onChanged] out. A null
/// [onChanged] disables the switch. With [blocked], the phone does not let
/// the app show notifications, and the row says how to allow them.
///
/// Keys: `settings_calendar_alerts` on the switch row.
///
/// ```dart
/// CalendarAlertsSetting(
///   enabled: alerts.enabled,
///   blocked: alerts.isBlocked,
///   onChanged: alerts.setEnabled,
/// )
/// ```
class CalendarAlertsSetting extends StatelessWidget {
  /// Creates the section showing [enabled].
  const CalendarAlertsSetting({
    required this.enabled,
    this.blocked = false,
    this.onChanged,
    super.key,
  });

  /// Whether this phone alerts when a calendar reminder is due.
  final bool enabled;

  /// Whether the phone does not let the app show notifications, so no alert
  /// can show until they are allowed in the phone's own settings.
  final bool blocked;

  /// Called with the new value when the switch is flipped. Null disables it.
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    return QuarkSection(
      title: 'Calendar alerts',
      child: SettingsRow.toggle(
        key: const ValueKey('settings_calendar_alerts'),
        title: const Text('Alert me on this phone'),
        subtitle: Text(
          enabled && blocked
              ? "Your phone isn't letting Quark show alerts. To get them, "
                    "allow notifications for Quark in your phone's settings."
              : 'When a calendar reminder is due, this phone shows an alert, '
                    'even when the app is closed. Open the app now and then '
                    'so it hears about new events.',
        ),
        value: enabled,
        onChanged: onChanged,
      ),
    );
  }
}
