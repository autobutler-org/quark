import Flutter
import UIKit
import XCTest

@testable import Runner

class RunnerTests: XCTestCase {

  /// The photo cache's folder is marked to stay out of iCloud backup (#4221).
  func testExcludeFromBackupSetsTheAttribute() throws {
    let folder = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }

    try BackupExclusion.exclude(path: folder.path)

    let values = try URL(fileURLWithPath: folder.path)
      .resourceValues(forKeys: [.isExcludedFromBackupKey])
    XCTAssertEqual(values.isExcludedFromBackup, true)
  }

  /// QuickType channel attaches directly to a messenger and detects whether
  /// `PlugIns/CredentialProvider.appex` is embedded (#6029).
  func testQuickTypeChannelRegistrationAndExtensionDetection() throws {
    let fakeAppURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("\(UUID().uuidString).app", isDirectory: true)
    try FileManager.default.createDirectory(at: fakeAppURL, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: fakeAppURL) }

    try PropertyListSerialization.data(
      fromPropertyList: [
        "CFBundleIdentifier": "org.autobutler.quark.test",
        "CFBundlePackageType": "APPL",
      ],
      format: .xml,
      options: 0
    ).write(to: fakeAppURL.appendingPathComponent("Info.plist"))

    let bundleWithoutExtension = try XCTUnwrap(Bundle(url: fakeAppURL))
    XCTAssertFalse(VaultAutofillQuickTypeChannel.isExtensionBundled(in: bundleWithoutExtension))

    let plugInsURL = fakeAppURL.appendingPathComponent("PlugIns/CredentialProvider.appex", isDirectory: true)
    try FileManager.default.createDirectory(at: plugInsURL, withIntermediateDirectories: true)
    XCTAssertTrue(VaultAutofillQuickTypeChannel.isExtensionBundled(in: bundleWithoutExtension))

    let messenger = TestBinaryMessenger()
    VaultAutofillQuickTypeChannel(isExtensionAvailable: { true }).attach(messenger: messenger)
    XCTAssertNotNil(messenger.handlers[VaultAutofillQuickTypeChannel.channelName])

    let client = FlutterMethodChannel(
      name: VaultAutofillQuickTypeChannel.channelName,
      binaryMessenger: messenger
    )
    var decodedReply: Any?
    client.invokeMethod("isExtensionAvailable", arguments: nil) { reply in
      decodedReply = reply
    }
    XCTAssertEqual(decodedReply as? Bool, true)
  }

  /// VoiceRoomChannel answers `audioInputs` and `selectAudioInput` (#5988).
  func testVoiceRoomChannelAudioInputsAndSelection() {
    let messenger = TestBinaryMessenger()
    VoiceRoomChannel.shared.attach(messenger: messenger)
    let client = FlutterMethodChannel(
      name: "org.autobutler.quark/voice_room",
      binaryMessenger: messenger
    )

    var inputsReply: Any?
    client.invokeMethod("audioInputs", arguments: nil) { reply in
      inputsReply = reply
    }
    XCTAssertNotNil(inputsReply as? [[String: Any]])

    var clearReply: Any? = "unset"
    client.invokeMethod("selectAudioInput", arguments: ["deviceId": NSNull()]) { reply in
      clearReply = reply
    }
    XCTAssertFalse(clearReply is FlutterError)

    var missingReply: Any?
    client.invokeMethod("selectAudioInput", arguments: ["deviceId": "no-such-microphone"]) {
      reply in
      missingReply = reply
    }
    XCTAssertEqual((missingReply as? FlutterError)?.code, "missing")
  }

}

private final class TestBinaryMessenger: NSObject, FlutterBinaryMessenger {
  var handlers: [String: FlutterBinaryMessageHandler] = [:]
  private var nextConnection: FlutterBinaryMessengerConnection = 1

  func send(onChannel channel: String, message: Data?) {}

  func send(
    onChannel channel: String,
    message: Data?,
    binaryReply callback: FlutterBinaryReply? = nil
  ) {
    if let handler = handlers[channel] {
      handler(message) { reply in callback?(reply) }
    } else {
      callback?(nil)
    }
  }

  func setMessageHandlerOnChannel(
    _ channel: String,
    binaryMessageHandler handler: FlutterBinaryMessageHandler? = nil
  ) -> FlutterBinaryMessengerConnection {
    if let handler {
      handlers[channel] = handler
    } else {
      handlers.removeValue(forKey: channel)
    }
    defer { nextConnection += 1 }
    return nextConnection
  }

  func cleanUpConnection(_ connection: FlutterBinaryMessengerConnection) {}
}
