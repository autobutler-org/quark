import 'package:quark/services/local_alerts_stub.dart'
    if (dart.library.io) 'package:quark/services/local_alerts_io.dart';

/// Which of the phone's notification channels a scheduled alert goes to.
/// Android lists them by name in its settings, each with its own switch; iOS
/// has none.
enum LocalAlertChannel {
  /// Calendar alerts, the morning summary and chat reminders.
  calendar,

  /// A phone that has not backed up in a while (#5572).
  phoneBackup,
}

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
    this.channel = LocalAlertChannel.calendar,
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

  /// The channel a scheduled alert is shown on. [LocalAlerts.showChat] and
  /// [LocalAlerts.showNotification] have their own.
  final LocalAlertChannel channel;
}

/// The phone's own alerts (#4852), scheduled or shown at once: `LocalAlertsChannel.kt` on
/// Android (AlarmManager, kept across a restart) and `LocalAlerts` in
/// `AppDelegate.swift` on iOS (UNUserNotificationCenter), as
/// `LocalAlertsChannel.swift` does on macOS (#5901). No cloud service is
/// involved, so an alert knows only what the app knew when it scheduled it.
///
/// Web, Linux and Windows schedule nothing: [isSupported] is false and every call
/// does nothing.
abstract final class LocalAlerts {
  /// Whether this platform can schedule alerts: iOS, Android and macOS.
  static bool get isSupported => localAlertsSupported();

  /// Whether the phone lets the app show alerts now, without asking.
  static Future<bool> areAllowed() => localAlertsAllowed();

  /// Asks the phone to let the app show alerts, the first time; after that
  /// the phone answers without asking again. True when they are allowed.
  static Future<bool> requestPermission() => localAlertsRequestPermission();

  /// Schedules [alert], replacing any alert with its id.
  static Future<void> schedule(LocalAlert alert) => localAlertsSchedule(alert);

  /// Shows [alert] at once as a chat alert (#2427), replacing the chat alert
  /// with its id if one still shows. Nothing is scheduled, so its
  /// [LocalAlert.at] is only when it was made.
  static Future<void> showChat(LocalAlert alert) => localAlertsShowChat(alert);

  /// Shows [alert] at once as a general bell notification (#5524), replacing
  /// any notification with its id. Nothing is scheduled.
  static Future<void> showNotification(LocalAlert alert) =>
      localAlertsShowNotification(alert);

  /// Cancels the alert [id], if one is scheduled.
  static Future<void> cancel(int id) => localAlertsCancel(id);

  /// Calls [onTap] with the link of each alert clicked on macOS from now on,
  /// and of the one that started the app. A phone opens the link itself, so
  /// there this does nothing.
  static Future<void> listenForTaps(void Function(Uri link) onTap) =>
      localAlertsListenForTaps(onTap);
}
