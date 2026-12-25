import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:quark/controllers/calendar_alerts_controller.dart';
import 'package:quark/controllers/followed_calendars_controller.dart'
    show LoadMySettingsFn, UpdateMySettingsFn;
import 'package:quark/controllers/morning_summary_controller.dart';
import 'package:quark/controllers/notifications_controller.dart';
import 'package:quark/models/new_event_reminders.dart';
import 'package:quark/services/settings_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';

/// The account's calendar reminder choices, kept in its own settings so every
/// device the account signs in on agrees: the reminder a new event starts
/// with (#4850), and whether the account is reminded of everyone's events
/// rather than only the ones that are for it (#4857).
///
/// Calendar reads [value] to fill in a new event's form, and [remindEveryone]
/// for its reminder bar; Settings shows both and saves a pick with
/// [setTimed], [setAllDay] and [setRemindEveryone]. Until [load] answers,
/// and when it fails, [value] is [NewEventReminders.defaults] and
/// [remindEveryone] is off.
class NewEventRemindersController extends ChangeNotifier with SafeNotifier {
  /// Creates the controller. A test passes fakes for the service calls.
  NewEventRemindersController({
    this.loadMySettings = SettingsService.getMySettings,
    this.updateMySettings = SettingsService.updateMySettings,
    VoidCallback? onRemindEveryoneChanged,
  }) : _onRemindEveryoneChanged =
           onRemindEveryoneChanged ?? _defaultOnRemindEveryoneChanged;

  final LoadMySettingsFn loadMySettings;
  final UpdateMySettingsFn updateMySettings;
  final VoidCallback _onRemindEveryoneChanged;

  static void _defaultOnRemindEveryoneChanged() {
    unawaited(CalendarAlertsController.instance.sync());
    if (MorningSummaryController.instance.isStarted) {
      MorningSummaryController.instance.replan();
    }
    if (NotificationsController.instance.isSignedIn) {
      unawaited(NotificationsController.instance.load());
    }
  }

  /// The key in the account's settings of [remindEveryone].
  static const String remindEveryoneKey = 'calendarRemindEveryone';

  /// Whether [settings], the account's settings as the Quark sends them, ask
  /// to be reminded of everyone's events. Off unless they say so.
  static bool remindsEveryoneIn(Map<String, dynamic> settings) =>
      settings[remindEveryoneKey] == true;

  NewEventReminders _value = NewEventReminders.defaults;
  bool _remindEveryone = false;
  bool _hasLoaded = false;
  bool _isSaving = false;
  String? _error;

  /// The account's choice, or the defaults until it is known.
  NewEventReminders get value => _value;

  /// Whether the account is reminded of every event, not only of the ones
  /// that are for it. Off until [load] reads otherwise.
  bool get remindEveryone => _remindEveryone;

  /// Whether [load] has read the account's choice, so Settings can keep its
  /// dropdowns off until it knows.
  bool get hasLoaded => _hasLoaded;

  /// Whether a pick is saving.
  bool get isSaving => _isSaving;

  /// The last failure, worded for the user, or null.
  String? get error => _error;

  /// Reads the account's choice.
  Future<void> load() async {
    try {
      final settings = await loadMySettings();
      _value = NewEventReminders.fromSettings(settings);
      _remindEveryone = remindsEveryoneIn(settings);
      _hasLoaded = true;
      _error = null;
    } catch (e) {
      _error = Errors.message(e, 'load your settings');
    }
    notifyListeners();
  }

  /// Saves [minutes] as a new timed event's reminder, null for none.
  Future<void> setTimed(int? minutes) =>
      _saveReminders(NewEventReminders(timed: minutes, allDay: _value.allDay));

  /// Saves [minutes] as a new all-day event's reminder, null for none.
  Future<void> setAllDay(int? minutes) =>
      _saveReminders(NewEventReminders(timed: _value.timed, allDay: minutes));

  /// Saves whether the account is reminded of everyone's events. Off is
  /// left out of the settings, as for an account that never chose.
  Future<void> setRemindEveryone(bool on) => _save(
    show: () => _remindEveryone = on,
    write: (settings) {
      if (on) {
        settings[remindEveryoneKey] = true;
      } else {
        settings.remove(remindEveryoneKey);
      }
    },
    onSaved: _onRemindEveryoneChanged,
  );

  Future<void> _saveReminders(NewEventReminders next) => _save(
    show: () => _value = next,
    write: (settings) =>
        settings[NewEventReminders.settingsKey] = next.toJson(),
  );

  /// Shows a choice at once through [show] and saves it, [write] putting it
  /// into the account's settings; a failed save puts the choices back and
  /// sets [error].
  Future<void> _save({
    required void Function() show,
    required void Function(Map<String, dynamic> settings) write,
    VoidCallback? onSaved,
  }) async {
    final (value, remindEveryone) = (_value, _remindEveryone);
    show();
    _isSaving = true;
    notifyListeners();
    var saved = false;
    try {
      await updateMySettings((current) {
        final settings = {...current};
        write(settings);
        return settings;
      });
      _error = null;
      saved = true;
    } catch (e) {
      _value = value;
      _remindEveryone = remindEveryone;
      _error = Errors.message(e, 'save your settings');
    }
    _isSaving = false;
    notifyListeners();
    if (saved) onSaved?.call();
  }
}
