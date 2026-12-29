// cspell:words apns

import CryptoKit
import Foundation
import Security

/// Context written by the app (`PushBridge` on iOS, `PushChannel` on macOS) to the isolated
/// `org.autobutler.quark.push` Keychain access group (#5526).
/// Contains only the Quark URL, optional pinned leaf-certificate SHA-256 hex,
/// and narrow read-only `wakeToken` accepted solely by
/// `GET /api/v1/push/wake-summary`.
struct WakeContext: Decodable {
  let baseUrl: String
  let wakeToken: String
  let pinnedCertSha256: String?
}

/// Response returned by `GET /api/v1/push/wake-summary`.
struct WakeSummaryResponse: Decodable {
  let title: String
  let body: String
  let link: String?
  let unreadCount: Int
  let suppress: Bool
}

/// Fetches minimal notification display labels directly from the user's Quark
/// when woken by a zero-knowledge `mutable-content: 1` APNs ping (#5526).
final class WakeFetchClient: NSObject, URLSessionDelegate {
  private static let keychainService = "org.autobutler.quark.push.wake"
  private static let keychainAccount = "active"
  private static let pushAccessGroupSuffix = "org.autobutler.quark.push"
  private static let requestTimeoutSeconds: TimeInterval = 5.0

  private var expectedCertPin: String?
  private var activeTask: URLSessionDataTask?
  private var activeSession: URLSession?

  /// Reads the push-isolated Keychain context and calls
  /// `GET <baseUrl>/api/v1/push/wake-summary` with `Authorization: Wake <secret>`.
  func fetchSummary(completion: @escaping (WakeSummaryResponse?) -> Void) {
    guard let context = loadWakeContext(),
      let baseURL = URL(string: context.baseUrl),
      let url = URL(string: "/api/v1/push/wake-summary", relativeTo: baseURL)
    else {
      completion(nil)
      return
    }

    expectedCertPin = context.pinnedCertSha256?.lowercased()

    let config = URLSessionConfiguration.ephemeral
    config.timeoutIntervalForRequest = Self.requestTimeoutSeconds
    config.timeoutIntervalForResource = Self.requestTimeoutSeconds
    config.waitsForConnectivity = false

    let session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
    activeSession = session

    var request = URLRequest(url: url)
    request.httpMethod = "GET"
    request.setValue("Wake \(context.wakeToken)", forHTTPHeaderField: "Authorization")
    request.setValue("application/json", forHTTPHeaderField: "Accept")

    let task = session.dataTask(with: request) { [weak self] data, response, error in
      defer {
        self?.activeTask = nil
        self?.activeSession?.finishTasksAndInvalidate()
        self?.activeSession = nil
      }
      guard error == nil,
        let http = response as? HTTPURLResponse,
        (200..<300).contains(http.statusCode),
        let data,
        let decoded = try? JSONDecoder().decode(WakeSummaryResponse.self, from: data)
      else {
        completion(nil)
        return
      }
      completion(decoded)
    }
    activeTask = task
    task.resume()
  }

  /// Cancels any in-flight request when the system reclaims extension execution time.
  func cancel() {
    activeTask?.cancel()
    activeTask = nil
    activeSession?.invalidateAndCancel()
    activeSession = nil
  }

  private func loadWakeContext() -> WakeContext? {
    var query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: Self.keychainService,
      kSecAttrAccount as String: Self.keychainAccount,
      kSecReturnData as String: true,
      kSecMatchLimit as String: kSecMatchLimitOne,
      // Access groups exist only in this keychain on a Mac. iOS has no other.
      kSecUseDataProtectionKeychain as String: true,
    ]
    if let prefix = Bundle.main.object(forInfoDictionaryKey: "AppIdentifierPrefix") as? String,
      !prefix.isEmpty,
      !prefix.contains("$(")
    {
      query[kSecAttrAccessGroup as String] = prefix + Self.pushAccessGroupSuffix
    }
    var item: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &item)
    guard status == errSecSuccess, let data = item as? Data else {
      return nil
    }
    return try? JSONDecoder().decode(WakeContext.self, from: data)
  }

  // MARK: URLSessionDelegate

  /// Accepts certificates trusted by the system, or a self-signed LAN
  /// certificate whose leaf DER SHA-256 matches the pinned Quark fingerprint.
  func urlSession(
    _ session: URLSession,
    didReceive challenge: URLAuthenticationChallenge,
    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
  ) {
    guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
      let trust = challenge.protectionSpace.serverTrust
    else {
      completionHandler(.performDefaultHandling, nil)
      return
    }
    if SecTrustEvaluateWithError(trust, nil) {
      completionHandler(.performDefaultHandling, nil)
      return
    }
    guard let pin = expectedCertPin,
      !pin.isEmpty,
      let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate],
      let leaf = chain.first
    else {
      completionHandler(.cancelAuthenticationChallenge, nil)
      return
    }
    let der = SecCertificateCopyData(leaf) as Data
    let presented = SHA256.hash(data: der).map { String(format: "%02x", $0) }.joined()
    if presented == pin {
      completionHandler(.useCredential, URLCredential(trust: trust))
    } else {
      completionHandler(.cancelAuthenticationChallenge, nil)
    }
  }
}
