import 'package:flutter/foundation.dart';
import 'package:quark/models/lyrics_lookup.dart';
import 'package:quark/services/lyrics_lookup_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';

/// Holds the household's switch for looking up lyrics online, for Settings:
/// [load] reads it and [setEnabled] saves a flip. Turning it on sends nothing
/// anywhere; it only lets a person ask for one song.
class LyricsLookupSettingController extends ChangeNotifier with SafeNotifier {
  /// Creates the controller. A test passes fakes for the service calls.
  LyricsLookupSettingController({
    Future<LyricsLookupSettings> Function() getSettings =
        LyricsLookupService.getSettings,
    Future<LyricsLookupSettings> Function(bool) saveEnabled =
        LyricsLookupService.setEnabled,
  }) : _getSettings = getSettings,
       _saveEnabled = saveEnabled;

  final Future<LyricsLookupSettings> Function() _getSettings;
  final Future<LyricsLookupSettings> Function(bool) _saveEnabled;

  LyricsLookupSettings _settings = const LyricsLookupSettings();

  /// Whether people may look lyrics up online: off until the Quark says
  /// otherwise.
  bool get enabled => _settings.enabled;

  /// The lyrics service's name.
  String get service => _settings.service;

  /// The lyrics service's address.
  String get host => _settings.host;

  /// Whether [load] has read the switch, so Settings shows it only once it
  /// knows what it says and whom it names.
  bool get hasLoaded => _hasLoaded;
  bool _hasLoaded = false;

  /// Whether [setEnabled] is saving.
  bool get isSaving => _isSaving;
  bool _isSaving = false;

  /// The last failure, worded for the user, or null.
  String? get error => _error;
  String? _error;

  /// Reads the switch.
  Future<void> load() async {
    try {
      _settings = await _getSettings();
      _hasLoaded = true;
      _error = null;
    } catch (e) {
      _error = Errors.message(e, 'load your settings');
    }
    notifyListeners();
  }

  /// Turns the lookup on or off. A failed save puts the switch back and
  /// sets [error].
  Future<void> setEnabled(bool enabled) async {
    final before = _settings;
    _settings = LyricsLookupSettings(
      enabled: enabled,
      service: before.service,
      host: before.host,
    );
    _isSaving = true;
    notifyListeners();
    try {
      _settings = await _saveEnabled(enabled);
      _error = null;
    } catch (e) {
      _settings = before;
      _error = Errors.message(e, 'save your settings');
    }
    _isSaving = false;
    notifyListeners();
  }
}
