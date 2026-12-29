import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:quark/services/local_alerts.dart';

/// The app's own channel to the phone's scheduled alerts (#4852):
/// `LocalAlertsChannel.kt` on Android, `LocalAlerts` in `AppDelegate.swift`
/// on iOS, and `LocalAlertsChannel.swift` on macOS (#5901).
const _channel = MethodChannel('org.autobutler.quark/local_alerts');

/// iOS, Android and macOS schedule alerts; Linux and Windows have no channel
/// and do not.
bool localAlertsSupported() =>
    defaultTargetPlatform == TargetPlatform.macOS ||
    defaultTargetPlatform == TargetPlatform.iOS ||
    defaultTargetPlatform == TargetPlatform.android;

/// See `LocalAlerts.areAllowed`.
Future<bool> localAlertsAllowed() => _ask('areAllowed');

/// See `LocalAlerts.requestPermission`.
Future<bool> localAlertsRequestPermission() => _ask('requestPermission');

/// See `LocalAlerts.schedule`.
Future<void> localAlertsSchedule(LocalAlert alert) async {
  if (!localAlertsSupported()) return;
  await _channel.invokeMethod<void>('schedule', {
    'id': alert.id,
    'at': alert.at.millisecondsSinceEpoch,
    'title': alert.title,
    'body': alert.body,
    'link': alert.link,
    'channel': alert.channel.name,
  });
}

/// See `LocalAlerts.showChat`.
Future<void> localAlertsShowChat(LocalAlert alert) async {
  if (!localAlertsSupported()) return;
  await _channel.invokeMethod<void>('showChat', {
    'id': alert.id,
    'title': alert.title,
    'body': alert.body,
    'link': alert.link,
  });
}

/// See `LocalAlerts.showNotification`.
Future<void> localAlertsShowNotification(LocalAlert alert) async {
  if (!localAlertsSupported()) return;
  await _channel.invokeMethod<void>('showNotification', {
    'id': alert.id,
    'title': alert.title,
    'body': alert.body,
    'link': alert.link,
  });
}

/// See `LocalAlerts.cancel`.
Future<void> localAlertsCancel(int id) async {
  if (!localAlertsSupported()) return;
  await _channel.invokeMethod<void>('cancel', {'id': id});
}

/// See `LocalAlerts.listenForTaps`.
Future<void> localAlertsListenForTaps(void Function(Uri link) onTap) async {
  if (defaultTargetPlatform != TargetPlatform.macOS) return;
  void open(Object? link) {
    final uri = link is String ? Uri.tryParse(link) : null;
    if (uri != null) onTap(uri);
  }

  _channel.setMethodCallHandler((call) async {
    if (call.method == 'tapped') open(call.arguments);
  });
  try {
    open(await _channel.invokeMethod<String>('listenForTaps'));
  } on MissingPluginException {
    // A test, or a Mac app from before the channel.
  }
}

/// A yes-or-no question for the phone. A platform without the channel says
/// no rather than throwing.
Future<bool> _ask(String method) async {
  if (!localAlertsSupported()) return false;
  try {
    return await _channel.invokeMethod<bool>(method) ?? false;
  } on MissingPluginException {
    return false;
  }
}
