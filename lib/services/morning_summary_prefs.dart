import 'package:shared_preferences/shared_preferences.dart';

/// The morning summary's settings on this phone (#4852): whether it is on,
/// and the time of day it comes, in minutes past midnight.
typedef MorningSummarySettings = ({bool enabled, int minuteOfDay});

/// Where the morning summary keeps its settings: on the phone, since the
/// summary is an alert this phone shows, not something the account carries.
abstract final class MorningSummaryPrefs {
  static const _enabledKey = 'morningSummary.enabled';
  static const _minuteKey = 'morningSummary.minuteOfDay';

  /// The time it comes until a person picks another: 7:30 AM.
  static const int defaultMinuteOfDay = 7 * 60 + 30;

  /// The stored settings: off at [defaultMinuteOfDay] when none are stored.
  static Future<MorningSummarySettings> load() async {
    final prefs = await SharedPreferences.getInstance();
    return (
      enabled: prefs.getBool(_enabledKey) ?? false,
      minuteOfDay: prefs.getInt(_minuteKey) ?? defaultMinuteOfDay,
    );
  }

  /// Stores [settings].
  static Future<void> save(MorningSummarySettings settings) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_enabledKey, settings.enabled);
    await prefs.setInt(_minuteKey, settings.minuteOfDay);
  }
}
