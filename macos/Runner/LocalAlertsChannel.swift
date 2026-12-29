import Cocoa
import FlutterMacOS
import UserNotifications

/// The Mac's own alerts (#5901), over `org.autobutler.quark/local_alerts`: the counterpart of
/// `LocalAlerts` in the iPhone app's `AppDelegate.swift`, answering the same calls. macOS keeps each
/// scheduled alert itself and shows it on time, whether or not Quark is open.
///
/// A click brings Quark to the front and hands the alert's link to Dart. One that starts Quark comes
/// before Dart is listening, so it waits for `listenForTaps`.
///
/// The Dart side is `lib/services/local_alerts_io.dart`.
final class LocalAlertsChannel: NSObject, UNUserNotificationCenterDelegate {
  private let channel: FlutterMethodChannel
  private var isListening = false
  private var waitingLink: String?

  /// Made before launch finishes, which is when macOS wants the delegate for the click that
  /// started the app.
  init(messenger: FlutterBinaryMessenger) {
    channel = FlutterMethodChannel(
      name: "org.autobutler.quark/local_alerts", binaryMessenger: messenger)
    super.init()
    channel.setMethodCallHandler { [weak self] call, result in self?.answer(call, result) }
    UNUserNotificationCenter.current().delegate = self
  }

  private func answer(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
    let center = UNUserNotificationCenter.current()
    let arguments = call.arguments as? [String: Any] ?? [:]
    let id = arguments["id"] as? Int
    switch call.method {
    case "areAllowed":
      center.getNotificationSettings { settings in
        let isAllowed = [.authorized, .provisional].contains(settings.authorizationStatus)
        DispatchQueue.main.async { result(isAllowed) }
      }
    case "requestPermission":
      center.requestAuthorization(options: [.alert, .sound]) { isGranted, _ in
        DispatchQueue.main.async { result(isGranted) }
      }
    case "listenForTaps":
      isListening = true
      result(waitingLink)
      waitingLink = nil
    case "schedule":
      guard let id, let at = arguments["at"] as? Int else { return result(Self.badArguments) }
      // A date on the calendar rather than a delay, so a Mac that slept, or changed its clock or
      // zone, still shows it at that time.
      let date = Date(timeIntervalSince1970: Double(at) / 1000)
      let trigger = UNCalendarNotificationTrigger(
        dateMatching: Calendar.current.dateComponents(
          [.year, .month, .day, .hour, .minute, .second], from: date),
        repeats: false)
      add(id: id, arguments, trigger: trigger, result)
    case "showChat", "showNotification":
      guard let id else { return result(Self.badArguments) }
      add(id: id, arguments, trigger: nil, result)
    case "cancel":
      guard let id else { return result(Self.badArguments) }
      center.removePendingNotificationRequests(withIdentifiers: [String(id)])
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private static let badArguments = FlutterError(code: "arguments", message: nil, details: nil)

  /// Hands macOS an alert to show when [trigger] says, or at once without one.
  private func add(
    id: Int, _ arguments: [String: Any], trigger: UNNotificationTrigger?,
    _ result: @escaping FlutterResult
  ) {
    let content = UNMutableNotificationContent()
    content.title = arguments["title"] as? String ?? ""
    content.body = arguments["body"] as? String ?? ""
    content.sound = .default
    content.userInfo = ["link": arguments["link"] as? String ?? ""]
    UNUserNotificationCenter.current().add(
      UNNotificationRequest(identifier: String(id), content: content, trigger: trigger)
    ) { error in
      DispatchQueue.main.async {
        result(
          error.map {
            FlutterError(code: "schedule_failed", message: $0.localizedDescription, details: nil)
          })
      }
    }
  }

  /// Shows an alert that comes due while Quark is in front, too.
  func userNotificationCenter(
    _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
    withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
  ) {
    completionHandler([.banner, .list, .sound])
  }

  func userNotificationCenter(
    _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
    withCompletionHandler completionHandler: @escaping () -> Void
  ) {
    let link = response.notification.request.content.userInfo["link"] as? String ?? ""
    DispatchQueue.main.async { [weak self] in
      (NSApp.delegate as? AppDelegate)?.showWindow()
      if !link.isEmpty { self?.open(link) }
      completionHandler()
    }
  }

  private func open(_ link: String) {
    if isListening {
      channel.invokeMethod("tapped", arguments: link)
    } else {
      waitingLink = link
    }
  }
}
