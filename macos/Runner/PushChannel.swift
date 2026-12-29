import Cocoa
import FlutterMacOS
import Security

/// Push registration on the Mac (#5901), over `org.autobutler.quark/push`: the counterpart of
/// `PushBridge` in the iPhone app's `AppDelegate.swift`, answering the same calls. It hands Dart
/// the Mac's device token, and keeps what `NotificationServiceExtension` needs to ask the Quark
/// about a message in a keychain group only the two of them share.
///
/// Only the App Store's build is signed for push (`scripts/macos-package.bash`), so the app reads
/// its own signature to find out, and `isAvailable` says no in every other build.
///
/// The Dart side is `lib/services/push_channel.dart`.
final class PushChannel {
  private let channel: FlutterMethodChannel

  init(messenger: FlutterBinaryMessenger) {
    channel = FlutterMethodChannel(name: "org.autobutler.quark/push", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in self?.answer(call, result) }
  }

  private func answer(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
    switch call.method {
    case "isAvailable":
      result(Self.environment != nil && Self.accessGroup != nil)
    case "registerForRemoteNotifications":
      NSApp.registerForRemoteNotifications()
      result(nil)
    case "saveWakeContext":
      let arguments = call.arguments as? [String: String] ?? [:]
      guard arguments["baseUrl"] != nil, arguments["wakeToken"] != nil,
        let data = try? JSONSerialization.data(withJSONObject: arguments)
      else {
        return result(FlutterError(code: "arguments", message: nil, details: nil))
      }
      save(data, result)
    case "clearWakeContext":
      if let item = Self.item { SecItemDelete(item as CFDictionary) }
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  /// Hands Dart the token Apple gave this Mac.
  func didRegister(deviceToken: Data) {
    channel.invokeMethod(
      "onToken",
      arguments: [
        "token": deviceToken.map { String(format: "%02x", $0) }.joined(),
        "sandbox": Self.environment == "development",
      ])
  }

  private func save(_ data: Data, _ result: FlutterResult) {
    guard var item = Self.item else { return result(nil) }
    SecItemDelete(item as CFDictionary)
    item[kSecValueData as String] = data
    item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
    let status = SecItemAdd(item as CFDictionary, nil)
    result(
      status == errSecSuccess
        ? nil : FlutterError(code: "keychain", message: "SecItemAdd: \(status)", details: nil))
  }

  /// Where the wake context is kept, which `WakeFetchClient` reads.
  private static var item: [String: Any]? {
    guard let accessGroup else { return nil }
    return [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: "org.autobutler.quark.push.wake",
      kSecAttrAccount as String: "active",
      kSecAttrAccessGroup as String: accessGroup,
      kSecUseDataProtectionKeychain as String: true,
    ]
  }

  /// Which of Apple's push servers this build is signed for, or nil for neither.
  private static let environment =
    entitlement("com.apple.developer.aps-environment") as? String

  private static let accessGroup =
    (entitlement("keychain-access-groups") as? [String])?
    .first { $0.hasSuffix(".org.autobutler.quark.push") }

  private static func entitlement(_ name: String) -> Any? {
    guard let task = SecTaskCreateFromSelf(nil) else { return nil }
    return SecTaskCopyValueForEntitlement(task, name as CFString, nil)
  }
}
