import 'package:material_ui/material_ui.dart';

import 'settings_row.dart';

/// The switch row for **Backup reminders** on this phone (#5572): whether the
/// phone says so when a week goes by without a phone backup.
///
/// The value is the caller's, [enabled] in and [onChanged] out. A null
/// [onChanged] disables the switch. Sits inside a `QuarkSection` beside the
/// phone's other alerts.
///
/// Keys: `settings_backup_reminder` on the switch row.
///
/// ```dart
/// BackupReminderSetting(
///   enabled: reminder.enabled,
///   onChanged: reminder.setEnabled,
/// )
/// ```
class BackupReminderSetting extends StatelessWidget {
  /// Creates the row showing [enabled].
  const BackupReminderSetting({
    required this.enabled,
    this.onChanged,
    super.key,
  });

  /// Whether this phone reminds its owner of a missed backup.
  final bool enabled;

  /// Called with the new value when the switch is flipped. Null disables it.
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) => SettingsRow.toggle(
    key: const ValueKey('settings_backup_reminder'),
    title: const Text('Backup reminders'),
    subtitle: const Text('After 7 days without a phone backup.'),
    value: enabled,
    onChanged: onChanged,
  );
}
