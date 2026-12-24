import 'dart:async';
import 'dart:ui' show Locale, PlatformDispatcher;

import 'package:flutter/foundation.dart';
import 'package:quark/models/calendar_holiday.dart';
import 'package:quark/services/calendar_service.dart';
import 'package:quark/services/settings_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Injectable loader for `GET /api/v0/calendar/holidays/catalog`.
typedef LoadHolidayCatalogFn = Future<CalendarHolidayCatalog> Function();

/// Injectable loader for `GET /api/v0/settings/calendar-holidays`.
typedef LoadCalendarHolidaysSettingsFn =
    Future<CalendarHolidaySettings> Function();

/// Injectable saver for `PUT /api/v0/settings/calendar-holidays`.
typedef SaveCalendarHolidaysSettingsFn =
    Future<CalendarHolidaySettings> Function(CalendarHolidaySettings settings);

/// Injectable reader for `/api/v0/settings/me`.
typedef LoadMyHolidaySettingsFn = Future<Map<String, dynamic>> Function();

/// Injectable updater for `/api/v0/settings/me`.
typedef UpdateMyHolidaySettingsFn =
    Future<Map<String, dynamic>> Function(
      Map<String, dynamic> Function(Map<String, dynamic> current) change,
    );

/// State behind household public holiday settings and each account's personal
/// **Show holidays** toggle (#4887).
///
/// Admins choose up to [maxCountries] countries (each with an optional state,
/// province, or region) stored in the Quark's `calendar.holidays` setting.
/// Every signed-in account can hide or show holidays for themselves across all
/// their devices via `hideHolidays` in `/settings/me`, updating the calendar
/// immediately and rolling back if the save fails.
class CalendarHolidaysController extends ChangeNotifier with SafeNotifier {
  /// Creates a controller with injectable service calls for testing.
  CalendarHolidaysController({
    this.loadCatalog = CalendarService.holidayCatalog,
    this.loadSettings = SettingsService.getCalendarHolidays,
    this.saveSettings = SettingsService.setCalendarHolidays,
    this.loadMySettings = SettingsService.getMySettings,
    this.updateMySettings = SettingsService.updateMySettings,
    DateTime Function()? clock,
    Locale Function()? deviceLocale,
  }) : _clock = clock ?? DateTime.now,
       _deviceLocale = deviceLocale ?? _defaultDeviceLocale;

  /// Maximum countries a household can enable at once.
  static const int maxCountries = 5;

  static const String _hideHolidaysKey = 'hideHolidays';

  final LoadHolidayCatalogFn loadCatalog;
  final LoadCalendarHolidaysSettingsFn loadSettings;
  final SaveCalendarHolidaysSettingsFn saveSettings;
  final LoadMyHolidaySettingsFn loadMySettings;
  final UpdateMyHolidaySettingsFn updateMySettings;
  final DateTime Function() _clock;
  final Locale Function() _deviceLocale;

  /// Called after household holiday countries/regions change so the owning
  /// calendar reloads its visible holiday layer.
  Future<void> Function()? onHolidaysChanged;

  static Locale _defaultDeviceLocale() => PlatformDispatcher.instance.locale;

  CalendarHolidayCatalog? _catalog;
  CalendarHolidaySettings _settings = const CalendarHolidaySettings();
  bool _hideHolidays = false;
  bool _isLoading = false;
  bool _isSaving = false;
  bool _isAvailable = true;
  Object? _error;

  /// The embedded holiday catalog, or null until loaded.
  CalendarHolidayCatalog? get catalog => _catalog;

  /// Supported country options from [catalog].
  List<CalendarHolidayCountryOption> get catalogCountries =>
      _catalog?.countries ?? const [];

  /// Supported standalone religious and cultural calendars from [catalog].
  List<CalendarHolidayCalendarOption> get catalogCalendars =>
      _catalog?.calendars ?? const [];

  /// Household's currently saved holiday settings.
  CalendarHolidaySettings get settings => _settings;

  /// Household's currently enabled countries and optional subdivisions.
  List<CalendarHolidayEntry> get selectedEntries => _settings.countries;

  /// Household's currently enabled standalone religious/cultural calendar IDs.
  List<String> get selectedCalendars => _settings.calendars;

  /// Whether at least one country or standalone calendar is turned on.
  bool get enabled => _settings.enabled;

  /// Whether the signed-in account hides holidays on its own calendar.
  bool get hideHolidays => _hideHolidays;

  /// Whether the signed-in account currently shows enabled holidays.
  bool get showHolidays => !_hideHolidays;

  /// Whether holidays should actually be drawn on the calendar right now.
  bool get visible => enabled && showHolidays;

  /// Whether the Quark serves holiday endpoints (false on a 404 from an older
  /// Quark).
  bool get isAvailable => _isAvailable;

  /// Whether initial load is running.
  bool get isLoading => _isLoading;

  /// Whether a household settings save is running.
  bool get isSaving => _isSaving;

  /// Last load or save failure, or null. Worded at the UI boundary with
  /// [Errors.message].
  Object? get error => _error;

  /// Country matching the device's region for one-tap setup, or null when the
  /// device locale has no matching country in [catalog].
  CalendarHolidayCountryOption? get suggestedCountry {
    final code = _deviceLocale().countryCode?.toUpperCase();
    if (code == null || code.isEmpty) return null;
    for (final country in catalogCountries) {
      if (country.code == code) return country;
    }
    return null;
  }

  /// Bundled last year when the device clock is within 12 months of the end of
  /// the holiday dataset, prompting a calm update note; null otherwise.
  int? get updateNoticeYear {
    final last = _settings.lastYear > 0
        ? _settings.lastYear
        : (_catalog?.lastYear ?? 0);
    if (last <= 0) return null;
    return _clock().year >= last - 1 ? last : null;
  }

  /// Loads household holiday settings, the signed-in account's `hideHolidays`
  /// toggle, and optionally the country catalog ([includeCatalog]).
  Future<void> load({bool includeCatalog = false}) async {
    _isLoading = true;
    notifyListeners();
    try {
      await Future.wait([
        _loadHouseholdSettings(),
        _loadPersonalVisibility(),
        if (includeCatalog && _catalog == null) _loadCatalog(),
      ]);
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  Future<void> _loadHouseholdSettings() async {
    try {
      _settings = await loadSettings();
      _isAvailable = true;
      _error = null;
    } on ApiException catch (e) {
      if (e.statusCode == 404) {
        _isAvailable = false;
        _settings = const CalendarHolidaySettings();
        _error = null;
      } else {
        _error = e;
      }
    } catch (e) {
      _error = e;
    }
  }

  Future<void> _loadCatalog() async {
    try {
      _catalog = await loadCatalog();
    } on ApiException catch (e) {
      if (e.statusCode == 404) {
        _isAvailable = false;
      } else {
        _error ??= e;
      }
    } catch (e) {
      _error ??= e;
    }
  }

  Future<void> _loadPersonalVisibility() async {
    try {
      final mine = await loadMySettings();
      _hideHolidays = mine[_hideHolidaysKey] == true;
    } catch (_) {
      // Keep the current visibility choice when personal settings are
      // unreachable; household settings report any connection problem.
    }
  }

  /// Adds country [code] (whole country by default) to the household's holiday
  /// list and saves it.
  Future<void> addCountry(String code) async {
    final normalized = code.trim().toUpperCase();
    if (normalized.isEmpty || _settings.countries.length >= maxCountries) {
      return;
    }
    if (_settings.countries.any(
      (c) => c.code == normalized && c.subdivision.isEmpty,
    )) {
      return;
    }
    final next = _settings.copyWith(
      countries: [
        ..._settings.countries,
        CalendarHolidayEntry(code: normalized),
      ],
    );
    await _persistHousehold(next);
  }

  /// Changes the optional state/province/region of the enabled country at
  /// [index] and saves it.
  Future<void> setSubdivision(int index, String subdivision) async {
    if (index < 0 || index >= _settings.countries.length) return;
    final current = _settings.countries[index];
    if (current.subdivision == subdivision) return;
    final updated = [
      for (var i = 0; i < _settings.countries.length; i++)
        i == index
            ? CalendarHolidayEntry(
                code: current.code,
                subdivision: subdivision,
                observances: current.observances,
              )
            : _settings.countries[i],
    ];
    await _persistHousehold(_settings.copyWith(countries: updated));
  }

  /// Turns non-public observances on or off for the enabled country at [index]
  /// and saves it.
  Future<void> setObservances(int index, bool observances) async {
    if (index < 0 || index >= _settings.countries.length) return;
    final current = _settings.countries[index];
    if (current.observances == observances) return;
    final updated = [
      for (var i = 0; i < _settings.countries.length; i++)
        i == index
            ? CalendarHolidayEntry(
                code: current.code,
                subdivision: current.subdivision,
                observances: observances,
              )
            : _settings.countries[i],
    ];
    await _persistHousehold(_settings.copyWith(countries: updated));
  }

  /// Removes the enabled country at [index] and saves the updated list.
  Future<void> removeCountryAt(int index) async {
    if (index < 0 || index >= _settings.countries.length) return;
    final updated = [
      for (var i = 0; i < _settings.countries.length; i++)
        if (i != index) _settings.countries[i],
    ];
    await _persistHousehold(_settings.copyWith(countries: updated));
  }

  /// Turns a standalone religious or cultural calendar [calendarId] on or off
  /// for the household and saves it.
  Future<void> setCalendarEnabled(String calendarId, bool enabled) async {
    final id = calendarId.trim();
    if (id.isEmpty) return;
    final current = _settings.calendars;
    final has = current.contains(id);
    if (has == enabled) return;
    final updated = enabled
        ? [...current, id]
        : [
            for (final existing in current)
              if (existing != id) existing,
          ];
    await _persistHousehold(_settings.copyWith(calendars: updated));
  }

  Future<void> _persistHousehold(CalendarHolidaySettings next) async {
    _isSaving = true;
    _error = null;
    notifyListeners();
    try {
      _settings = await saveSettings(next);
      unawaited(onHolidaysChanged?.call());
    } catch (e) {
      _error = e;
    } finally {
      _isSaving = false;
      notifyListeners();
    }
  }

  /// Turns holidays on or off for the signed-in account across all its
  /// devices. Applies immediately and rolls back on failure, throwing again so
  /// callers can show feedback via [Errors.message].
  Future<void> setShowHolidays(bool visible) async {
    final before = _hideHolidays;
    _hideHolidays = !visible;
    _error = null;
    notifyListeners();
    try {
      await updateMySettings((current) {
        final next = {...current};
        if (_hideHolidays) {
          next[_hideHolidaysKey] = true;
        } else {
          next.remove(_hideHolidaysKey);
        }
        return next;
      });
    } catch (e) {
      _hideHolidays = before;
      _error = e;
      notifyListeners();
      rethrow;
    }
  }
}
