import AVFoundation
import AVKit
import Flutter
import UIKit

/// iOS's picture-in-picture for a video (#5841), on the
/// `org.autobutler.quark/picture_in_picture` channel.
/// `lib/services/picture_in_picture_channel.dart` is the other side.
///
/// `video_player` has none of its own. It does add an empty `AVPlayerLayer`
/// for each player to the Flutter view's layer, so this finds the one playing
/// the asked URL and opens the window from it. `start` answers false when a
/// plugin update has moved the layer, and nothing else depends on it.
///
/// Main queue only.
final class PictureInPictureChannel: NSObject, AVPictureInPictureControllerDelegate {
  static let shared = PictureInPictureChannel()

  /// How long the system gets to make a video ready for its window.
  private static let readyTime: TimeInterval = 2

  private var channel: FlutterMethodChannel?
  private var controller: AVPictureInPictureController?
  private var isPossible: NSKeyValueObservation?
  /// Answers the `start` under way.
  private var started: FlutterResult?
  /// Whether the user brought the video back, rather than closing it.
  private var isRestored = false

  func attach(messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(
      name: "org.autobutler.quark/picture_in_picture", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else { return result(nil) }
      let args = call.arguments as? [String: Any] ?? [:]
      switch call.method {
      case "isSupported":
        result(AVPictureInPictureController.isPictureInPictureSupported())
      case "start":
        self.start(args, result)
      case "stop":
        self.isRestored = true
        self.controller?.stopPictureInPicture()
        result(nil)
      case "arm":
        self.prepare(args)?.canStartPictureInPictureAutomaticallyFromInline = true
        result(nil)
      case "disarm":
        self.controller?.canStartPictureInPictureAutomaticallyFromInline = false
        // It holds on to the player, which may be gone.
        if self.started == nil && self.controller?.isPictureInPictureActive != true {
          self.controller = nil
        }
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    self.channel = channel
  }

  private func start(_ args: [String: Any], _ result: @escaping FlutterResult) {
    answerStart(false)
    guard let controller = prepare(args) else { return result(false) }
    started = result
    // A new controller takes a moment to be ready.
    isPossible = controller.observe(\.isPictureInPicturePossible, options: [.initial, .new]) {
      [weak self] controller, _ in
      guard controller.isPictureInPicturePossible else { return }
      DispatchQueue.main.async {
        guard let self = self, self.isPossible != nil else { return }
        self.isPossible = nil
        controller.startPictureInPicture()
      }
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + Self.readyTime) {
      [weak self, weak controller] in
      guard let self = self, self.isPossible != nil, self.controller === controller else { return }
      self.answerStart(false)
    }
  }

  private func answerStart(_ didStart: Bool) {
    isPossible = nil
    started?(didStart)
    started = nil
  }

  /// The controller for the video in [args], the one there is when it is the
  /// same video. Nil when its layer can't be found.
  private func prepare(_ args: [String: Any]) -> AVPictureInPictureController? {
    guard let url = args["url"] as? String, let layer = Self.layer(playing: url) else {
      return nil
    }
    if let area = args["area"] as? [Double], area.count == 4 {
      layer.frame = CGRect(x: area[0], y: area[1], width: area[2], height: area[3])
    } else if layer.frame.isEmpty {
      layer.frame = layer.superlayer?.bounds ?? .zero
    }
    // It lies over the app, which draws the video itself. The system skips a
    // hidden layer, so it is all but clear instead.
    layer.opacity = 0.001
    if let controller = controller, controller.playerLayer === layer { return controller }
    controller = AVPictureInPictureController(playerLayer: layer)
    controller?.delegate = self
    return controller
  }

  /// The layer `video_player_avfoundation` 2.12 keeps for the player of [url].
  private static func layer(playing url: String) -> AVPlayerLayer? {
    let views = UIApplication.shared.connectedScenes
      .compactMap { $0 as? UIWindowScene }
      .flatMap { $0.windows }
      .compactMap { $0.rootViewController?.view }
    return views.lazy
      .flatMap { $0.layer.sublayers ?? [] }
      .compactMap { $0 as? AVPlayerLayer }
      .last { ($0.player?.currentItem?.asset as? AVURLAsset)?.url.absoluteString == url }
  }

  private func changed(isOpen: Bool, closed: Bool = false) {
    channel?.invokeMethod("changed", arguments: ["isOpen": isOpen, "closed": closed])
  }

  // MARK: - AVPictureInPictureControllerDelegate

  func pictureInPictureControllerWillStartPictureInPicture(
    _ controller: AVPictureInPictureController
  ) {
    isRestored = false
    // Before it is open, so that the app going to the background doesn't pause
    // the video first.
    changed(isOpen: true)
  }

  func pictureInPictureControllerDidStartPictureInPicture(
    _ controller: AVPictureInPictureController
  ) {
    answerStart(true)
  }

  func pictureInPictureController(
    _ controller: AVPictureInPictureController,
    failedToStartPictureInPictureWithError error: Error
  ) {
    NSLog("[PictureInPicture] \(error.localizedDescription)")
    isRestored = true
    changed(isOpen: false)
    answerStart(false)
  }

  func pictureInPictureController(
    _ controller: AVPictureInPictureController,
    restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler:
      @escaping (Bool) -> Void
  ) {
    isRestored = true
    completionHandler(true)
  }

  func pictureInPictureControllerDidStopPictureInPicture(
    _ controller: AVPictureInPictureController
  ) {
    changed(isOpen: false, closed: !isRestored)
  }
}
