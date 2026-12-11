import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:quark/models/photo_map.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/settings_service.dart';
import 'package:quark_widgets/quark_widgets.dart' show PhotoMapTileSource;

/// Saves an account's own photo map choices; each non-null value replaces
/// the account's. [SettingsService.setMyPhotoMap] by default.
typedef SavePhotoMapChoice =
    Future<PhotoMapChoice> Function({
      bool? enabled,
      PhotoMapTileSource? tiles,
      String? customTileUrl,
    });

/// Drives Settings › General › Photo map (#3557, #4277): the account's own
/// choices, read from `/settings/me`, beside the photo map it actually gets,
/// read from `/settings/photo-map` with the Quark's defaults applied, and
/// those defaults for an admin to change.
///
/// Every load and save hands the resolved photo map to [AppSettings], which
/// is what gates Locations, the viewer's map preview and every tile
/// request, so a change here takes effect across the app at once.
///
/// The service calls are parameters, defaulting to [SettingsService], so a
/// test passes fakes.
class PhotoMapSettingsController extends ChangeNotifier {
  /// Creates the controller. Call [load] to fetch.
  PhotoMapSettingsController({
    Future<PhotoMap> Function()? fetchPhotoMap,
    Future<Map<String, dynamic>> Function()? fetchMySettings,
    SavePhotoMapChoice? saveChoice,
    Future<PhotoMapDefaults> Function(PhotoMapDefaults)? saveDefaults,
    Future<void> Function(PhotoMap)? apply,
  }) : _fetchPhotoMap = fetchPhotoMap ?? SettingsService.getMyPhotoMap,
       _fetchMySettings = fetchMySettings ?? SettingsService.getMySettings,
       _saveChoice = saveChoice ?? SettingsService.setMyPhotoMap,
       _saveDefaults = saveDefaults ?? SettingsService.setPhotoMapDefaults,
       _apply = apply ?? _applyToAppSettings;

  final Future<PhotoMap> Function() _fetchPhotoMap;
  final Future<Map<String, dynamic>> Function() _fetchMySettings;
  final SavePhotoMapChoice _saveChoice;
  final Future<PhotoMapDefaults> Function(PhotoMapDefaults) _saveDefaults;
  final Future<void> Function(PhotoMap) _apply;

  static Future<void> _applyToAppSettings(PhotoMap map) =>
      AppSettings.instance.applyPhotoMap(
        enabled: map.enabled,
        tiles: map.tiles,
        customTileUrl: map.customTileUrl,
      );

  PhotoMap? _resolved;
  PhotoMapChoice _choice = const PhotoMapChoice();
  bool _disposed = false;

  /// Whether the first [load] has not answered yet.
  bool get isLoading => _resolved == null && error == null;

  /// What went wrong with the last load or save, or null.
  Object? error;

  /// The action [error] belongs to, a verb phrase for `Errors.message`.
  String errorAction = 'load the photo map settings';

  /// Whether this account sees its photos on a map, its own choice or the
  /// Quark's default.
  bool get enabled => _choice.enabled ?? _resolved?.enabled ?? true;

  /// What the Quark's admin set.
  PhotoMapDefaults get defaults =>
      _resolved?.defaults ?? const PhotoMapDefaults();

  /// The tile source the section shows picked: the account's own choice,
  /// even a household server it has not given an address for yet, but the
  /// Quark's own while an admin forbids the OpenStreetMap it chose.
  PhotoMapTileSource get tiles {
    final chosen = _choice.tiles ?? PhotoMapTileSource.quark;
    return chosen == PhotoMapTileSource.openStreetMap &&
            !defaults.openStreetMapAllowed
        ? PhotoMapTileSource.quark
        : chosen;
  }

  /// The household tile server's template, empty when none was given.
  String get customTileUrl => _choice.customTileUrl ?? '';

  /// Fetches the account's choices and the photo map it gets.
  Future<void> load() async {
    try {
      final (mine, resolved) = await (
        _fetchMySettings(),
        _fetchPhotoMap(),
      ).wait;
      _choice = PhotoMapChoice.fromSettings(mine);
      _resolved = resolved;
      error = null;
      await _apply(resolved);
    } catch (e) {
      // Either call can fail; the first failure is the one to show.
      final (
        AsyncError? mineError,
        AsyncError? mapError,
      ) = e is ParallelWaitError
          ? e.errors as (AsyncError?, AsyncError?)
          : (AsyncError(e, null), null);
      error = (mineError ?? mapError)!.error;
      errorAction = 'load the photo map settings';
    }
    _notify();
  }

  /// Turns the photo map on or off for this account.
  Future<void> setEnabled(bool on) => _save(
    PhotoMapChoice(
      enabled: on,
      tiles: _choice.tiles,
      customTileUrl: _choice.customTileUrl,
    ),
    () => _saveChoice(enabled: on),
  );

  /// Picks where this account's map draws its tiles from.
  Future<void> setTiles(PhotoMapTileSource source) => _save(
    PhotoMapChoice(
      enabled: _choice.enabled,
      tiles: source,
      customTileUrl: _choice.customTileUrl,
    ),
    () => _saveChoice(tiles: source),
  );

  /// Saves the household tile server's template.
  Future<void> setCustomTileUrl(String template) => _save(
    PhotoMapChoice(
      enabled: _choice.enabled,
      tiles: _choice.tiles,
      customTileUrl: template,
    ),
    () => _saveChoice(customTileUrl: template),
  );

  /// Shows [optimistic] at once, saves it with [save], and fetches again the
  /// photo map the account now gets. On a failure the section returns to
  /// what the Quark holds and shows the error.
  Future<void> _save(
    PhotoMapChoice optimistic,
    Future<PhotoMapChoice> Function() save,
  ) async {
    _choice = optimistic;
    error = null;
    _notify();
    try {
      _choice = await save();
      await _refreshResolved();
    } catch (e) {
      await load();
      error = e;
      errorAction = 'save the photo map';
    }
    _notify();
  }

  /// Sets the on/off an account that never chose follows. Admin-only.
  Future<void> setDefaultEnabled(bool on) => _setDefaults(
    PhotoMapDefaults(
      enabled: on,
      openStreetMapAllowed: defaults.openStreetMapAllowed,
    ),
  );

  /// Sets whether OpenStreetMap may be offered on this Quark. Admin-only.
  Future<void> setOpenStreetMapAllowed(bool allowed) => _setDefaults(
    PhotoMapDefaults(enabled: defaults.enabled, openStreetMapAllowed: allowed),
  );

  Future<void> _setDefaults(PhotoMapDefaults wanted) async {
    error = null;
    try {
      await _saveDefaults(wanted);
      await _refreshResolved();
    } catch (e) {
      error = e;
      errorAction = 'save the photo map defaults';
    }
    _notify();
  }

  /// Fetches again the photo map the account gets, which a choice or a default
  /// changes, and hands it to [AppSettings].
  Future<void> _refreshResolved() async {
    final resolved = await _fetchPhotoMap();
    _resolved = resolved;
    await _apply(resolved);
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
