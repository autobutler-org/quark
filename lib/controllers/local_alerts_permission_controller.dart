import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show AppLifecycleListener;
import 'package:quark/services/local_alerts.dart';
import 'package:quark/services/local_alerts_permission_prefs.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';

/// Single source of truth for OS notification permission on this device
/// (#5469).
///
/// iOS and Android grant or deny notification permission once for the entire
/// Quark app, so calendar alerts, the morning summary, and chat alerts share
/// this state rather than polling and persisting it separately.
///
/// Refreshes automatically when the app returns to the foreground so a change
/// made in the phone's system settings reaches every alert controller at once.
class LocalAlertsPermissionController extends ChangeNotifier with SafeNotifier {
  /// Creates a permission controller talking to [LocalAlerts] unless fakes are
  /// injected by tests.
  LocalAlertsPermissionController({
    bool Function()? isSupported,
    Future<bool> Function() areAllowed = LocalAlerts.areAllowed,
    Future<bool> Function() askPermission = LocalAlerts.requestPermission,
    Future<bool> Function() loadAsked = LocalAlertsPermissionPrefs.asked,
    Future<void> Function() saveAsked = LocalAlertsPermissionPrefs.setAsked,
  }) : _isSupported = isSupported ?? (() => LocalAlerts.isSupported),
       _areAllowed = areAllowed,
       _askPermission = askPermission,
       _loadAsked = loadAsked,
       _saveAsked = saveAsked;

  /// The app's shared permission controller.
  static final LocalAlertsPermissionController instance =
      LocalAlertsPermissionController();

  final bool Function() _isSupported;
  final Future<bool> Function() _areAllowed;
  final Future<bool> Function() _askPermission;
  final Future<bool> Function() _loadAsked;
  final Future<void> Function() _saveAsked;

  AppLifecycleListener? _lifecycle;
  bool _started = false;
  bool _hasLoaded = false;
  bool _allowed = false;
  bool _asked = false;
  Future<void>? _loading;

  /// Whether this device supports local OS notifications (iOS, Android and macOS).
  bool get isSupported => _isSupported();

  /// Whether the initial OS permission check has completed.
  bool get hasLoaded => _hasLoaded;

  /// Whether the phone currently lets Quark show notifications.
  bool get isAllowed => _allowed;

  /// Whether Quark has already invoked the OS notification permission prompt.
  bool get hasAsked => _asked;

  /// Whether notifications are denied by the phone after asking, so only the
  /// phone's own Settings can re-enable them. Persists across restarts.
  bool get isBlocked => isSupported && _hasLoaded && !_allowed && _asked;

  /// Reads the current permission state and listens for app foreground resumes.
  /// Safe to call more than once.
  Future<void> start() {
    if (!isSupported) return Future<void>.value();
    if (!_started) {
      _started = true;
      _lifecycle = AppLifecycleListener(onResume: () => unawaited(refresh()));
    }
    return _loading ??= _load();
  }

  Future<void> _load() async {
    try {
      _asked = await _loadAsked();
      _allowed = await _areAllowed();
      _hasLoaded = true;
    } catch (e) {
      debugPrint(
        '[local_alerts_permission_controller.dart] Failed to read state: $e',
      );
    }
    notifyListeners();
  }

  /// Re-reads whether the phone currently allows notifications.
  Future<bool> refresh() async {
    if (!isSupported) return false;
    try {
      final allowed = await _areAllowed();
      final changed = !_hasLoaded || allowed != _allowed;
      _allowed = allowed;
      _hasLoaded = true;
      if (changed) notifyListeners();
    } catch (e) {
      debugPrint(
        '[local_alerts_permission_controller.dart] Failed to refresh: $e',
      );
    }
    return _allowed;
  }

  /// Asks the phone to allow notifications, persisting that the OS prompt was
  /// shown, then notifies all listeners of the resulting permission state.
  Future<bool> requestPermission() async {
    if (!isSupported) return false;
    _asked = true;
    try {
      await _saveAsked();
      await _askPermission();
      _allowed = await _areAllowed();
      _hasLoaded = true;
    } catch (e) {
      debugPrint(
        '[local_alerts_permission_controller.dart] Failed to request: $e',
      );
    }
    notifyListeners();
    return _allowed;
  }

  @override
  void dispose() {
    _lifecycle?.dispose();
    super.dispose();
  }
}
