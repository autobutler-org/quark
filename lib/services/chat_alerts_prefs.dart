import 'package:shared_preferences/shared_preferences.dart';

/// Where chat alerts keep whether the app has asked about them on this phone
/// (#2427). On the phone, since each phone has its own permission; which
/// channels are muted and Do Not Disturb belong to the account.
abstract final class ChatAlertsPrefs {
  static const _askedKey = 'chatAlerts.asked';

  /// Whether the app has asked; false until [setAsked].
  static Future<bool> asked() async =>
      (await SharedPreferences.getInstance()).getBool(_askedKey) ?? false;

  /// Remembers that the app has asked.
  static Future<void> setAsked() async =>
      (await SharedPreferences.getInstance()).setBool(_askedKey, true);
}
