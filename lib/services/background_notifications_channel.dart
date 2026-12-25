import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Platform bridge for periodic background notification sync (#5524):
/// `NotificationSyncBackground.kt` on Android (WorkManager every 15 minutes)
/// and `NotificationSyncBackground` in `AppDelegate.swift` on iOS
/// (`BGAppRefreshTask`).
///
/// Off iOS and Android, [isAvailable] is false and every call is a no-op.
abstract class BackgroundNotificationsBridge {
  /// Whether this platform schedules background notification wakes.
  bool get isAvailable;

  /// Registers [onWake] to answer periodic background wakes and announces
  /// readiness to the native host.
  void listen({
    required Future<bool> Function() onWake,
    required VoidCallback onStop,
  });

  /// Schedules periodic background wakes when [enabled] is true, or cancels
  /// them when false (such as on sign-out).
  Future<void> schedule({required bool enabled});
}

/// MethodChannel implementation over `org.autobutler.quark/notification_sync`.
class BackgroundNotificationsChannel implements BackgroundNotificationsBridge {
  /// Creates the bridge over [channel].
  const BackgroundNotificationsChannel([
    this._channel = const MethodChannel(
      'org.autobutler.quark/notification_sync',
    ),
  ]);

  final MethodChannel _channel;

  @override
  bool get isAvailable =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS);

  @override
  void listen({
    required Future<bool> Function() onWake,
    required VoidCallback onStop,
  }) {
    if (!isAvailable) return;
    _channel.setMethodCallHandler((call) async {
      switch (call.method) {
        case 'wake':
          return onWake();
        case 'stop':
          onStop();
          return null;
      }
      throw MissingPluginException(call.method);
    });
    unawaited(_invoke<void>('ready'));
  }

  @override
  Future<void> schedule({required bool enabled}) async {
    if (!isAvailable) return;
    await _invoke<void>('schedule', {'enabled': enabled});
  }

  Future<T?> _invoke<T>(String method, [Object? arguments]) async {
    try {
      return await _channel.invokeMethod<T>(method, arguments);
    } on PlatformException catch (e) {
      debugPrint('[background_notifications_channel.dart] $method failed: $e');
    } on MissingPluginException {
      // Build or test host without native notification sync wiring.
    }
    return null;
  }
}
