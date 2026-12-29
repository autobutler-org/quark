import 'package:quark/services/local_alerts.dart';

/// Web: the browser schedules nothing for the app, so every call is a no-op.
bool localAlertsSupported() => false;

/// See `LocalAlerts.areAllowed`.
Future<bool> localAlertsAllowed() async => false;

/// See `LocalAlerts.requestPermission`.
Future<bool> localAlertsRequestPermission() async => false;

/// See `LocalAlerts.schedule`.
Future<void> localAlertsSchedule(LocalAlert alert) async {}

/// See `LocalAlerts.showChat`.
Future<void> localAlertsShowChat(LocalAlert alert) async {}

/// See `LocalAlerts.showNotification`.
Future<void> localAlertsShowNotification(LocalAlert alert) async {}

/// See `LocalAlerts.cancel`.
Future<void> localAlertsCancel(int id) async {}

/// See `LocalAlerts.listenForTaps`.
Future<void> localAlertsListenForTaps(void Function(Uri link) onTap) async {}
