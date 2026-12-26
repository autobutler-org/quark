import 'dart:async';
import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:http/http.dart' as http;
import 'package:quark/models/calendar_holiday.dart';
import 'package:quark/models/photo_download_format.dart';
import 'package:quark/models/photo_folders.dart';
import 'package:quark/models/photo_map.dart';
import 'package:quark/models/reader_style.dart';
import 'package:quark/models/reading_goals.dart';
import 'package:quark/models/settings_summary.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart' show PhotoMapTileSource;

/// Calls `/api/v1/settings` for the Quark's settings and the signed-in user's
/// own, such as the theme color (#2740) and the personal preferences that
/// follow the account across devices (#1914).
class SettingsService with AuthenticatedService {
  static final SettingsService _instance = SettingsService._();
  SettingsService._();
  static SettingsService get instance => _instance;

  /// Fetches the lightweight Settings hub summary: cached Quark health for
  /// every signed-in account, plus admin-only pending request count, active
  /// account count, storage protection level, and update state (#5170).
  ///
  /// Returns null when the Quark answers 404 (such as an older Quark that does
  /// not serve this endpoint yet).
  ///
  /// api: GET /api/v1/settings/summary
  static Future<SettingsSummary?> getSummary() async {
    final response = await instance.authenticatedGet(
      apiBaseUri.resolve('$apiBasePath/settings/summary'),
    );
    if (response.statusCode == 404) return null;
    return SettingsSummary.fromJson(
      _readSettings(response, 'Failed to fetch settings summary'),
    );
  }

  /// The Quark's default theme color as its storage string, empty when its admin
  /// has not chosen one. `GET /settings/public` needs no session, so the
  /// sign-in page can ask.
  ///
  /// api: GET /api/v1/settings/public
  static Future<String> getQuarkThemeColor() async {
    final response = await instance.httpClient.get(
      apiBaseUri.resolve('$apiBasePath/settings/public'),
    );
    return _themeColorOf(
      _readSettings(response, 'Failed to fetch public settings'),
    );
  }

  /// Whether several people may use one photo frame, each signing it in
  /// from their own phone (#3438). Off until an admin turns it on. Read from
  /// `GET /settings/public`, which needs no session.
  ///
  /// api: GET /api/v1/settings/public
  static Future<bool> getSharedScreens() async {
    final response = await instance.httpClient.get(
      apiBaseUri.resolve('$apiBasePath/settings/public'),
    );
    return _readSettings(
          response,
          'Failed to fetch public settings',
        )['sharedScreens'] ==
        true;
  }

  /// Lets several people use one photo frame, or not, and returns what the
  /// Quark saved. Admin-only.
  ///
  /// api: PUT /api/v1/settings/shared-screens
  static Future<bool> setSharedScreens(bool enabled) async {
    final response = await instance.authenticatedPut(
      apiBaseUri.resolve('$apiBasePath/settings/shared-screens'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({'enabled': enabled}),
    );
    return _readSettings(
          response,
          'Failed to save the shared frame setting',
        )['enabled'] ==
        true;
  }

  /// Sets the Quark's default theme color to the storage string [themeColor]; empty
  /// clears it. Admin-only.
  ///
  /// api: PUT /api/v1/settings/theme-color
  static Future<void> setQuarkThemeColor(String themeColor) async {
    final response = await instance.authenticatedPut(
      apiBaseUri.resolve('$apiBasePath/settings/theme-color'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({'themeColor': themeColor}),
    );
    _readSettings(response, 'Failed to save the theme color');
  }

  /// The signed-in user's own theme color as its storage string, empty when they
  /// follow the Quark's.
  static Future<String> getMyThemeColor() async =>
      _themeColorOf(await getMySettings());

  /// Sets the signed-in user's own theme color to the storage string [themeColor];
  /// empty follows the Quark's. Every other setting is kept, see
  /// [updateMySettings].
  static Future<void> setMyThemeColor(String themeColor) =>
      updateMySettings((current) => {...current, 'themeColor': themeColor});

  static Future<Map<String, dynamic>>? _inFlightMySettings;
  static String? _inFlightMySettingsKey;
  static Future<void>? _mySettingsWriteTail;

  /// Direct read used by [getMySettings] and [updateMySettings], which carry
  /// the endpoint's `api:` tag.
  ///
  /// api: none
  static Future<Map<String, dynamic>> _fetchMySettingsFresh() async {
    final response = await instance.authenticatedGet(
      apiBaseUri.resolve(_mySettingsPath),
    );
    return _readSettings(response, 'Failed to fetch your settings');
  }

  /// The signed-in user's own settings as the Quark holds them: `themeColor`,
  /// `disabledNotifications` (left out when every type is on), and whatever
  /// a newer Quark adds.
  ///
  /// Concurrent reads for the same host and session share a single in-flight
  /// request, returning a shallow copy per caller so mutating the map cannot
  /// affect other readers.
  ///
  /// api: GET /api/v1/settings/me
  static Future<Map<String, dynamic>> getMySettings() async {
    final key =
        '${AppSettings.instance.activeHost ?? ''}|'
        '${AppSettings.instance.sessionToken ?? ''}';
    var pending = _inFlightMySettings;
    if (pending == null || _inFlightMySettingsKey != key) {
      late final Future<Map<String, dynamic>> created;
      created = () async {
        try {
          return await _fetchMySettingsFresh();
        } finally {
          if (identical(_inFlightMySettings, created)) {
            _inFlightMySettings = null;
            _inFlightMySettingsKey = null;
          }
        }
      }();
      pending = created;
      _inFlightMySettings = pending;
      _inFlightMySettingsKey = key;
    }
    return Map<String, dynamic>.from(await pending);
  }

  /// Saves the signed-in user's own settings as [change] makes them from the
  /// current ones, and returns what the Quark saved.
  ///
  /// `PUT /settings/me` replaces the settings whole, so every write of one
  /// field goes through here: it reads first and sends the rest back
  /// unchanged. A theme color save that sent only the color would turn every
  /// notification type back on (#2493). Writes are serialized in order so two
  /// concurrent toggles cannot read the same snapshot and clobber each other.
  ///
  /// api: PUT /api/v1/settings/me
  static Future<Map<String, dynamic>> updateMySettings(
    Map<String, dynamic> Function(Map<String, dynamic> current) change,
  ) {
    final previous = _mySettingsWriteTail;
    final done = Completer<void>();
    _mySettingsWriteTail = done.future;
    return () async {
      if (previous != null) await previous;
      try {
        final settings = change(await _fetchMySettingsFresh());
        final response = await instance.authenticatedPut(
          apiBaseUri.resolve(_mySettingsPath),
          headers: {'Content-Type': 'application/json'},
          body: jsonEncode(settings),
        );
        return _readSettings(response, 'Failed to save your settings');
      } finally {
        if (identical(_mySettingsWriteTail, done.future)) {
          _mySettingsWriteTail = null;
        }
        done.complete();
      }
    }();
  }

  static const _mySettingsPath = '$apiBasePath/settings/me';

  static String _themeColorOf(Map<String, dynamic> settings) =>
      settings['themeColor'] is String ? settings['themeColor'] as String : '';

  /// The settings object in [response], empty when the body is not one.
  /// Throws an [ApiException] carrying [context] for a non-success status.
  static Map<String, dynamic> _readSettings(
    http.Response response,
    String context,
  ) {
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw ApiException(response.statusCode, context);
    }
    final decoded = jsonDecode(response.body);
    return decoded is Map<String, dynamic> ? decoded : {};
  }

  /// Fetches the active Quark's default theme color and, with a session, the
  /// user's own into [AppSettings], which resolves the two into the theme.
  ///
  /// Never throws: a failed call keeps what is known, so the app stays on
  /// the cached theme color and signing in is never held up by a color. An answer
  /// that arrives after the host or the session changed is dropped.
  static Future<void> refreshThemeColor() async {
    final settings = AppSettings.instance;
    final host = settings.activeHost;
    final token = settings.sessionToken;
    if (host == null) return;
    if (token == null) await settings.setUserThemeColor(null);

    Future<void> load(
      Future<String> Function() fetch,
      Future<void> Function(String?) apply,
    ) async {
      try {
        final themeColor = await fetch();
        if (settings.activeHost == host && settings.sessionToken == token) {
          await apply(themeColor);
        }
      } catch (e) {
        debugPrint('[settings_service.dart] refreshThemeColor failed: $e');
      }
    }

    await Future.wait([
      load(getQuarkThemeColor, settings.setQuarkThemeColor),
      if (token != null) load(getMyThemeColor, settings.setUserThemeColor),
    ]);
  }

  /// The signed-in account's choice of folders that feed Photos (#4172).
  static Future<PhotoFolders> getMyPhotoFolders() async =>
      PhotoFolders.fromJson((await getMySettings())[_photoFoldersKey]);

  /// Saves [folders] as the signed-in account's photo folders, keeping every
  /// other setting, and returns what the Quark saved.
  static Future<PhotoFolders> setMyPhotoFolders(PhotoFolders folders) async {
    final saved = await updateMySettings(
      (current) => {...current, _photoFoldersKey: folders.toJson()},
    );
    return PhotoFolders.fromJson(saved[_photoFoldersKey]);
  }

  static const _photoFoldersKey = 'photoFolders';

  /// The signed-in account's saved book reading styles (#4863).
  static Future<List<ReaderStyle>> getMyReaderStyles() async =>
      ReaderStyle.listFromJson(
        (await getMySettings())[ReaderStyle.settingsKey],
      );

  /// Saves [styles] as the signed-in account's book reading styles (#4863),
  /// keeping every other setting, and returns what the Quark saved.
  static Future<List<ReaderStyle>> setMyReaderStyles(
    List<ReaderStyle> styles,
  ) async {
    final saved = await updateMySettings((current) {
      final next = Map<String, dynamic>.from(current);
      if (styles.isEmpty) {
        next.remove(ReaderStyle.settingsKey);
      } else {
        next[ReaderStyle.settingsKey] = [
          for (final style in styles) style.toJson(),
        ];
      }
      return next;
    });
    return ReaderStyle.listFromJson(saved[ReaderStyle.settingsKey]);
  }

  /// The photo map the signed-in account gets (#4277): its own choices with
  /// the Quark's defaults applied, and those defaults.
  ///
  /// api: GET /api/v1/settings/photo-map
  static Future<PhotoMap> getMyPhotoMap() async {
    final response = await instance.authenticatedGet(
      apiBaseUri.resolve(_photoMapPath),
    );
    return PhotoMap.fromJson(
      _readSettings(response, 'Failed to fetch your photo map'),
    );
  }

  /// Saves the signed-in account's own photo map choices (#4277): each
  /// non-null value replaces the account's, and every other setting is
  /// kept. Returns the account's choices as the Quark saved them.
  static Future<PhotoMapChoice> setMyPhotoMap({
    bool? enabled,
    PhotoMapTileSource? tiles,
    String? customTileUrl,
  }) async {
    final saved = await updateMySettings(
      (current) => {
        ...current,
        PhotoMapChoice.enabledKey: ?enabled,
        PhotoMapChoice.tilesKey: ?tiles?.name,
        PhotoMapChoice.customTileUrlKey: ?customTileUrl,
      },
    );
    return PhotoMapChoice.fromSettings(saved);
  }

  /// Sets the photo map's defaults for the whole Quark (#4277). Admin-only.
  ///
  /// api: PUT /api/v1/settings/photo-map
  static Future<PhotoMapDefaults> setPhotoMapDefaults(
    PhotoMapDefaults defaults,
  ) async {
    final response = await instance.authenticatedPut(
      apiBaseUri.resolve(_photoMapPath),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode(defaults.toJson()),
    );
    return PhotoMapDefaults.fromJson(
      _readSettings(response, 'Failed to save the photo map defaults'),
    );
  }

  static const _photoMapPath = '$apiBasePath/settings/photo-map';

  /// The household's enabled public holiday countries/regions and the bundled
  /// year horizon (#4887). Open to any signed-in account.
  ///
  /// api: GET /api/v1/settings/calendar-holidays
  static Future<CalendarHolidaySettings> getCalendarHolidays() async {
    final response = await instance.authenticatedGet(
      apiBaseUri.resolve(_calendarHolidaysPath),
    );
    return CalendarHolidaySettings.fromJson(
      _readSettings(response, 'Failed to fetch public holiday settings'),
    );
  }

  /// Replaces the household's public holiday countries/regions (#4887).
  /// Admin-only.
  ///
  /// api: PUT /api/v1/settings/calendar-holidays
  static Future<CalendarHolidaySettings> setCalendarHolidays(
    CalendarHolidaySettings settings,
  ) async {
    final response = await instance.authenticatedPut(
      apiBaseUri.resolve(_calendarHolidaysPath),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode(settings.toRequestJson()),
    );
    return CalendarHolidaySettings.fromJson(
      _readSettings(response, 'Failed to save public holiday settings'),
    );
  }

  static const _calendarHolidaysPath =
      '$apiBasePath/settings/calendar-holidays';

  /// Fetches the photo map the signed-in account gets into [AppSettings]
  /// (#4277), which gates Locations, the viewer's preview, and every tile
  /// request on it. Returns what it fetched, or null signed out, on a
  /// failure, or when the host, session or account changed meanwhile.
  ///
  /// Never throws: a failed call keeps the photo map last known for this
  /// Quark and account.
  static Future<PhotoMap?> refreshPhotoMap({
    Future<PhotoMap> Function() fetch = getMyPhotoMap,
  }) async {
    final settings = AppSettings.instance;
    final host = settings.activeHost;
    final token = settings.sessionToken;
    final user = settings.username;
    if (host == null || token == null) return null;
    try {
      final map = await fetch();
      if (settings.activeHost != host ||
          settings.sessionToken != token ||
          settings.username != user) {
        return null;
      }
      await settings.applyPhotoMap(
        enabled: map.enabled,
        tiles: map.tiles,
        customTileUrl: map.customTileUrl,
      );
      return map;
    } catch (e) {
      debugPrint('[settings_service.dart] refreshPhotoMap failed: $e');
      return null;
    }
  }

  /// Sets the theme mode on this device and, signed in, on the account.
  ///
  /// This and its siblings apply the change locally first, so it stays even
  /// when the save to the account then throws.
  static Future<void> setMyThemeMode(ThemeMode mode) async {
    await AppSettings.instance.setThemeMode(mode);
    await _saveMyPersonalSettings({_themeModeKey: mode.name});
  }

  /// Sets the auto-refresh interval, see [setMyThemeMode].
  static Future<void> setMyRefreshIntervalSeconds(int seconds) async {
    await AppSettings.instance.setRefreshIntervalSeconds(seconds);
    await _saveMyPersonalSettings({_refreshIntervalKey: seconds});
  }

  /// Sets the document editor's auto-save, see [setMyThemeMode].
  static Future<void> setMyDocumentAutoSave(bool enabled) async {
    await AppSettings.instance.setDocumentAutoSave(enabled);
    await _saveMyPersonalSettings({_documentAutoSaveKey: enabled});
  }

  /// Sets the document editor's dark page, see [setMyThemeMode].
  static Future<void> setMyDocumentDarkPage(bool enabled) async {
    await AppSettings.instance.setDocumentDarkPage(enabled);
    await _saveMyPersonalSettings({_documentDarkPageKey: enabled});
  }

  /// Sets what downloading a HEIC photo saves (#4188), see [setMyThemeMode].
  static Future<void> setMyPhotoDownloadFormat(
    PhotoDownloadFormat format,
  ) async {
    await AppSettings.instance.setPhotoDownloadFormat(format);
    await _saveMyPersonalSettings({_photoDownloadFormatKey: format.name});
  }

  /// Sets whether a photo this account downloads loses its location
  /// (#4177), see [setMyThemeMode].
  static Future<void> setMyRemoveDownloadLocation(bool enabled) async {
    await AppSettings.instance.setRemoveDownloadLocation(enabled);
    await _saveMyPersonalSettings({_removeDownloadLocationKey: enabled});
  }

  /// Sets whether a downloaded photo also loses its camera details (#4177),
  /// see [setMyThemeMode].
  static Future<void> setMyRemoveDownloadCamera(bool enabled) async {
    await AppSettings.instance.setRemoveDownloadCamera(enabled);
    await _saveMyPersonalSettings({_removeDownloadCameraKey: enabled});
  }

  /// Sets the order of the drawer's apps (#5264), see [setMyThemeMode].
  static Future<void> setMyDrawerOrder(List<String> names) async {
    await AppSettings.instance.setDrawerOrder(names);
    await _saveMyPersonalSettings({_drawerOrderKey: names});
  }

  /// Whether the signed-in account shows the look-back in Photos (#3497):
  /// on unless it turned it off.
  static Future<bool> getMyLookBackEnabled() async =>
      (await getMySettings())[_lookBackEnabledKey] != false;

  /// Turns the look-back in Photos on or off for the signed-in account.
  /// Unlike the preferences above it lives only on the account, since the
  /// Quark is what leaves the photos out.
  static Future<void> setMyLookBackEnabled(bool enabled) =>
      updateMySettings((current) => {...current, _lookBackEnabledKey: enabled});

  static const _lookBackEnabledKey = 'lookBackEnabled';

  /// Whether the signed-in account records daily reading time (#4917, #4918):
  /// on unless it turned it off.
  static Future<bool> getMyReadingHistoryEnabled() async =>
      (await getMySettings())[_readingHistoryEnabledKey] != false;

  /// Turns daily reading time recording on or off for the signed-in account
  /// (#4917, #4918).
  static Future<void> setMyReadingHistoryEnabled(bool enabled) =>
      updateMySettings(
        (current) => {...current, _readingHistoryEnabledKey: enabled},
      );

  static const _readingHistoryEnabledKey = 'readingHistoryEnabled';

  /// The signed-in account's optional daily and yearly reading goals (#4919).
  /// Both are `null` (off) until set.
  static Future<ReadingGoals> getMyReadingGoals() async =>
      ReadingGoals.fromSettings(await getMySettings());

  /// Saves [goals] to `/settings/me`, removing a goal's key when `null` so it
  /// clears back to off, while keeping every other setting intact (#4919).
  static Future<ReadingGoals> setMyReadingGoals(ReadingGoals goals) async {
    final saved = await updateMySettings((current) {
      final next = Map<String, dynamic>.from(current);
      if (goals.dailyMinutes != null) {
        next[ReadingGoals.dailyMinutesKey] = goals.dailyMinutes;
      } else {
        next.remove(ReadingGoals.dailyMinutesKey);
      }
      if (goals.yearlyBooks != null) {
        next[ReadingGoals.yearlyBooksKey] = goals.yearlyBooks;
      } else {
        next.remove(ReadingGoals.yearlyBooksKey);
      }
      return next;
    });
    return ReadingGoals.fromSettings(saved);
  }

  /// Awaits [save], one of the `setMy…` calls, for a caller with nowhere to
  /// show a failed save to the account: it is logged, and the change stays
  /// on this device.
  static Future<void> logFailure(Future<void> save) async {
    try {
      await save;
    } catch (e) {
      debugPrint('[settings_service.dart] saving a personal setting: $e');
    }
  }

  /// Syncs the personal preferences with the signed-in account (#1914).
  ///
  /// Each one the account holds replaces this device's. Each one it lacks is
  /// sent from this device, all in one save, so the first device an account
  /// signs in on after an upgrade sets its values. [AppSettings] keeps the
  /// result on the device for the first frame, offline, and the sign-in page.
  /// The drawer order is only read: a Quark from before #5264 refuses it, and
  /// would refuse the rest of the save with it.
  ///
  /// Never throws, and drops an answer that arrives after the host or the
  /// session or the account changed, as [refreshThemeColor] does. Reads and
  /// writes the current Quark and account's slot through [AppSettings].
  static Future<void> refreshPersonalSettings() async {
    final settings = AppSettings.instance;
    final host = settings.activeHost;
    final token = settings.sessionToken;
    final user = settings.username;
    if (host == null || token == null) return;
    bool current() =>
        settings.activeHost == host &&
        settings.sessionToken == token &&
        settings.username == user;
    try {
      final mine = await getMySettings();
      if (!current()) return;
      final missing = {
        for (final entry in _localPersonalSettings(settings).entries)
          if (!mine.containsKey(entry.key)) entry.key: entry.value,
      };
      final themeMode = ThemeMode.values.asNameMap()[mine[_themeModeKey]];
      if (themeMode != null) await settings.setThemeMode(themeMode);
      final interval = mine[_refreshIntervalKey];
      if (interval is int) await settings.setRefreshIntervalSeconds(interval);
      final autoSave = mine[_documentAutoSaveKey];
      if (autoSave is bool) await settings.setDocumentAutoSave(autoSave);
      final darkPage = mine[_documentDarkPageKey];
      if (darkPage is bool) await settings.setDocumentDarkPage(darkPage);
      final downloadFormat = PhotoDownloadFormat.parse(
        mine[_photoDownloadFormatKey],
      );
      if (downloadFormat != null) {
        await settings.setPhotoDownloadFormat(downloadFormat);
      }
      final stripLocation = mine[_removeDownloadLocationKey];
      if (stripLocation is bool) {
        await settings.setRemoveDownloadLocation(stripLocation);
      }
      final stripCamera = mine[_removeDownloadCameraKey];
      if (stripCamera is bool) {
        await settings.setRemoveDownloadCamera(stripCamera);
      }
      final drawerOrder = mine[_drawerOrderKey];
      if (drawerOrder is List) {
        await settings.setDrawerOrder(drawerOrder.whereType<String>());
      }
      if (missing.isEmpty || !current()) return;
      // What another device saved in the meantime wins over this one's.
      await updateMySettings((latest) => {...missing, ...latest});
    } catch (e) {
      debugPrint('[settings_service.dart] refreshPersonalSettings failed: $e');
    }
  }

  static const _themeModeKey = 'themeMode';
  static const _refreshIntervalKey = 'refreshIntervalSeconds';
  static const _documentAutoSaveKey = 'documentAutoSave';
  static const _documentDarkPageKey = 'documentDarkPage';
  static const _photoDownloadFormatKey = 'photoDownloadFormat';
  static const _removeDownloadLocationKey = 'removeDownloadLocation';
  static const _removeDownloadCameraKey = 'removeDownloadCamera';
  static const _drawerOrderKey = 'drawerOrder';

  static Map<String, Object> _localPersonalSettings(AppSettings settings) => {
    _themeModeKey: settings.themeMode.value.name,
    _refreshIntervalKey: settings.refreshIntervalSeconds,
    _documentAutoSaveKey: settings.documentAutoSave.value,
    _documentDarkPageKey: settings.documentDarkPage.value,
    _photoDownloadFormatKey: settings.photoDownloadFormat.value.name,
    _removeDownloadLocationKey: settings.removeDownloadLocation.value,
    _removeDownloadCameraKey: settings.removeDownloadCamera.value,
  };

  /// Merges [fields] into the signed-in account's settings. Signed out it
  /// does nothing: [refreshPersonalSettings] uploads them at sign-in.
  static Future<void> _saveMyPersonalSettings(
    Map<String, Object> fields,
  ) async {
    if (AppSettings.instance.sessionToken == null) return;
    await updateMySettings((current) => {...current, ...fields});
  }
}
