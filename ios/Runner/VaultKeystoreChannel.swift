// cspell:ignore biometry
import CryptoKit
import Flutter
import Foundation
import LocalAuthentication
import Security

/// Caches each signed-in account's unwrapped 32-byte vault key in the iOS
/// Keychain behind `.biometryCurrentSet` (#3595), on the
/// `org.autobutler/vault_keystore` channel.
///
/// Each item uses `kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly` so it
/// never syncs via iCloud Keychain, is excluded from backups, and is removed
/// if the device passcode is disabled. `.biometryCurrentSet` invalidates the
/// item when a Face ID or Touch ID enrollment is added or removed, and
/// excludes device passcode fallback. Because Keychain items outlive app
/// deletion, the first launch after a fresh install clears any items left in
/// this service.
///
/// The vault key is never logged.
enum VaultKeystoreChannel {
  private static let channelName = "org.autobutler/vault_keystore"
  private static let serviceName = "org.autobutler.quark.vault"
  private static let headServiceName = "org.autobutler.quark.vault_head"
  private static let appGroupIdentifier = "group.org.autobutler.quark"
  private static let sharedKeychainAccessGroupSuffix = "org.autobutler.quark.shared"
  private static let appIdentifierPrefixInfoKey = "AppIdentifierPrefix"
  private static let autofillCacheDirectoryName = "vault-autofill"
  private static let installMarkerKey = "org.autobutler.quark.vault_keystore.installed_v1"
  private static let domainStatePrefix = "org.autobutler.quark.vault_keystore.domain_state."
  private static let expectedKeyBytes = 32
  private static let expectedFingerprintBytes = 16
  private static let expectedHeadBytes = 65
  private static let queue = DispatchQueue(
    label: "org.autobutler.quark.vault_keystore", qos: .userInitiated)

  /// Registers the method channel handler on [messenger] and clears any
  /// Keychain items left behind from a previous install.
  static func attach(messenger: FlutterBinaryMessenger) {
    clearOnFreshInstall()
    FlutterMethodChannel(
      name: channelName,
      binaryMessenger: messenger
    ).setMethodCallHandler { call, result in
      let args = call.arguments as? [String: Any] ?? [:]
      switch call.method {
      case "isAvailable":
        result(isBiometryAvailable())
      case "hasKey":
        guard let accountKey = validAccountKey(args["accountKey"]) else {
          result(false)
          return
        }
        queue.async {
          let exists = hasItem(accountKey: accountKey)
          DispatchQueue.main.async { result(exists) }
        }
      case "readFingerprint":
        guard let accountKey = validAccountKey(args["accountKey"]) else {
          result(nil)
          return
        }
        queue.async {
          let fp = readStoredFingerprint(accountKey: accountKey)
          DispatchQueue.main.async {
            result(fp.map { FlutterStandardTypedData(bytes: $0) })
          }
        }
      case "storeKey":
        guard let accountKey = validAccountKey(args["accountKey"]),
          let keyTyped = args["key"] as? FlutterStandardTypedData,
          let fpTyped = args["fingerprint"] as? FlutterStandardTypedData,
          keyTyped.data.count == expectedKeyBytes,
          fpTyped.data.count == expectedFingerprintBytes
        else {
          result(FlutterError(code: "failed", message: "invalid arguments", details: nil))
          return
        }
        queue.async {
          let error = storeItem(
            accountKey: accountKey,
            keyData: keyTyped.data,
            fingerprintData: fpTyped.data)
          DispatchQueue.main.async {
            if let error = error {
              result(error)
            } else {
              result(nil)
            }
          }
        }
      case "loadKey":
        guard let accountKey = validAccountKey(args["accountKey"]) else {
          result(FlutterError(code: "unavailable", message: "missing account key", details: nil))
          return
        }
        let reason: String
        if let subtitle = args["promptSubtitle"] as? String, !subtitle.isEmpty {
          reason = subtitle
        } else {
          reason = "Unlock your Quark vault"
        }
        let cancelLabel = args["cancelLabel"] as? String
        loadItem(
          accountKey: accountKey,
          reason: reason,
          cancelLabel: cancelLabel,
          result: result)
      case "deleteKey":
        guard let accountKey = validAccountKey(args["accountKey"]) else {
          result(nil)
          return
        }
        queue.async {
          deleteItem(accountKey: accountKey)
          DispatchQueue.main.async { result(nil) }
        }
      case "deleteAllKeys":
        queue.async {
          deleteAllItems()
          DispatchQueue.main.async { result(nil) }
        }
      case "autofillCacheDirectory":
        let create = (args["create"] as? Bool) ?? false
        queue.async {
          let path = resolveAutofillCacheDirectory(create: create)
          DispatchQueue.main.async { result(path) }
        }
      case "readHead":
        guard let accountKey = validAccountKey(args["accountKey"]) else {
          result(FlutterError(code: "corrupt", message: "invalid account key", details: nil))
          return
        }
        queue.async {
          let outcome = readHeadPin(accountKey: accountKey)
          DispatchQueue.main.async {
            switch outcome {
            case .absent:
              result(nil)
            case let .present(data):
              result(FlutterStandardTypedData(bytes: data))
            case let .corrupt(message):
              result(FlutterError(code: "corrupt", message: message, details: nil))
            case let .storageError(status):
              result(
                FlutterError(
                  code: "storage_error",
                  message: "head pin read status \(status)",
                  details: nil))
            }
          }
        }
      case "writeHead":
        guard let accountKey = validAccountKey(args["accountKey"]),
          let headTyped = args["head"] as? FlutterStandardTypedData,
          headTyped.data.count == expectedHeadBytes,
          VaultIntegrityPin.decode(headTyped.data) != nil
        else {
          result(FlutterError(code: "corrupt", message: "invalid head pin", details: nil))
          return
        }
        queue.async {
          let error = writeHeadPin(accountKey: accountKey, headData: headTyped.data)
          DispatchQueue.main.async {
            if let error = error {
              result(error)
            } else {
              result(nil)
            }
          }
        }
      case "deleteHead":
        guard let accountKey = validAccountKey(args["accountKey"]) else {
          result(nil)
          return
        }
        queue.async {
          deleteHeadPin(accountKey: accountKey)
          DispatchQueue.main.async { result(nil) }
        }
      case "deleteAllHeads":
        queue.async {
          deleteAllHeadPins()
          DispatchQueue.main.async { result(nil) }
        }
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  /// Keychain items survive app uninstall; `UserDefaults` does not. Wipe any
  /// leftover vault keys, head pins, and autofill ciphertext cache on the first
  /// launch of a new install.
  private static func clearOnFreshInstall() {
    let defaults = UserDefaults.standard
    if !defaults.bool(forKey: installMarkerKey) {
      deleteAllItems()
      deleteAllHeadPins()
      defaults.set(true, forKey: installMarkerKey)
    }
  }

  /// Resolves the shared App Group directory for the native autofill
  /// ciphertext cache (#3596). Returns `nil` when the App Group entitlement is
  /// not yet present on the signed build.
  private static func autofillCacheDirectoryURL() -> URL? {
    guard
      let container = FileManager.default.containerURL(
        forSecurityApplicationGroupIdentifier: appGroupIdentifier)
    else {
      return nil
    }
    return container
      .appendingPathComponent("Library", isDirectory: true)
      .appendingPathComponent("Application Support", isDirectory: true)
      .appendingPathComponent(autofillCacheDirectoryName, isDirectory: true)
  }

  private static func resolveAutofillCacheDirectory(create: Bool) -> String? {
    guard let dir = autofillCacheDirectoryURL() else {
      return nil
    }
    if create {
      do {
        try FileManager.default.createDirectory(
          at: dir,
          withIntermediateDirectories: true,
          attributes: [
            .protectionKey: FileProtectionType.completeUntilFirstUserAuthentication
          ])
        try BackupExclusion.exclude(path: dir.path)
      } catch {
        return nil
      }
    }
    return dir.path
  }

  private static func validAccountKey(_ raw: Any?) -> String? {
    guard let key = raw as? String, key.hasPrefix("acct_"), key.count == 69 else {
      return nil
    }
    let hex = key.dropFirst(5)
    guard hex.allSatisfy({ ("0"..."9").contains($0) || ("a"..."f").contains($0) }) else {
      return nil
    }
    return key
  }

  private static func isBiometryAvailable() -> Bool {
    let context = LAContext()
    var error: NSError?
    return context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error)
  }

  private static func noPromptContext() -> LAContext {
    let context = LAContext()
    context.interactionNotAllowed = true
    return context
  }

  /// Resolves `<TeamID>.org.autobutler.quark.shared` once `AppIdentifierPrefix`
  /// and `Runner.entitlements` are attached (#3662), so both `Runner` and the
  /// `CredentialProvider` AutoFill extension read the exact same vault key and
  /// 65-byte head pin while leaving `flutter_secure_storage` in `Runner`'s
  /// private first group. Returns `nil` before #3662 is wired so Keychain calls
  /// continue using `Runner`'s default group without `-34018`.
  private static func sharedKeychainAccessGroup(from bundle: Bundle = .main) -> String? {
    guard
      let rawPrefix = bundle.object(forInfoDictionaryKey: appIdentifierPrefixInfoKey) as? String
    else {
      return nil
    }
    let prefix = rawPrefix.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !prefix.isEmpty, !prefix.contains("$(") else {
      return nil
    }
    let normalizedPrefix = prefix.hasSuffix(".") ? prefix : prefix + "."
    return normalizedPrefix + sharedKeychainAccessGroupSuffix
  }

  private static func keychainQuery(
    service: String,
    accountKey: String? = nil,
    accessGroup: String? = sharedKeychainAccessGroup()
  ) -> [String: Any] {
    var query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
    ]
    if let accountKey = accountKey {
      query[kSecAttrAccount as String] = accountKey
    }
    if let accessGroup = accessGroup, !accessGroup.isEmpty {
      query[kSecAttrAccessGroup as String] = accessGroup
    }
    return query
  }

  private static func hasItem(accountKey: String) -> Bool {
    var query = keychainQuery(service: serviceName, accountKey: accountKey)
    query[kSecReturnAttributes as String] = true
    query[kSecReturnData as String] = false
    query[kSecUseAuthenticationContext as String] = noPromptContext()
    var item: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &item)
    return status == errSecSuccess || status == errSecInteractionNotAllowed
  }

  private static func readStoredFingerprint(accountKey: String) -> Data? {
    var query = keychainQuery(service: serviceName, accountKey: accountKey)
    query[kSecReturnAttributes as String] = true
    query[kSecReturnData as String] = false
    query[kSecUseAuthenticationContext as String] = noPromptContext()
    var item: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &item)
    guard status == errSecSuccess,
      let attrs = item as? [String: Any],
      let fp = attrs[kSecAttrGeneric as String] as? Data,
      fp.count == expectedFingerprintBytes
    else {
      return nil
    }
    return fp
  }

  private static func storeItem(
    accountKey: String,
    keyData: Data,
    fingerprintData: Data
  ) -> FlutterError? {
    let context = LAContext()
    var laError: NSError?
    guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &laError)
    else {
      return FlutterError(code: "unavailable", message: "biometrics unavailable", details: nil)
    }

    var cfError: Unmanaged<CFError>?
    guard
      let accessControl = SecAccessControlCreateWithFlags(
        kCFAllocatorDefault,
        kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly,
        .biometryCurrentSet,
        &cfError
      )
    else {
      return FlutterError(code: "failed", message: "access control creation failed", details: nil)
    }

    deleteItem(accountKey: accountKey)

    var addQuery = keychainQuery(service: serviceName, accountKey: accountKey)
    addQuery[kSecAttrGeneric as String] = fingerprintData
    addQuery[kSecValueData as String] = keyData
    addQuery[kSecAttrAccessControl as String] = accessControl
    let status = SecItemAdd(addQuery as CFDictionary, nil)
    guard status == errSecSuccess else {
      return FlutterError(
        code: "failed", message: "keychain store status \(status)", details: nil)
    }

    if let domainState = context.evaluatedPolicyDomainState {
      UserDefaults.standard.set(
        sha256Hex(domainState), forKey: domainStatePrefix + accountKey)
    }
    return nil
  }

  private static func loadItem(
    accountKey: String,
    reason: String,
    cancelLabel: String?,
    result: @escaping FlutterResult
  ) {
    queue.async {
      guard hasItem(accountKey: accountKey) else {
        DispatchQueue.main.async {
          result(FlutterError(code: "unavailable", message: "no cached key", details: nil))
        }
        return
      }

      let context = LAContext()
      // Exclude device passcode fallback: user uses the cancel button to return
      // to Quark's password prompt.
      context.localizedFallbackTitle = ""
      if let cancelLabel = cancelLabel, !cancelLabel.isEmpty {
        context.localizedCancelTitle = cancelLabel
      }

      var laError: NSError?
      guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &laError)
      else {
        let code = (laError as? LAError)?.code
        if code == .biometryNotEnrolled || code == .passcodeNotSet {
          deleteItem(accountKey: accountKey)
          DispatchQueue.main.async {
            result(FlutterError(code: "invalidated", message: "biometrics changed", details: nil))
          }
        } else if code == .biometryLockout {
          DispatchQueue.main.async {
            result(FlutterError(code: "failed", message: "biometry lockout", details: nil))
          }
        } else {
          DispatchQueue.main.async {
            result(
              FlutterError(code: "unavailable", message: "biometrics unavailable", details: nil))
          }
        }
        return
      }

      let defaultsKey = domainStatePrefix + accountKey
      if let savedHash = UserDefaults.standard.string(forKey: defaultsKey),
        let currentState = context.evaluatedPolicyDomainState,
        sha256Hex(currentState) != savedHash
      {
        deleteItem(accountKey: accountKey)
        DispatchQueue.main.async {
          result(FlutterError(code: "invalidated", message: "biometrics changed", details: nil))
        }
        return
      }

      context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: reason) {
        success, evalError in
        if !success {
          let code = (evalError as? LAError)?.code
          switch code {
          case .userCancel, .appCancel, .systemCancel:
            DispatchQueue.main.async {
              result(FlutterError(code: "canceled", message: "canceled", details: nil))
            }
          case .biometryNotEnrolled, .passcodeNotSet:
            queue.async {
              deleteItem(accountKey: accountKey)
              DispatchQueue.main.async {
                result(
                  FlutterError(code: "invalidated", message: "biometrics changed", details: nil))
              }
            }
          default:
            DispatchQueue.main.async {
              result(FlutterError(code: "failed", message: "authentication failed", details: nil))
            }
          }
          return
        }

        queue.async {
          var query = keychainQuery(service: serviceName, accountKey: accountKey)
          query[kSecReturnData as String] = true
          query[kSecReturnAttributes as String] = true
          query[kSecUseAuthenticationContext as String] = context
          var item: CFTypeRef?
          let status = SecItemCopyMatching(query as CFDictionary, &item)
          if status == errSecSuccess,
            let attrs = item as? [String: Any],
            let keyData = attrs[kSecValueData as String] as? Data,
            let fpData = attrs[kSecAttrGeneric as String] as? Data,
            keyData.count == expectedKeyBytes,
            fpData.count == expectedFingerprintBytes
          {
            let payload: [String: Any] = [
              "key": FlutterStandardTypedData(bytes: keyData),
              "fingerprint": FlutterStandardTypedData(bytes: fpData),
            ]
            DispatchQueue.main.async { result(payload) }
          } else if status == errSecItemNotFound || status == errSecAuthFailed
            || status == errSecDecode
          {
            // Authentication just succeeded, so an unreadable item means its
            // `.biometryCurrentSet` ACL was invalidated by an enrollment change.
            deleteItem(accountKey: accountKey)
            DispatchQueue.main.async {
              result(
                FlutterError(code: "invalidated", message: "biometrics changed", details: nil))
            }
          } else {
            DispatchQueue.main.async {
              result(
                FlutterError(
                  code: "failed", message: "keychain read status \(status)", details: nil))
            }
          }
        }
      }
    }
  }

  private static func deleteItem(accountKey: String) {
    SecItemDelete(keychainQuery(service: serviceName, accountKey: accountKey) as CFDictionary)
    if sharedKeychainAccessGroup() != nil {
      SecItemDelete(
        keychainQuery(service: serviceName, accountKey: accountKey, accessGroup: nil)
          as CFDictionary)
    }
    UserDefaults.standard.removeObject(forKey: domainStatePrefix + accountKey)
  }

  private static func deleteAllItems() {
    SecItemDelete(keychainQuery(service: serviceName) as CFDictionary)
    if sharedKeychainAccessGroup() != nil {
      SecItemDelete(keychainQuery(service: serviceName, accessGroup: nil) as CFDictionary)
    }
    let defaults = UserDefaults.standard
    for key in defaults.dictionaryRepresentation().keys where key.hasPrefix(domainStatePrefix) {
      defaults.removeObject(forKey: key)
    }
    if let dir = autofillCacheDirectoryURL() {
      try? FileManager.default.removeItem(at: dir)
    }
  }

  private static func readHeadPin(accountKey: String) -> VaultHeadPinChannelReadResult {
    VaultHeadPinKeychain.readHeadPin(
      service: headServiceName,
      accountKey: accountKey,
      sharedGroup: sharedKeychainAccessGroup(),
      migrateLegacy: { account, data in
        _ = writeHeadPin(accountKey: account, headData: data)
      }
    )
  }

  private static func writeHeadPin(accountKey: String, headData: Data) -> FlutterError? {
    let sharedGroup = sharedKeychainAccessGroup()
    let matchQuery = keychainQuery(
      service: headServiceName, accountKey: accountKey, accessGroup: sharedGroup)
    let attributesToUpdate: [String: Any] = [
      kSecValueData as String: headData
    ]
    var status = SecItemUpdate(
      matchQuery as CFDictionary, attributesToUpdate as CFDictionary)
    if status == errSecItemNotFound {
      var addQuery = matchQuery
      addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
      addQuery[kSecValueData as String] = headData
      status = SecItemAdd(addQuery as CFDictionary, nil)
    }
    guard status == errSecSuccess else {
      return FlutterError(
        code: "storage_error", message: "head pin store status \(status)", details: nil)
    }
    if sharedGroup != nil {
      SecItemDelete(
        keychainQuery(service: headServiceName, accountKey: accountKey, accessGroup: nil)
          as CFDictionary)
    }
    return nil
  }

  private static func deleteHeadPin(accountKey: String) {
    SecItemDelete(keychainQuery(service: headServiceName, accountKey: accountKey) as CFDictionary)
    if sharedKeychainAccessGroup() != nil {
      SecItemDelete(
        keychainQuery(service: headServiceName, accountKey: accountKey, accessGroup: nil)
          as CFDictionary)
    }
  }

  private static func deleteAllHeadPins() {
    SecItemDelete(keychainQuery(service: headServiceName) as CFDictionary)
    if sharedKeychainAccessGroup() != nil {
      SecItemDelete(keychainQuery(service: headServiceName, accessGroup: nil) as CFDictionary)
    }
  }

  private static func sha256Hex(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
  }
}
