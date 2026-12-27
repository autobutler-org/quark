import Cocoa
import FlutterMacOS
import IOKit.ps
import Network
import ServiceManagement

/// What folder backup asks of the Mac (#5683), over `org.autobutler.quark/computer`: access to the
/// folders the person chose, the network and the battery, the window, and starting at login.
///
/// The Dart side is `lib/services/computer_folder_access.dart` and the `_macos.dart` files beside it.
final class ComputerBackupChannel {
  private let channel: FlutterMethodChannel
  private weak var window: NSWindow?
  private let conditions = ComputerConditions()

  init(messenger: FlutterBinaryMessenger, window: NSWindow) {
    self.window = window
    channel = FlutterMethodChannel(
      name: "org.autobutler.quark/computer", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in self?.answer(call, result) }
    conditions.onChange = { [weak self] in self?.channel.invokeMethod("conditions", arguments: $0) }
    conditions.onWake = { [weak self] in self?.channel.invokeMethod("woke", arguments: nil) }
  }

  private func answer(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
    do {
      switch call.method {
      case "bookmarkFolder":
        result(try FolderAccess.bookmark(call.arguments as? String ?? ""))
      case "openFolder":
        let arguments = call.arguments as? [String: Any]
        guard let path = arguments?["path"] as? String,
          let bookmark = arguments?["bookmark"] as? FlutterStandardTypedData
        else { return result(FlutterError(code: "arguments", message: nil, details: nil)) }
        result(FolderAccess.open(path, bookmark: bookmark.data))
      case "mounts":
        result(FolderAccess.mounts())
      case "conditions":
        conditions.read { result($0) }
      case "setStartsAtLogin":
        try LoginItem.set(call.arguments as? Bool ?? false)
        result(nil)
      case "hideWindow":
        let isClosing = (NSApp.delegate as? AppDelegate)?.isClosingWindow ?? false
        // Not orderOut, which leaves the empty space of a full-screen window behind.
        if isClosing { window?.close() }
        result(isClosing)
      case "showWindow":
        (NSApp.delegate as? AppDelegate)?.showWindow()
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    } catch {
      result(FlutterError(code: call.method, message: error.localizedDescription, details: nil))
    }
  }
}

/// Folders the sandbox lets the app read only because the person chose them. That lasts until the
/// app exits, and a security-scoped bookmark brings it back.
enum FolderAccess {
  /// Something to open the folder at `path` with after a restart. For reading only: backup never
  /// writes to the computer.
  static func bookmark(_ path: String) throws -> FlutterStandardTypedData {
    let data = try URL(fileURLWithPath: path, isDirectory: true).bookmarkData(
      options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess])
    return FlutterStandardTypedData(bytes: data)
  }

  /// Opens the folder at `path` until the app exits. Answers a new bookmark when macOS says the old
  /// one is out of date, and nil otherwise, also when the folder could not be opened: reading it
  /// shows that.
  static func open(_ path: String, bookmark: Data) -> FlutterStandardTypedData? {
    var isStale = false
    guard
      let url = try? URL(
        resolvingBookmarkData: bookmark, options: [.withSecurityScope, .withoutUI, .withoutMounting],
        bookmarkDataIsStale: &isStale),
      url.startAccessingSecurityScopedResource()
    else { return nil }
    // A bookmark follows a folder that was moved or renamed, which is no longer the one that was
    // added.
    guard let real = realpath(url.path, nil) else {
      url.stopAccessingSecurityScopedResource()
      return nil
    }
    defer { free(real) }
    guard String(cString: real) == path else {
      url.stopAccessingSecurityScopedResource()
      return nil
    }
    return isStale ? try? self.bookmark(path) : nil
  }

  /// Every mounted drive, written as Linux writes `/proc/self/mounts`, which is what
  /// `networkMounts` in `computer_backup_rules.dart` reads.
  static func mounts() -> String {
    var list: UnsafeMutablePointer<statfs>?
    let count = Int(getmntinfo(&list, MNT_NOWAIT))
    guard let list, count > 0 else { return "" }
    return UnsafeBufferPointer(start: list, count: count).map { mount in
      let fields = [text(mount.f_mntfromname), text(mount.f_mntonname), text(mount.f_fstypename)]
      return fields.map(escaped).joined(separator: " ") + " rw 0 0"
    }.joined(separator: "\n")
  }

  private static func text<T>(_ characters: T) -> String {
    withUnsafeBytes(of: characters) { bytes in
      String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
    }
  }

  private static func escaped(_ field: String) -> String {
    [("\\", "\\134"), (" ", "\\040"), ("\t", "\\011"), ("\n", "\\012")].reduce(field) {
      $0.replacingOccurrences(of: $1.0, with: $1.1)
    }
  }
}

/// The network, the battery and sleep. Listens from the first question on.
final class ComputerConditions {
  var onChange: ([String: Any?]) -> Void = { _ in }
  var onWake: () -> Void = {}

  private var monitor: NWPathMonitor?
  private var path: NWPath?
  private var waiting: [([String: Any?]) -> Void] = []

  /// Answers once the network is known, which is a moment after the first question.
  func read(_ done: @escaping ([String: Any?]) -> Void) {
    if path != nil { return done(current) }
    waiting.append(done)
    if monitor == nil { listen() }
  }

  private var current: [String: Any?] {
    [
      // Expensive is a phone's hotspot, constrained is Low Data Mode.
      "isMetered": path.map { $0.status == .satisfied && ($0.isExpensive || $0.isConstrained) }
        ?? false,
      "isLowPowerMode": ProcessInfo.processInfo.isLowPowerModeEnabled,
      "batteryPercent": Self.batteryPercent,
    ]
  }

  private func listen() {
    let monitor = NWPathMonitor()
    monitor.pathUpdateHandler = { [weak self] path in
      guard let self else { return }
      self.path = path
      self.waiting.forEach { $0(self.current) }
      self.waiting = []
      self.changed()
    }
    monitor.start(queue: .main)
    self.monitor = monitor

    NotificationCenter.default.addObserver(
      forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main
    ) { [weak self] _ in self?.changed() }
    NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
    ) { [weak self] _ in self?.onWake() }
    let context = Unmanaged.passUnretained(self).toOpaque()
    if let source = IOPSNotificationCreateRunLoopSource(
      { context in
        guard let context else { return }
        Unmanaged<ComputerConditions>.fromOpaque(context).takeUnretainedValue().changed()
      }, context)?.takeRetainedValue()
    {
      CFRunLoopAddSource(CFRunLoopGetMain(), source, .defaultMode)
    }
  }

  private func changed() { onChange(current) }

  /// How full the battery is while the Mac runs on it. Nil on power, and on a Mac without one.
  private static var batteryPercent: Int? {
    guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
      let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef]
    else { return nil }
    for source in sources {
      guard
        let about = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue()
          as? [String: Any],
        about[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
        about[kIOPSPowerSourceStateKey] as? String == kIOPSBatteryPowerValue,
        let left = about[kIOPSCurrentCapacityKey] as? Int,
        let full = about[kIOPSMaxCapacityKey] as? Int, full > 0
      else { continue }
      return left * 100 / full
    }
    return nil
  }
}

/// Starting Quark when the person logs in, without a window.
enum LoginItem {
  /// Set while Quark itself asked to be started. A person can also add it to their login items by
  /// hand, and then it opens as usual and is left there.
  private static let key = "startsHiddenAtLogin"

  static func set(_ starts: Bool) throws {
    guard #available(macOS 13.0, *) else { return }
    let service = SMAppService.mainApp
    if starts {
      // One that needs approval was turned off in System Settings, which is the person's to undo.
      if service.status != .enabled && service.status != .requiresApproval {
        try service.register()
      }
      UserDefaults.standard.set(true, forKey: key)
    } else if UserDefaults.standard.bool(forKey: key) {
      if service.status != .notRegistered { try service.unregister() }
      UserDefaults.standard.removeObject(forKey: key)
    }
  }

  /// Whether the app is being started by that login item. Known only while the app finishes
  /// launching.
  static var isStarting: Bool {
    guard UserDefaults.standard.bool(forKey: key),
      let event = NSAppleEventManager.shared().currentAppleEvent
    else { return false }
    return event.eventID == kAEOpenApplication
      && event.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue
        == keyAELaunchedAsLogInItem
  }
}
