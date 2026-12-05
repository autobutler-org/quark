import Flutter
import Network
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    // iOS requires background tasks to be registered before launch finishes
    // (#4164).
    PhoneBackupBackground.shared.register()
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    let messenger = engineBridge.applicationRegistrar.messenger()
    AppChannels.register(messenger: messenger)
    PhoneBackupBackground.shared.attach(messenger: messenger, isApp: true)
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
