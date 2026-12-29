import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:quark/controllers/local_alerts_permission_controller.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/services/local_alerts.dart';
import 'package:quark/services/push_channel.dart';
import 'package:quark/services/push_service.dart';
import 'package:quark/utils/emulator_loopback.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Manages zero-knowledge APNs wake registration on iOS (#5526) and macOS
/// (#5901).
///
/// Registers this install's APNs device token with the signed-in Quark
/// (`PUT /api/v1/push/tokens`), stores the returned narrow `wakeToken` (along
/// with the Quark's direct URL and optional TLS certificate SHA-256 pin) in the
/// push-isolated Keychain group for `NotificationServiceExtension`, and
/// unregisters + wipes the wake context immediately on sign-out.
///
/// A Mac also names itself on the events socket, so the Quark sends it no push
/// while the app is open and showing its own alerts.
class PushNotificationsController {
  /// Creates a controller talking to real services unless overridden.
  PushNotificationsController({
    PushBridge? bridge,
    ValueListenable<String?> Function() session = _appSession,
    ValueListenable<String?> Function() activeHost = _appActiveHost,
    String? Function() resolvedBaseUrl = _defaultResolvedBaseUrl,
    String? Function(String url) pinnedCertFor = _defaultPinnedCertFor,
    Future<bool> Function() areAllowed = LocalAlerts.areAllowed,
    Listenable Function() permission = _appPermission,
    void Function(String deviceId) nameSocket = _nameAppSocket,
    Future<PushRegistration> Function({
          required String deviceId,
          required String token,
          bool sandbox,
        })
        registerToken =
        PushService.registerToken,
    Future<void> Function(String deviceId) unregisterToken =
        PushService.unregisterToken,
    Future<String> Function()? loadOrCreateDeviceId,
  }) : _bridge = bridge ?? const PushChannel(),
       _session = session,
       _activeHost = activeHost,
       _resolvedBaseUrl = resolvedBaseUrl,
       _pinnedCertFor = pinnedCertFor,
       _areAllowed = areAllowed,
       _permission = permission,
       _nameSocket = nameSocket,
       _registerToken = registerToken,
       _unregisterToken = unregisterToken,
       _loadOrCreateDeviceId =
           loadOrCreateDeviceId ?? _defaultLoadOrCreateDeviceId;

  /// The app's singleton controller.
  static final PushNotificationsController instance =
      PushNotificationsController();

  static const _deviceIdPrefKey = 'push_device_id_v1';

  final PushBridge _bridge;
  final ValueListenable<String?> Function() _session;
  final ValueListenable<String?> Function() _activeHost;
  final String? Function() _resolvedBaseUrl;
  final String? Function(String url) _pinnedCertFor;
  final Future<bool> Function() _areAllowed;
  final Listenable Function() _permission;
  final void Function(String deviceId) _nameSocket;
  final Future<PushRegistration> Function({
    required String deviceId,
    required String token,
    bool sandbox,
  })
  _registerToken;
  final Future<void> Function(String deviceId) _unregisterToken;
  final Future<String> Function() _loadOrCreateDeviceId;

  ValueListenable<String?>? _sessionToken;
  ValueListenable<String?>? _host;
  Listenable? _permissionChanges;
  bool _started = false;
  String? _deviceId;
  String? _lastToken;
  bool _lastSandbox = false;
  bool _registered = false;

  /// Starts listening for APNs tokens and session, host and permission
  /// changes. Safe to call more than once; no-op where [PushBridge.isAvailable]
  /// says no.
  Future<void> start() async {
    if (_started) return;
    _started = true;
    if (!await _bridge.isAvailable()) return;
    final id = _deviceId = await _loadOrCreateDeviceId();
    if (defaultTargetPlatform == TargetPlatform.macOS) _nameSocket(id);
    _bridge.listen(onToken: _onApnsToken);
    _sessionToken = _session()..addListener(_onSessionOrHostChanged);
    _host = _activeHost()..addListener(_onSessionOrHostChanged);
    _permissionChanges = _permission()..addListener(_onPermissionChanged);
    await _syncRegistration();
  }

  /// Explicitly unregisters this device from the active Quark and clears the
  /// wake context before session credentials are wiped on sign-out.
  Future<void> unregisterCurrentDevice() async {
    if (!await _bridge.isAvailable()) return;
    final id = _deviceId ?? await _loadOrCreateDeviceId();
    _deviceId = id;
    if (_registered && (_sessionToken ?? _session()).value != null) {
      try {
        await _unregisterToken(id);
      } catch (e) {
        debugPrint(
          '[push_notifications_controller.dart] Unregister failed: $e',
        );
      }
    }
    _registered = false;
    await _bridge.clearWakeContext();
  }

  void _onSessionOrHostChanged() {
    unawaited(_syncRegistration());
  }

  /// Alerts allowed after the app opened work from then on, rather than from
  /// the next time it opens.
  void _onPermissionChanged() {
    if (!_registered) unawaited(_syncRegistration());
  }

  Future<void> _syncRegistration() async {
    final signedIn = (_sessionToken ?? _session()).value != null;
    if (!signedIn) {
      _registered = false;
      await _bridge.clearWakeContext();
      return;
    }
    try {
      if (!await _areAllowed()) return;
    } catch (_) {
      return;
    }
    await _bridge.registerForRemoteNotifications();
    if (_lastToken != null) {
      await _registerWithServer(_lastToken!, _lastSandbox);
    }
  }

  Future<void> _onApnsToken(String token, bool sandbox) async {
    _lastToken = token;
    _lastSandbox = sandbox;
    if ((_sessionToken ?? _session()).value == null) return;
    await _registerWithServer(token, sandbox);
  }

  Future<void> _registerWithServer(String token, bool sandbox) async {
    final id = _deviceId ?? await _loadOrCreateDeviceId();
    _deviceId = id;
    try {
      final reg = await _registerToken(
        deviceId: id,
        token: token,
        sandbox: sandbox,
      );
      _registered = true;
      final baseUrl = _extensionReachableBaseUrl();
      if (baseUrl != null && baseUrl.isNotEmpty) {
        await _bridge.saveWakeContext(
          baseUrl: baseUrl,
          wakeToken: reg.wakeToken,
          pinnedCertSha256: _pinnedCertFor(baseUrl),
        );
      }
    } catch (e) {
      debugPrint(
        '[push_notifications_controller.dart] Register token failed: $e',
      );
    }
  }

  /// Picks a direct URL reachable from the out-of-process extension.
  /// Loopback Tailnet proxy URLs live inside the main app process and are
  /// unreachable when the app is closed, so fall back to the saved home URL.
  String? _extensionReachableBaseUrl() {
    final active = _resolvedBaseUrl();
    if (active != null && active.isNotEmpty) {
      final uri = Uri.tryParse(active);
      if (uri != null && uri.hasAuthority && !isLoopbackHost(uri.host)) {
        return active;
      }
    }
    final home = (_host ?? _activeHost()).value;
    if (home != null && home.isNotEmpty) {
      final uri = Uri.tryParse(home);
      if (uri != null && uri.hasAuthority && !isLoopbackHost(uri.host)) {
        return home;
      }
    }
    return null;
  }

  /// Releases listeners.
  void dispose() {
    _sessionToken?.removeListener(_onSessionOrHostChanged);
    _host?.removeListener(_onSessionOrHostChanged);
    _permissionChanges?.removeListener(_onPermissionChanged);
  }

  static Future<String> _defaultLoadOrCreateDeviceId() async {
    final prefs = await SharedPreferences.getInstance();
    final existing = prefs.getString(_deviceIdPrefKey);
    if (existing != null && existing.isNotEmpty) return existing;
    final rng = Random.secure();
    final bytes = List<int>.generate(16, (_) => rng.nextInt(256));
    final generated = [
      for (final b in bytes) b.toRadixString(16).padLeft(2, '0'),
    ].join();
    await prefs.setString(_deviceIdPrefKey, generated);
    return generated;
  }

  static Listenable _appPermission() =>
      LocalAlertsPermissionController.instance;

  static void _nameAppSocket(String deviceId) =>
      EventsService.instance.pushDevice = deviceId;

  static ValueListenable<String?> _appSession() =>
      AppSettings.instance.sessionTokenNotifier;

  static ValueListenable<String?> _appActiveHost() =>
      AppSettings.instance.activeHostNotifier;

  static String? _defaultResolvedBaseUrl() => activeBaseUrl;

  static String? _defaultPinnedCertFor(String url) =>
      AppSettings.instance.pinnedCertificateFor(url);
}
