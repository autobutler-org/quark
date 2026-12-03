import Flutter
import Network
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    // The device's IANA zone, which the app sends with each calendar event so
    // the Quark steps its occurrences in it (#3732).
    FlutterMethodChannel(
      name: "org.autobutler.quark/time_zone",
      binaryMessenger: engineBridge.applicationRegistrar.messenger()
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
      binaryMessenger: engineBridge.applicationRegistrar.messenger()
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
      binaryMessenger: engineBridge.applicationRegistrar.messenger()
    ).setMethodCallHandler { call, result in
      if call.method == "isMetered" {
        result(NetworkPath.isMetered)
      } else {
        result(FlutterMethodNotImplemented)
      }
    }
    // What phone backup asks the phone (#4162): whether the connection is
    // Wi-Fi, so a Wi-Fi-only backup stays off mobile data, whether it is on
    // a charger, for Only while charging (#4165), and the model, which names
    // the phone's backup folder.
    FlutterMethodChannel(
      name: "org.autobutler.quark/phone",
      binaryMessenger: engineBridge.applicationRegistrar.messenger()
    ).setMethodCallHandler { call, result in
      switch call.method {
      case "isOnWifi":
        PhoneInfo.isOnWifi { result($0) }
      case "isCharging":
        result(PhoneInfo.isCharging)
      case "deviceModel":
        result(UIDevice.current.model)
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

  /// Whether the phone is plugged in: charging, or full and still on the
  /// charger. Battery monitoring is off until something turns it on, and
  /// the state reads unknown until it is.
  static var isCharging: Bool {
    UIDevice.current.isBatteryMonitoringEnabled = true
    let state = UIDevice.current.batteryState
    return state == .charging || state == .full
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
