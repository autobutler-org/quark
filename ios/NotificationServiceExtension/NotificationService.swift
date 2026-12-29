// cspell:words apns

import Foundation
import UserNotifications

/// Signal-style zero-knowledge Notification Service Extension for the iPhone (#5526) and Mac (#5901)
/// apps: `macos/Runner.xcodeproj` compiles this same file.
///
/// Wakes when an identical static `mutable-content: 1` APNs wake ping arrives
/// from `cmd/push-relay`, calls `GET /api/v1/push/wake-summary` directly on the
/// user's Quark using the isolated per-device wake secret, and replaces the
/// fallback alert with the unread channel/DM display label and deep link.
///
/// When the Quark is unreachable (e.g. phone off home LAN) or time expires, the
/// static fallback alert ("Quark — New activity") is delivered cleanly.
final class NotificationService: UNNotificationServiceExtension {
  private var contentHandler: ((UNNotificationContent) -> Void)?
  private var bestAttemptContent: UNMutableNotificationContent?
  private var client: WakeFetchClient?
  private let lock = NSLock()
  private var delivered = false

  override func didReceive(
    _ request: UNNotificationRequest,
    withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void
  ) {
    self.contentHandler = contentHandler
    let attempt =
      (request.content.mutableCopy() as? UNMutableNotificationContent)
      ?? UNMutableNotificationContent()
    self.bestAttemptContent = attempt

    let fetchClient = WakeFetchClient()
    self.client = fetchClient
    fetchClient.fetchSummary { [weak self] summary in
      guard let self else { return }
      if let summary {
        if summary.suppress {
          attempt.title = "Quark"
          attempt.body = "Activity synced"
          attempt.sound = nil
          if #available(iOS 15.0, *) {
            attempt.interruptionLevel = .passive
          }
        } else {
          attempt.title = summary.title.isEmpty ? "New message" : summary.title
          attempt.body = summary.body.isEmpty ? "New activity" : summary.body
          attempt.sound = .default
          if summary.unreadCount > 0 {
            attempt.badge = NSNumber(value: summary.unreadCount)
          }
          if let link = summary.link, !link.isEmpty {
            var info = attempt.userInfo
            info["link"] = link
            attempt.userInfo = info
          }
        }
      }
      self.deliverOnce(attempt)
    }
  }

  override func serviceExtensionTimeWillExpire() {
    client?.cancel()
    if let attempt = bestAttemptContent {
      deliverOnce(attempt)
    }
  }

  private func deliverOnce(_ content: UNNotificationContent) {
    lock.lock()
    if delivered {
      lock.unlock()
      return
    }
    delivered = true
    let handler = contentHandler
    contentHandler = nil
    client = nil
    lock.unlock()
    handler?(content)
  }
}
