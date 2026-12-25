import 'package:shared_preferences/shared_preferences.dart';

/// Persists whether the app has asked the phone's OS for notification
/// permission (#5469). Shared by calendar alerts, morning summary, and chat
/// alerts since iOS and Android grant notification permission once per app.
abstract final class LocalAlertsPermissionPrefs {
  static const _askedKey = 'localAlerts.askedOs';
  static const _legacyCalendarAskedKey = 'calendarAlerts.asked';

  /// Whether the OS permission prompt has already been shown on this device.
  /// Migrates from the legacy calendar alerts flag so existing installs keep
  /// their blocked state without re-prompting.
  static Future<bool> asked() async {
    final prefs = await SharedPreferences.getInstance();
    return (prefs.getBool(_askedKey) ?? false) ||
        (prefs.getBool(_legacyCalendarAskedKey) ?? false);
  }

  /// Remembers that the OS permission prompt was shown on this device.
  static Future<void> setAsked() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_askedKey, true);
  }
}
