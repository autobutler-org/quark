import 'package:shared_preferences/shared_preferences.dart';

/// What calendar alerts keep on this phone (#4845): whether they are on,
/// whether the app has asked the phone for permission, and the ids of the
/// alerts it scheduled, so the next sync can cancel those no longer wanted.
typedef CalendarAlertsState = ({bool enabled, bool asked, List<int> ids});

/// Where calendar alerts keep their state: on the phone, since the alerts are
/// this phone's own, not something the account carries.
abstract final class CalendarAlertsPrefs {
  static const _enabledKey = 'calendarAlerts.enabled';
  static const _askedKey = 'calendarAlerts.asked';
  static const _idsKey = 'calendarAlerts.ids';

  /// Nothing stored yet: on, never asked, nothing scheduled.
  static const CalendarAlertsState initial = (
    enabled: true,
    asked: false,
    ids: <int>[],
  );

  /// The stored state, [initial] where nothing is stored.
  static Future<CalendarAlertsState> load() async {
    final prefs = await SharedPreferences.getInstance();
    return (
      enabled: prefs.getBool(_enabledKey) ?? initial.enabled,
      asked: prefs.getBool(_askedKey) ?? initial.asked,
      ids: [
        for (final id in prefs.getStringList(_idsKey) ?? const <String>[])
          ?int.tryParse(id),
      ],
    );
  }

  /// Stores [state].
  static Future<void> save(CalendarAlertsState state) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_enabledKey, state.enabled);
    await prefs.setBool(_askedKey, state.asked);
    await prefs.setStringList(_idsKey, [for (final id in state.ids) '$id']);
  }
}
