import Flutter
import Network
import UIKit
import UserNotifications

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    // iOS requires background tasks to be registered before launch finishes
    // (#4164).
    PhoneBackupBackground.shared.register()
    let launched = super.application(application, didFinishLaunchingWithOptions: launchOptions)
    // Set before launch finishes, so a tap on an alert that launched the app
    // still opens its link (#4852).
    LocalAlerts.shared.register()
    return launched
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    let messenger = engineBridge.applicationRegistrar.messenger()
    AppChannels.register(messenger: messenger)
    PhoneBackupBackground.shared.attach(messenger: messenger, isApp: true)
    LocalAlerts.shared.attach(messenger: messenger)
  }

  /// iOS relaunched the app to deliver what phone backup's background
  /// uploads did while it was gone (#4164).
  override func application(
    _ application: UIApplication,
    handleEventsForBackgroundURLSession identifier: String,
    completionHandler: @escaping () -> Void
  ) {
    guard identifier == PhoneBackupUploads.sessionIdentifier else {
      super.application(
        application, handleEventsForBackgroundURLSession: identifier,
        completionHandler: completionHandler)
      return
    }
    PhoneBackupUploads.shared.eventsCompletion = completionHandler
    PhoneBackupUploads.shared.reconnect()
  }
}

/// The app's own channels, on the app's engine and on the one a background
/// wake starts (#4164).
enum AppChannels {
  static func register(messenger: FlutterBinaryMessenger) {
    // The device's IANA zone, which the app sends with each calendar event so
    // the Quark steps its occurrences in it (#3732).
    FlutterMethodChannel(
      name: "org.autobutler.quark/time_zone",
      binaryMessenger: messenger
    ).setMethodCallHandler { call, result in
      if call.method == "localTimeZone" {
        result(TimeZone.current.identifier)
      } else {
        result(FlutterMethodNotImplemented)
      }
    }
    // Keeps the photo cache's folder out of iCloud backup (#4221).
    FlutterMethodChannel(
      name: "org.autobutler.quark/backup_exclusion",
      binaryMessenger: messenger
    ).setMethodCallHandler { call, result in
      guard call.method == "exclude",
        let args = call.arguments as? [String: Any],
        let path = args["path"] as? String
      else {
        result(FlutterMethodNotImplemented)
        return
      }
      do {
        try BackupExclusion.exclude(path: path)
        result(nil)
      } catch {
        result(
          FlutterError(
            code: "exclude_failed", message: error.localizedDescription, details: nil))
      }
    }
    // Whether the current network may cost the user money, such as mobile
    // data or Low Data Mode, so a kept album waits for Wi-Fi unless they
    // allow otherwise (#4222).
    NetworkPath.start()
    FlutterMethodChannel(
      name: "org.autobutler.quark/network",
      binaryMessenger: messenger
    ).setMethodCallHandler { call, result in
      if call.method == "isMetered" {
        result(NetworkPath.isMetered)
      } else {
        result(FlutterMethodNotImplemented)
      }
    }
    // What phone backup asks the phone (#4162): whether the connection is
    // Wi-Fi, so a Wi-Fi-only backup stays off mobile data, and the model,
    // which names the phone's backup folder.
    FlutterMethodChannel(
      name: "org.autobutler.quark/phone",
      binaryMessenger: messenger
    ).setMethodCallHandler { call, result in
      switch call.method {
      case "isOnWifi":
        PhoneInfo.isOnWifi { result($0) }
      case "deviceModel":
        result(UIDevice.current.model)
      case "isCharging":
        // Whether the phone is plugged in, for Only while charging (#4164).
        UIDevice.current.isBatteryMonitoringEnabled = true
        let state = UIDevice.current.batteryState
        result(state == .charging || state == .full)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }
}

/// Watches the device's network path from launch, so asking whether it is
/// metered answers at once (#4222).
enum NetworkPath {
  private static let monitor: NWPathMonitor = {
    let monitor = NWPathMonitor()
    monitor.start(queue: DispatchQueue(label: "org.autobutler.quark.network"))
    return monitor
  }()

  /// Starts watching, so the path is known by the time anyone asks.
  static func start() {
    _ = monitor
  }

  /// Whether the path is expensive (cellular, a shared phone connection) or constrained (Low
  /// Data Mode). No network at all reads as metered.
  static var isMetered: Bool {
    let path = monitor.currentPath
    return path.status != .satisfied || path.isExpensive || path.isConstrained
  }
}

/// What phone backup asks about the phone (#4162).
enum PhoneInfo {
  private static let queue = DispatchQueue(label: "org.autobutler.quark.phone")

  /// Answers once, on the main queue, with whether the current network path
  /// runs over Wi-Fi or wired Ethernet rather than the mobile plan.
  static func isOnWifi(_ done: @escaping (Bool) -> Void) {
    let monitor = NWPathMonitor()
    var answered = false
    monitor.pathUpdateHandler = { path in
      // The monitor reports every change until it is canceled; only the
      // first answer goes back.
      if answered { return }
      answered = true
      monitor.cancel()
      let onWifi =
        path.status == .satisfied
        && (path.usesInterfaceType(.wifi) || path.usesInterfaceType(.wiredEthernet))
      DispatchQueue.main.async { done(onWifi) }
    }
    monitor.start(queue: queue)
  }
}

/// Marks a path with `isExcludedFromBackup`, so iCloud and device backups
/// skip it (#4221).
enum BackupExclusion {
  static func exclude(path: String) throws {
    var url = URL(fileURLWithPath: path)
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    try url.setResourceValues(values)
  }
}

/// The phone's own scheduled alerts (#4852), on the
/// `org.autobutler.quark/local_alerts` channel: `schedule`, `cancel`,
/// `areAllowed` and `requestPermission`. No cloud service and no plugin: iOS
/// keeps each pending alert itself, across a restart, and shows it on time.
/// A tap opens the alert's `quark://app/...` link, which go_router routes by
/// its path, as it does the connect QR code (#2345).
final class LocalAlerts: NSObject, UNUserNotificationCenterDelegate {
  static let shared = LocalAlerts()

  /// Takes the taps on the app's alerts.
  func register() {
    UNUserNotificationCenter.current().delegate = self
  }

  /// Answers the channel on [messenger], the app's own engine.
  func attach(messenger: FlutterBinaryMessenger) {
    FlutterMethodChannel(
      name: "org.autobutler.quark/local_alerts",
      binaryMessenger: messenger
    ).setMethodCallHandler { call, result in
      let center = UNUserNotificationCenter.current()
      let args = call.arguments as? [String: Any] ?? [:]
      switch call.method {
      case "areAllowed":
        center.getNotificationSettings { settings in
          let allowed = [UNAuthorizationStatus.authorized, .provisional, .ephemeral]
            .contains(settings.authorizationStatus)
          DispatchQueue.main.async { result(allowed) }
        }
      case "requestPermission":
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
          DispatchQueue.main.async { result(granted) }
        }
      case "schedule":
        guard let id = args["id"] as? Int, let at = args["at"] as? Int else {
          result(FlutterError(code: "bad_args", message: "id and at", details: nil))
          return
        }
        let content = UNMutableNotificationContent()
        content.title = args["title"] as? String ?? ""
        content.body = args["body"] as? String ?? ""
        content.sound = .default
        content.userInfo = ["link": args["link"] as? String ?? ""]
        // A date on the phone's calendar rather than a delay, so a change of
        // clock or zone before then still shows it at that time.
        let date = Date(timeIntervalSince1970: Double(at) / 1000)
        let trigger = UNCalendarNotificationTrigger(
          dateMatching: Calendar.current.dateComponents(
            [.year, .month, .day, .hour, .minute, .second], from: date),
          repeats: false)
        center.add(
          UNNotificationRequest(identifier: String(id), content: content, trigger: trigger)
        ) { error in
          DispatchQueue.main.async {
            if let error = error {
              result(
                FlutterError(
                  code: "schedule_failed", message: error.localizedDescription, details: nil))
            } else {
              result(nil)
            }
          }
        }
      case "cancel":
        guard let id = args["id"] as? Int else {
          result(FlutterError(code: "bad_args", message: "id", details: nil))
          return
        }
        center.removePendingNotificationRequests(withIdentifiers: [String(id)])
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  /// Shows an alert that comes due while the app is open, too.
  func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    willPresent notification: UNNotification,
    withCompletionHandler completionHandler:
      @escaping (UNNotificationPresentationOptions) -> Void
  ) {
    completionHandler([.banner, .list, .sound])
  }

  /// Opens the tapped alert's link in the app.
  func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    didReceive response: UNNotificationResponse,
    withCompletionHandler completionHandler: @escaping () -> Void
  ) {
    let link = response.notification.request.content.userInfo["link"] as? String
    if let link = link, let url = URL(string: link) {
      DispatchQueue.main.async { UIApplication.shared.open(url) }
    }
    completionHandler()
  }
}
