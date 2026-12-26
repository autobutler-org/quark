import 'package:shared_preferences/shared_preferences.dart';

/// Whether this phone reminds its owner when a week goes by without a phone
/// backup (#5572). Kept on the phone, since the reminder is an alert this
/// phone shows, not something the account carries.
abstract final class BackupReminderPrefs {
  static const _enabledKey = 'backupReminder.enabled';

  /// Whether the reminder is on: yes until it is turned off.
  static Future<bool> load() async =>
      (await SharedPreferences.getInstance()).getBool(_enabledKey) ?? true;

  /// Stores [enabled].
  static Future<void> save(bool enabled) async =>
      (await SharedPreferences.getInstance()).setBool(_enabledKey, enabled);
}
