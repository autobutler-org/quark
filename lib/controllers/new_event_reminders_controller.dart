import 'package:flutter/foundation.dart';
import 'package:quark/controllers/followed_calendars_controller.dart'
    show LoadMySettingsFn, UpdateMySettingsFn;
import 'package:quark/models/new_event_reminders.dart';
import 'package:quark/services/settings_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';

/// The reminder a new calendar event starts with (#4850), kept in the
/// account's own settings so every device the account signs in on agrees.
///
/// Calendar reads [value] to fill in a new event's form; Settings shows it
/// and saves a pick with [setTimed] and [setAllDay]. Until [load] answers,
/// and when it fails, [value] is [NewEventReminders.defaults].
class NewEventRemindersController extends ChangeNotifier with SafeNotifier {
  /// Creates the controller. A test passes fakes for the service calls.
  NewEventRemindersController({
    this.loadMySettings = SettingsService.getMySettings,
    this.updateMySettings = SettingsService.updateMySettings,
  });

  final LoadMySettingsFn loadMySettings;
  final UpdateMySettingsFn updateMySettings;

  NewEventReminders _value = NewEventReminders.defaults;
  bool _hasLoaded = false;
  bool _isSaving = false;
  String? _error;

  /// The account's choice, or the defaults until it is known.
  NewEventReminders get value => _value;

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
      _value = NewEventReminders.fromSettings(await loadMySettings());
      _hasLoaded = true;
      _error = null;
    } catch (e) {
      _error = Errors.message(e, 'load your settings');
    }
    notifyListeners();
  }

  /// Saves [minutes] as a new timed event's reminder, null for none.
  Future<void> setTimed(int? minutes) =>
      _save(NewEventReminders(timed: minutes, allDay: _value.allDay));

  /// Saves [minutes] as a new all-day event's reminder, null for none.
  Future<void> setAllDay(int? minutes) =>
      _save(NewEventReminders(timed: _value.timed, allDay: minutes));

  /// Shows [next] at once and saves it; a failed save puts the choice back
  /// and sets [error].
  Future<void> _save(NewEventReminders next) async {
    final before = _value;
    _value = next;
    _isSaving = true;
    notifyListeners();
    try {
      await updateMySettings(
        (current) => {...current, NewEventReminders.settingsKey: next.toJson()},
      );
      _error = null;
    } catch (e) {
      _value = before;
      _error = Errors.message(e, 'save your settings');
    }
    _isSaving = false;
    notifyListeners();
  }
}
