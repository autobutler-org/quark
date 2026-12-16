import 'package:quark/services/local_alerts_stub.dart'
    if (dart.library.io) 'package:quark/services/local_alerts_io.dart';

/// One alert the phone shows on its own at [at] (#4852), whether or not the
/// app is open and whether or not it can reach the Quark.
class LocalAlert {
  /// Creates the alert [id], shown at [at] with [title] and [body].
  const LocalAlert({
    required this.id,
    required this.at,
    required this.title,
    required this.body,
    required this.link,
  });

  /// Which alert this is. Scheduling the same id again replaces it, and
  /// [LocalAlerts.cancel] takes it back.
  final int id;

  /// When the phone shows it. A few minutes late is possible on Android when
  /// the phone does not allow exact alarms; never early.
  final DateTime at;

  /// The alert's first line.
  final String title;

  /// The alert's text.
  final String body;

  /// The app link a tap opens, a `quark://app/...` URL routed by its path,
  /// the way the connect QR code is (#2345).
  final String link;
}

/// The phone's own scheduled alerts (#4852): `LocalAlertsChannel.kt` on
/// Android (AlarmManager, kept across a restart) and `LocalAlerts` in
/// `AppDelegate.swift` on iOS (UNUserNotificationCenter). No cloud service is
/// involved, so an alert knows only what the app knew when it scheduled it.
///
/// Web and desktop schedule nothing: [isSupported] is false and every call
/// does nothing.
abstract final class LocalAlerts {
  /// Whether this platform can schedule alerts: iOS and Android.
  static bool get isSupported => localAlertsSupported();

  /// Whether the phone lets the app show alerts now, without asking.
  static Future<bool> areAllowed() => localAlertsAllowed();

  /// Asks the phone to let the app show alerts, the first time; after that
  /// the phone answers without asking again. True when they are allowed.
  static Future<bool> requestPermission() => localAlertsRequestPermission();

  /// Schedules [alert], replacing any alert with its id.
  static Future<void> schedule(LocalAlert alert) => localAlertsSchedule(alert);

  /// Cancels the alert [id], if one is scheduled.
  static Future<void> cancel(int id) => localAlertsCancel(id);
}
