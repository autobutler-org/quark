import AVFoundation
import Flutter
import UIKit

/// Keeps a chat voice room going with the iPhone locked or another app open
/// (#5942), on the `org.autobutler.quark/voice_room` channel.
/// `lib/services/chat_room_device_phone.dart` is the other side.
///
/// LiveKit sets up the audio session before `show`. From then until `stop`
/// this plays silence into it: the `audio` background mode keeps an app
/// running only while it plays, and a room where nobody talks, or that is
/// reconnecting, plays nothing. It also tells the app of phone calls and of
/// headphones.
///
/// Main queue only.
final class VoiceRoomChannel: NSObject {
  static let shared = VoiceRoomChannel()

  private static let headsets: Set<AVAudioSession.Port> = [
    .headphones, .headsetMic, .bluetoothHFP, .bluetoothA2DP, .bluetoothLE, .usbAudio,
  ]
  private static let bluetoothInputs: Set<AVAudioSession.Port> = [
    .bluetoothHFP, .bluetoothLE,
  ]

  private var channel: FlutterMethodChannel?
  private var silence: AVAudioPlayer?
  private var isActive = false
  private var isInterrupted = false
  private var hasHeadset = false

  func attach(messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(
      name: "org.autobutler.quark/voice_room", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      switch call.method {
      case "show":
        self?.start()
        result(nil)
      case "stop":
        self?.stop()
        result(nil)
      case "audioInputs":
        result(Self.audioInputs())
      case "selectAudioInput":
        let args = call.arguments as? [String: Any]
        Self.selectAudioInput(deviceId: args?["deviceId"] as? String, result: result)
      case "requestCameraPermission":
        Self.requestCameraPermission(result: result)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    self.channel = channel
  }

  private static func audioInputs() -> [[String: Any]] {
    (AVAudioSession.sharedInstance().availableInputs ?? []).map { port in
      [
        "id": port.uid,
        "name": port.portName,
        "isBluetooth": bluetoothInputs.contains(port.portType),
      ]
    }
  }

  private static func selectAudioInput(deviceId: String?, result: FlutterResult) {
    let session = AVAudioSession.sharedInstance()
    let port: AVAudioSessionPortDescription?
    if let deviceId {
      guard let match = session.availableInputs?.first(where: { $0.uid == deviceId }) else {
        result(FlutterError(code: "missing", message: "No such microphone", details: nil))
        return
      }
      port = match
    } else {
      port = nil
    }
    do {
      try session.setPreferredInput(port)
      result(nil)
    } catch {
      result(FlutterError(code: "failed", message: error.localizedDescription, details: nil))
    }
  }

  private static func requestCameraPermission(result: @escaping FlutterResult) {
    switch AVCaptureDevice.authorizationStatus(for: .video) {
    case .authorized:
      result(true)
    case .notDetermined:
      AVCaptureDevice.requestAccess(for: .video) { granted in
        DispatchQueue.main.async { result(granted) }
      }
    case .denied, .restricted:
      result(false)
    @unknown default:
      result(false)
    }
  }

  private func start() {
    guard !isActive else { return }
    isActive = true
    let center = NotificationCenter.default
    let session = AVAudioSession.sharedInstance()
    center.addObserver(
      self, selector: #selector(onInterruption),
      name: AVAudioSession.interruptionNotification, object: session)
    center.addObserver(
      self, selector: #selector(onRoute),
      name: AVAudioSession.routeChangeNotification, object: session)
    center.addObserver(
      self, selector: #selector(onForeground),
      name: UIApplication.didBecomeActiveNotification, object: nil)
    silence = try? AVAudioPlayer(data: Self.silentSound)
    silence?.numberOfLoops = -1
    silence?.play()
    tellOutputs(keepsHeadset: false)
  }

  private func stop() {
    guard isActive else { return }
    isActive = false
    isInterrupted = false
    hasHeadset = false
    NotificationCenter.default.removeObserver(self)
    silence?.stop()
    silence = nil
    try? AVAudioSession.sharedInstance().setPreferredInput(nil)
  }

  // The session tells of both from a queue of its own.
  @objc private func onInterruption(_ notification: Notification) {
    guard let raw = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
      let type = AVAudioSession.InterruptionType(rawValue: raw)
    else { return }
    DispatchQueue.main.async {
      guard self.isActive else { return }
      switch type {
      case .began:
        self.isInterrupted = true
        self.tellInterrupted()
      case .ended:
        self.resume()
      @unknown default:
        break
      }
    }
  }

  /// iOS does not promise to say that a call ended, so this tries when the app
  /// is opened. During a call the session can't be taken.
  @objc private func onForeground() {
    if isInterrupted { resume() }
  }

  private func resume() {
    do {
      try AVAudioSession.sharedInstance().setActive(true)
    } catch {
      NSLog("[VoiceRoom] The session is still taken: %@", error.localizedDescription)
      return
    }
    isInterrupted = false
    silence?.play()
    tellInterrupted()
  }

  private func tellInterrupted() {
    channel?.invokeMethod("interrupted", arguments: ["isInterrupted": isInterrupted])
  }

  @objc private func onRoute(_ notification: Notification) {
    let raw = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
    let reason = raw.flatMap(AVAudioSession.RouteChangeReason.init(rawValue:))
    DispatchQueue.main.async {
      guard self.isActive else { return }
      let isPlug = reason == .newDeviceAvailable || reason == .oldDeviceUnavailable
      self.tellOutputs(keepsHeadset: !isPlug)
    }
  }

  /// Headphones without a microphone are listed only while they play, so
  /// moving the sound to the speaker, `keepsHeadset`, does not mean they are
  /// gone.
  private func tellOutputs(keepsHeadset: Bool) {
    let session = AVAudioSession.sharedInstance()
    let ports = session.currentRoute.outputs + (session.availableInputs ?? [])
    let isThere = ports.contains { Self.headsets.contains($0.portType) }
    hasHeadset = isThere || (keepsHeadset && hasHeadset)
    channel?.invokeMethod(
      "outputs",
      arguments: [
        "hasHeadset": hasHeadset,
        "hasEarpiece": UIDevice.current.userInterfaceIdiom == .phone,
      ])
  }

  /// A second of silence as a WAV file: 8 kHz, 16 bits, one channel.
  private static let silentSound: Data = {
    func bytes<T: FixedWidthInteger>(_ value: T) -> Data {
      withUnsafeBytes(of: value.littleEndian) { Data($0) }
    }
    let rate: UInt32 = 8000
    let size = rate * 2
    var wav = Data("RIFF".utf8) + bytes(36 + size) + Data("WAVEfmt ".utf8)
    wav += bytes(UInt32(16)) + bytes(UInt16(1)) + bytes(UInt16(1))
    wav += bytes(rate) + bytes(rate * 2) + bytes(UInt16(2)) + bytes(UInt16(16))
    wav += Data("data".utf8) + bytes(size) + Data(count: Int(size))
    return wav
  }()
}
