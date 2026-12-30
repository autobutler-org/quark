import AVFoundation
import BackgroundTasks
import CoreMotion
import Flutter
import Network
import Security
import UIKit
import UserNotifications

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    // iOS requires background tasks to be registered before launch finishes
    // (#4164, #5524).
    PhoneBackupBackground.shared.register()
    NotificationSyncBackground.shared.register()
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
    // Native UIImageView platform view that renders HDR gain maps on iOS 17+ (#4502).
    engineBridge.applicationRegistrar.register(
      HdrPhotoViewFactory(),
      withId: "org.autobutler.quark/hdr_photo_view")
    PhoneBackupBackground.shared.attach(messenger: messenger, isApp: true)
    NotificationSyncBackground.shared.attach(messenger: messenger, isApp: true)
    PushBridge.shared.attach(messenger: messenger)
    LocalAlerts.shared.attach(messenger: messenger)
    PhoneCalendarChannel.shared.attach(messenger: messenger)
    GyroscopeChannel.shared.attach(messenger: messenger)
    ScreenBrightnessChannel.shared.attach(messenger: messenger)
    // A video in the system's own small window (#5841).
    PictureInPictureChannel.shared.attach(messenger: messenger)
    // A voice room with the phone locked or another app open (#5942).
    VoiceRoomChannel.shared.attach(messenger: messenger)
    AudioPeaks.attach(messenger: messenger)
    VaultKeystoreChannel.attach(messenger: messenger)
    // Opt-in QuickType suggestions (#3599): bound dynamically so CI stays green
    // until VaultAutofillQuickTypeChannel.swift is added to the Runner target
    // in Xcode alongside Runner.entitlements (#3662).
    if let quickTypeClass = NSClassFromString("QuarkVaultAutofillQuickTypeChannel")
      as? NSObject.Type
    {
      let quickTypeChannel = quickTypeClass.init()
      let attachSelector = NSSelectorFromString("attachWithMessenger:")
      if quickTypeChannel.responds(to: attachSelector) {
        _ = quickTypeChannel.perform(attachSelector, with: messenger)
      }
    }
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

  /// Forwards the APNs device token to Dart for zero-knowledge wake registration (#5526).
  override func application(
    _ application: UIApplication,
    didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data
  ) {
    PushBridge.shared.didRegister(deviceToken: deviceToken)
  }

  /// APNs registration fails cleanly in builds whose provisioning profile does
  /// not yet include Push Notifications; periodic background sync still runs.
  override func application(
    _ application: UIApplication,
    didFailToRegisterForRemoteNotificationsWithError error: Error
  ) {
    NSLog("[PushBridge] Remote notification registration unavailable: \(error.localizedDescription)")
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
    // Originals only in iCloud, for phone backup (#5570).
    PhoneICloudDownloads.shared.attach(messenger: messenger)
    // Whether the active display supports extended dynamic range for HDR photos (#4502).
    FlutterMethodChannel(
      name: "org.autobutler.quark/hdr_photo",
      binaryMessenger: messenger
    ).setMethodCallHandler { call, result in
      switch call.method {
      case "screenShowsHdr":
        result(HdrPhotoDisplay.screenShowsHdr)
      case "setHdrMode":
        // Window-level HDR mode is Android-only; iOS configures dynamic range per UIImageView.
        result(nil)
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
/// its path, as it does the connect QR code (#2345). `showChat` shows a chat
/// alert at once instead (#2427).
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
        // A date on the phone's calendar rather than a delay, so a change of
        // clock or zone before then still shows it at that time.
        let date = Date(timeIntervalSince1970: Double(at) / 1000)
        let trigger = UNCalendarNotificationTrigger(
          dateMatching: Calendar.current.dateComponents(
            [.year, .month, .day, .hour, .minute, .second], from: date),
          repeats: false)
        LocalAlerts.add(id: id, args: args, trigger: trigger, result: result)
      case "showChat", "showNotification":
        guard let id = args["id"] as? Int else {
          result(FlutterError(code: "bad_args", message: "id", details: nil))
          return
        }
        LocalAlerts.add(id: id, args: args, trigger: nil, result: result)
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

  /// Hands iOS the alert in [args] to show when [trigger] says, or at once
  /// without one.
  private static func add(
    id: Int, args: [String: Any], trigger: UNNotificationTrigger?,
    result: @escaping FlutterResult
  ) {
    let content = UNMutableNotificationContent()
    content.title = args["title"] as? String ?? ""
    content.body = args["body"] as? String ?? ""
    content.sound = .default
    content.userInfo = ["link": args["link"] as? String ?? ""]
    UNUserNotificationCenter.current().add(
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

/// Periodic background notification sync on iOS (#5524) using BGAppRefreshTask,
/// the counterpart of `NotificationSyncBackground.kt` on channel
/// `org.autobutler.quark/notification_sync`.
final class NotificationSyncBackground: NSObject {
  static let shared = NotificationSyncBackground()
  static let refreshTask = "org.autobutler.quark.notifications-refresh"

  private static let channelName = "org.autobutler.quark/notification_sync"
  private static let scheduleKey = "notificationSync.background.enabled"

  private var ready: FlutterMethodChannel?
  private var readyIsApp = false
  private var headlessChannel: FlutterMethodChannel?
  private var headless: FlutterEngine?
  private var wakes: [Wake] = []
  private var queued: [Wake] = []

  private final class Wake {
    let task: BGTask
    private var done = false

    init(task: BGTask) {
      self.task = task
    }

    func complete(_ success: Bool) {
      if done { return }
      done = true
      task.setTaskCompleted(success: success)
    }

    var isDone: Bool { done }
  }

  /// Registers the app-refresh task before launch finishes.
  func register() {
    BGTaskScheduler.shared.register(forTaskWithIdentifier: Self.refreshTask, using: .main) {
      self.handle($0)
    }
  }

  /// Listens on [messenger]'s channel. [isApp] is true for the app's own engine.
  func attach(messenger: FlutterBinaryMessenger, isApp: Bool) {
    let channel = FlutterMethodChannel(name: Self.channelName, binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      self?.handle(call, result: result, channel: channel, isApp: isApp)
    }
  }

  private func handle(
    _ call: FlutterMethodCall, result: @escaping FlutterResult,
    channel: FlutterMethodChannel, isApp: Bool
  ) {
    let args = call.arguments as? [String: Any] ?? [:]
    switch call.method {
    case "ready":
      if isApp {
        if !readyIsApp { headlessChannel?.invokeMethod("stop", arguments: nil) }
        ready = channel
        readyIsApp = true
      } else if !readyIsApp {
        ready = channel
      }
      result(nil)
      flush()
    case "schedule":
      let enabled = args["enabled"] as? Bool ?? false
      UserDefaults.standard.set(enabled, forKey: Self.scheduleKey)
      schedule()
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func schedule() {
    let scheduler = BGTaskScheduler.shared
    guard UserDefaults.standard.bool(forKey: Self.scheduleKey) else {
      scheduler.cancel(taskRequestWithIdentifier: Self.refreshTask)
      return
    }
    let request = BGAppRefreshTaskRequest(identifier: Self.refreshTask)
    request.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
    do {
      try scheduler.submit(request)
    } catch {
      NSLog("[NotificationSyncBackground] Cannot schedule \(request.identifier): \(error)")
    }
  }

  private func handle(_ task: BGTask) {
    let wake = Wake(task: task)
    wakes.append(wake)
    task.expirationHandler = { [weak self] in
      DispatchQueue.main.async {
        guard let self else { return }
        if let index = self.queued.firstIndex(where: { $0 === wake }) {
          self.queued.remove(at: index)
          self.finished(wake, success: false)
        } else {
          self.ready?.invokeMethod("stop", arguments: nil)
        }
      }
    }
    queued.append(wake)
    if ready == nil && headless == nil { startHeadless() }
    flush()
  }

  private func flush() {
    guard let channel = ready else { return }
    let sending = queued
    queued = []
    for wake in sending {
      channel.invokeMethod("wake", arguments: nil) { [weak self] answer in
        self?.finished(wake, success: answer as? Bool ?? false)
      }
    }
  }

  private func finished(_ wake: Wake, success: Bool) {
    wake.complete(success)
    wakes.removeAll { $0.isDone }
    schedule()
    if wakes.isEmpty, let engine = headless {
      if !readyIsApp { ready = nil }
      headless = nil
      headlessChannel = nil
      engine.destroyContext()
    }
  }

  private func startHeadless() {
    let engine = FlutterEngine(
      name: "notification_sync", project: nil, allowHeadlessExecution: true)
    guard engine.run(withEntrypoint: "notificationSyncBackgroundMain") else {
      NSLog("[NotificationSyncBackground] The background engine did not start")
      for wake in queued { finished(wake, success: false) }
      queued = []
      return
    }
    GeneratedPluginRegistrant.register(with: engine)
    AppChannels.register(messenger: engine.binaryMessenger)
    LocalAlerts.shared.attach(messenger: engine.binaryMessenger)
    let channel = FlutterMethodChannel(
      name: Self.channelName, binaryMessenger: engine.binaryMessenger)
    channel.setMethodCallHandler { [weak self] call, result in
      self?.handle(call, result: result, channel: channel, isApp: false)
    }
    headless = engine
    headlessChannel = channel
  }
}

/// Bridges iOS APNs registration and isolated wake-context Keychain storage to
/// Dart on `org.autobutler.quark/push` (#5526).
///
/// Only the narrow read-only wake secret, Quark URL, and optional TLS cert pin
/// are written here — never full session tokens, chat keys, or vault keys.
final class PushBridge: NSObject {
  static let shared = PushBridge()

  private static let channelName = "org.autobutler.quark/push"
  private static let keychainService = "org.autobutler.quark.push.wake"
  private static let keychainAccount = "active"
  private static let pushAccessGroupSuffix = "org.autobutler.quark.push"

  private var channel: FlutterMethodChannel?
  private var pendingTokenHex: String?

  func attach(messenger: FlutterBinaryMessenger) {
    let ch = FlutterMethodChannel(name: Self.channelName, binaryMessenger: messenger)
    ch.setMethodCallHandler { [weak self] call, result in
      self?.handle(call, result: result)
    }
    channel = ch
    if let token = pendingTokenHex {
      pendingTokenHex = nil
      sendToken(token)
    }
  }

  func didRegister(deviceToken: Data) {
    let hex = deviceToken.map { String(format: "%02x", $0) }.joined()
    if channel == nil {
      pendingTokenHex = hex
      return
    }
    sendToken(hex)
  }

  private func sendToken(_ hex: String) {
    // APS_ENVIRONMENT, the build setting aps-environment is signed with.
    let sandbox =
      Bundle.main.object(forInfoDictionaryKey: "APSEnvironment") as? String == "development"
    DispatchQueue.main.async {
      self.channel?.invokeMethod("onToken", arguments: ["token": hex, "sandbox": sandbox])
    }
  }

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any] ?? [:]
    switch call.method {
    case "registerForRemoteNotifications":
      DispatchQueue.main.async {
        UIApplication.shared.registerForRemoteNotifications()
        result(nil)
      }
    case "saveWakeContext":
      guard let baseUrl = args["baseUrl"] as? String,
        let wakeToken = args["wakeToken"] as? String
      else {
        result(FlutterError(code: "bad_args", message: "baseUrl and wakeToken", details: nil))
        return
      }
      var payload: [String: String] = ["baseUrl": baseUrl, "wakeToken": wakeToken]
      if let pin = args["pinnedCertSha256"] as? String, !pin.isEmpty {
        payload["pinnedCertSha256"] = pin
      }
      guard let data = try? JSONSerialization.data(withJSONObject: payload) else {
        result(FlutterError(code: "encode_failed", message: "json encode", details: nil))
        return
      }
      saveKeychainData(data)
      result(nil)
    case "clearWakeContext":
      deleteKeychainData()
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func sharedAccessGroup() -> String? {
    guard let prefix = Bundle.main.object(forInfoDictionaryKey: "AppIdentifierPrefix") as? String,
      !prefix.isEmpty,
      !prefix.contains("$(")
    else {
      return nil
    }
    return prefix + Self.pushAccessGroupSuffix
  }

  private func baseQuery(accessGroup: String?) -> [String: Any] {
    var query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: Self.keychainService,
      kSecAttrAccount as String: Self.keychainAccount,
    ]
    if let group = accessGroup {
      query[kSecAttrAccessGroup as String] = group
    }
    return query
  }

  private func saveKeychainData(_ data: Data) {
    let group = sharedAccessGroup()
    deleteKeychainData()
    var addQuery = baseQuery(accessGroup: group)
    addQuery[kSecValueData as String] = data
    addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
    let status = SecItemAdd(addQuery as CFDictionary, nil)
    if status == errSecMissingEntitlement && group != nil {
      // Fall back to default access group in builds before portal entitlements are wired.
      var fallback = baseQuery(accessGroup: nil)
      fallback[kSecValueData as String] = data
      fallback[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
      _ = SecItemAdd(fallback as CFDictionary, nil)
    }
  }

  private func deleteKeychainData() {
    if let group = sharedAccessGroup() {
      _ = SecItemDelete(baseQuery(accessGroup: group) as CFDictionary)
    }
    _ = SecItemDelete(baseQuery(accessGroup: nil) as CFDictionary)
  }
}

/// Checks whether the active iOS display can render extended dynamic range (#4502).
enum HdrPhotoDisplay {
  static var screenShowsHdr: Bool {
    guard #available(iOS 17.0, *) else { return false }
    let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    let screen =
      scenes.first { $0.activationState == .foregroundActive }?.screen
      ?? scenes.first?.screen
      ?? UIScreen.main
    return screen.potentialEDRHeadroom > 1.0
  }
}

/// Creates native UIImageView platform views that apply HDR gain maps on iOS 17+ (#4502).
final class HdrPhotoViewFactory: NSObject, FlutterPlatformViewFactory {
  func create(
    withFrame frame: CGRect,
    viewIdentifier viewId: Int64,
    arguments args: Any?
  ) -> FlutterPlatformView {
    HdrPhotoPlatformView(frame: frame, arguments: args)
  }

  func createArgsCodec() -> FlutterMessageCodec & NSObjectProtocol {
    FlutterStandardMessageCodec.sharedInstance()
  }
}

/// Hosts a non-interactive UIImageView configured for high dynamic range, decoding
/// the photo's original bytes asynchronously so Flutter's SDR image stays visible
/// until the HDR image is ready (#4502).
final class HdrPhotoPlatformView: NSObject, FlutterPlatformView {
  private let imageView: UIImageView

  init(frame: CGRect, arguments args: Any?) {
    let view = UIImageView(frame: frame)
    view.contentMode = .scaleAspectFit
    view.isUserInteractionEnabled = false
    view.clipsToBounds = true
    view.backgroundColor = .clear
    view.isHidden = true
    if #available(iOS 17.0, *) {
      view.preferredImageDynamicRange = .high
    }
    self.imageView = view
    super.init()

    guard
      let params = args as? [String: Any],
      let typedData = params["bytes"] as? FlutterStandardTypedData
    else {
      return
    }
    let data = typedData.data
    DispatchQueue.global(qos: .userInitiated).async { [weak view] in
      guard let image = UIImage(data: data) else { return }
      DispatchQueue.main.async {
        guard let view = view else { return }
        view.image = image
        view.isHidden = false
      }
    }
  }

  func view() -> UIView {
    imageView
  }
}

/// Streams the phone's gyroscope for moving the phone to look around in a
/// panorama or a 360 photo (#4506), on `org.autobutler.quark/gyroscope` and
/// `org.autobutler.quark/gyroscope/events`.
final class GyroscopeChannel: NSObject, FlutterStreamHandler {
  static let shared = GyroscopeChannel()

  private let motionManager = CMMotionManager()

  /// Answers availability and streams rotation rates on [messenger].
  func attach(messenger: FlutterBinaryMessenger) {
    FlutterMethodChannel(
      name: "org.autobutler.quark/gyroscope",
      binaryMessenger: messenger
    ).setMethodCallHandler { [weak self] call, result in
      if call.method == "isAvailable" {
        result(self?.motionManager.isGyroAvailable ?? false)
      } else {
        result(FlutterMethodNotImplemented)
      }
    }
    FlutterEventChannel(
      name: "org.autobutler.quark/gyroscope/events",
      binaryMessenger: messenger
    ).setStreamHandler(self)
  }

  func onListen(
    withArguments arguments: Any?,
    eventSink events: @escaping FlutterEventSink
  ) -> FlutterError? {
    guard motionManager.isGyroAvailable else {
      events(FlutterEndOfEventStream)
      return nil
    }
    motionManager.stopGyroUpdates()
    motionManager.gyroUpdateInterval = 1.0 / 60.0
    motionManager.startGyroUpdates(to: .main) { data, error in
      if let error = error {
        events(
          FlutterError(
            code: "gyroscope_error", message: error.localizedDescription, details: nil))
        return
      }
      guard let data = data else { return }
      events([
        data.rotationRate.x,
        data.rotationRate.y,
        data.rotationRate.z,
        data.timestamp,
      ])
    }
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    motionManager.stopGyroUpdates()
    return nil
  }
}

/// App-window screen brightness control for the EPUB and PDF readers (#5482),
/// on `org.autobutler.quark/screen_brightness` and
/// `org.autobutler.quark/screen_brightness/events`.
///
/// Snapshots the active `UIWindowScene` screen brightness before applying an
/// in-reader override clamped to `[0.05, 1.0]`, restores it whenever the
/// reader closes, the app resigns active, or the app terminates, re-applies it
/// on returning active while a reader remains mounted, and treats manual
/// Control Center brightness adjustments (`brightnessDidChangeNotification`)
/// as the user taking over back to Match device.
final class ScreenBrightnessChannel: NSObject, FlutterStreamHandler {
  static let shared = ScreenBrightnessChannel()

  private static let minBrightness: CGFloat = 0.05
  private static let maxBrightness: CGFloat = 1.0
  private static let changeTolerance: CGFloat = 0.015

  private var observersInstalled = false
  private var savedSystemBrightness: CGFloat?
  private var activeOverride: CGFloat?
  private var lastAppliedBrightness: CGFloat?
  private var isApplying = false
  private var eventSink: FlutterEventSink?

  private var activeScreen: UIScreen {
    let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    return scenes.first { $0.activationState == .foregroundActive }?.screen
      ?? scenes.first?.screen
      ?? UIScreen.main
  }

  func attach(messenger: FlutterBinaryMessenger) {
    installObserversIfNeeded()
    FlutterMethodChannel(
      name: "org.autobutler.quark/screen_brightness",
      binaryMessenger: messenger
    ).setMethodCallHandler { [weak self] call, result in
      switch call.method {
      case "getSystemBrightness":
        result(self?.currentSystemBrightness() ?? 0.55)
      case "setBrightness":
        guard
          let args = call.arguments as? [String: Any],
          let raw = args["brightness"] as? NSNumber
        else {
          result(
            FlutterError(code: "bad_args", message: "brightness is required", details: nil))
          return
        }
        self?.setBrightness(CGFloat(raw.doubleValue))
        result(nil)
      case "suspendBrightness":
        self?.suspendBrightness()
        result(nil)
      case "resetBrightness":
        self?.resetBrightness()
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    FlutterEventChannel(
      name: "org.autobutler.quark/screen_brightness/events",
      binaryMessenger: messenger
    ).setStreamHandler(self)
  }

  func onListen(
    withArguments arguments: Any?,
    eventSink events: @escaping FlutterEventSink
  ) -> FlutterError? {
    eventSink = events
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    eventSink = nil
    return nil
  }

  private func installObserversIfNeeded() {
    guard !observersInstalled else { return }
    observersInstalled = true
    let center = NotificationCenter.default
    center.addObserver(
      self,
      selector: #selector(handleWillResignActive),
      name: UIApplication.willResignActiveNotification,
      object: nil)
    center.addObserver(
      self,
      selector: #selector(handleDidBecomeActive),
      name: UIApplication.didBecomeActiveNotification,
      object: nil)
    center.addObserver(
      self,
      selector: #selector(handleWillTerminate),
      name: UIApplication.willTerminateNotification,
      object: nil)
    center.addObserver(
      self,
      selector: #selector(handleScreenBrightnessDidChange),
      name: UIScreen.brightnessDidChangeNotification,
      object: nil)
  }

  private static func clamp(_ value: CGFloat) -> CGFloat {
    min(max(value, minBrightness), maxBrightness)
  }

  private func currentSystemBrightness() -> Double {
    let base = savedSystemBrightness ?? activeScreen.brightness
    return Double(Self.clamp(base))
  }

  private func applyToScreen(_ value: CGFloat) {
    let clamped = Self.clamp(value)
    lastAppliedBrightness = clamped
    isApplying = true
    activeScreen.brightness = clamped
    isApplying = false
  }

  private func setBrightness(_ value: CGFloat) {
    let target = Self.clamp(value)
    if savedSystemBrightness == nil {
      savedSystemBrightness = activeScreen.brightness
    }
    activeOverride = target
    if UIApplication.shared.applicationState == .active {
      applyToScreen(target)
    }
  }

  private func suspendBrightness() {
    guard let saved = savedSystemBrightness else { return }
    applyToScreen(saved)
  }

  private func resetBrightness() {
    activeOverride = nil
    if let saved = savedSystemBrightness {
      savedSystemBrightness = nil
      applyToScreen(saved)
    }
    lastAppliedBrightness = nil
  }

  @objc private func handleWillResignActive() {
    suspendBrightness()
  }

  @objc private func handleDidBecomeActive() {
    guard let target = activeOverride else { return }
    if savedSystemBrightness == nil {
      savedSystemBrightness = activeScreen.brightness
    }
    applyToScreen(target)
  }

  @objc private func handleWillTerminate() {
    resetBrightness()
  }

  @objc private func handleScreenBrightnessDidChange() {
    if isApplying { return }
    guard activeOverride != nil || savedSystemBrightness != nil else { return }
    let current = activeScreen.brightness
    if let expected = lastAppliedBrightness, abs(current - expected) <= Self.changeTolerance {
      return
    }
    activeOverride = nil
    savedSystemBrightness = nil
    lastAppliedBrightness = nil
    eventSink?(Double(Self.clamp(current)))
  }
}

/// Measures a recording's waveform with the system's decoder (#4929), on
/// `org.autobutler.quark/audio_peaks`: one byte for each hundredth of a
/// second, the loudest sample in it from 0 to 255, or nil for a file
/// AVAudioFile cannot read.
enum AudioPeaks {
  private static let queue = DispatchQueue(
    label: "org.autobutler.quark.audio_peaks", qos: .userInitiated)
  private static let windowsPerSecond = 100.0

  static func attach(messenger: FlutterBinaryMessenger) {
    FlutterMethodChannel(
      name: "org.autobutler.quark/audio_peaks",
      binaryMessenger: messenger
    ).setMethodCallHandler { call, result in
      guard call.method == "measure" else {
        result(FlutterMethodNotImplemented)
        return
      }
      guard let args = call.arguments as? [String: Any], let path = args["path"] as? String else {
        result(FlutterError(code: "bad_args", message: "path is required", details: nil))
        return
      }
      queue.async {
        let windows = try? measure(URL(fileURLWithPath: path))
        DispatchQueue.main.async {
          result(windows.map { FlutterStandardTypedData(bytes: $0) })
        }
      }
    }
  }

  private static func measure(_ url: URL) throws -> Data? {
    let file = try AVAudioFile(forReading: url)
    let format = file.processingFormat
    guard
      let buffer = AVAudioPCMBuffer(
        pcmFormat: format, frameCapacity: AVAudioFrameCount(format.sampleRate))
    else { return nil }
    let windowFrames = max(1, Int(format.sampleRate / windowsPerSecond))
    var windows = Data()
    var loudest: Float = 0
    var framesInWindow = 0
    while file.framePosition < file.length {
      try file.read(into: buffer)
      guard buffer.frameLength > 0, let channels = buffer.floatChannelData else { break }
      for frame in 0..<Int(buffer.frameLength) {
        for channel in 0..<Int(format.channelCount) {
          loudest = max(loudest, abs(channels[channel][frame]))
        }
        framesInWindow += 1
        if framesInWindow == windowFrames {
          windows.append(byte(loudest))
          loudest = 0
          framesInWindow = 0
        }
      }
    }
    if framesInWindow > 0 {
      windows.append(byte(loudest))
    }
    return windows.isEmpty ? nil : windows
  }

  private static func byte(_ peak: Float) -> UInt8 {
    UInt8((min(peak, 1) * 255).rounded())
  }
}
