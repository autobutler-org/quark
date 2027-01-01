import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/instant_chat_service_channel.dart';
import 'package:quark/services/local_alerts.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';

/// Controls Android's opt-in zero-Google instant chat foreground service
/// (#5525).
///
/// Keeps `/api/v1/events` alive in the background behind a quiet status
/// notification so chat messages alert immediately with zero Firebase or
/// Google Play Services. Stops automatically when the user opts out or signs
/// out.
class InstantChatServiceController extends ChangeNotifier with SafeNotifier {
  /// Creates a controller talking to the real channel unless overridden.
  InstantChatServiceController({
    InstantChatServiceBridge? bridge,
    ValueListenable<String?> Function() session = _appSession,
    Future<bool> Function() areAllowed = LocalAlerts.areAllowed,
    Future<bool> Function() requestPermission = LocalAlerts.requestPermission,
  }) : _bridge = bridge ?? const InstantChatServiceChannel(),
       _session = session,
       _areAllowed = areAllowed,
       _requestPermission = requestPermission;

  /// The app's singleton controller.
  static final InstantChatServiceController instance =
      InstantChatServiceController();

  final InstantChatServiceBridge _bridge;
  final ValueListenable<String?> Function() _session;
  final Future<bool> Function() _areAllowed;
  final Future<bool> Function() _requestPermission;

  ValueListenable<String?>? _sessionToken;
  bool _started = false;
  bool _hasLoaded = false;
  bool _enabled = false;
  bool _isSaving = false;

  /// True on Android only.
  bool get isSupported => _bridge.isAvailable;

  /// Whether the persisted opt-in state has been read.
  bool get hasLoaded => _hasLoaded;

  /// Whether instant background chat alerts are currently enabled.
  bool get enabled => _enabled;

  /// Whether a toggle change is in flight.
  bool get isSaving => _isSaving;

  /// Reads the saved opt-in preference and stops the service automatically if
  /// the user signs out. Safe to call more than once.
  Future<void> start() async {
    if (_started || !isSupported) return;
    _started = true;
    _sessionToken = _session()..addListener(_onSessionChanged);
    await load();
    if (_sessionToken?.value == null && _enabled) {
      await setEnabled(false);
    }
  }

  /// Reloads the saved opt-in state from the native Android bridge.
  Future<void> load() async {
    if (!isSupported) return;
    _enabled = await _bridge.isEnabled();
    _hasLoaded = true;
    notifyListeners();
  }

  void _onSessionChanged() {
    if (_sessionToken?.value == null && _enabled) {
      unawaited(setEnabled(false));
    }
  }

  /// Turns Android's instant background chat service on or off.
  ///
  /// Turning it on checks notification permission first; if refused, the
  /// service stays off.
  Future<bool> setEnabled(bool on) async {
    if (!isSupported || _isSaving) return _enabled;
    _isSaving = true;
    notifyListeners();
    try {
      if (on) {
        final allowed = await _areAllowed() || await _requestPermission();
        if (!allowed) {
          _enabled = false;
          return false;
        }
      }
      await _bridge.setEnabled(on);
      _enabled = on;
      return _enabled;
    } finally {
      _isSaving = false;
      _hasLoaded = true;
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _sessionToken?.removeListener(_onSessionChanged);
    super.dispose();
  }

  /// Resets loaded and started state between tests.
  @visibleForTesting
  void resetForTest() {
    _sessionToken?.removeListener(_onSessionChanged);
    _sessionToken = null;
    _started = false;
    _hasLoaded = false;
    _enabled = false;
    _isSaving = false;
  }

  static ValueListenable<String?> _appSession() =>
      AppSettings.instance.sessionTokenNotifier;
}
