import AuthenticationServices
import Flutter
import Foundation

/// Populates and clears iOS QuickType login suggestions through
/// `ASCredentialIdentityStore.shared` (#3599), on the
/// `org.autobutler/vault_autofill_quicktype` channel.
///
/// Privacy boundary: `ASPasswordCredentialIdentity` stores site domains and
/// usernames in plaintext in iOS's identity store outside Quark's vault
/// encryption. The Dart controller therefore calls `replaceIdentities` only
/// after the user opts in, passing password-free metadata only (`domain`,
/// `username`, and `recordIdentifier` formatted as `<accountKey>:<itemId>` to
/// match `CredentialIdentityRecord` in `ios/CredentialProvider/`).
///
/// `replaceIdentities` checks `ASCredentialIdentityStore.shared.getState` and
/// does nothing when Quark is not enabled as an AutoFill provider. Any entry
/// with missing fields, an invalid record identifier, or unexpected keys
/// rejects the entire call atomically so partial or secret-bearing payloads
/// never reach the store. `removeAllIdentities` always clears the store
/// regardless of provider state. No domain, username, or record identifier is
/// ever logged.
final class VaultAutofillQuickTypeChannel: NSObject {
  /// MethodChannel name shared with `lib/services/vault_autofill_quicktype_io.dart`.
  static let channelName = "org.autobutler/vault_autofill_quicktype"

  /// Bundle filename of the embedded AutoFill Credential Provider app extension.
  static let credentialProviderBundleName = "CredentialProvider.appex"

  private static let allowedIdentityKeys: Set<String> = [
    "domain",
    "username",
    "recordIdentifier",
  ]

  private let store: ASCredentialIdentityStore
  private let isExtensionAvailable: () -> Bool

  override init() {
    self.store = .shared
    self.isExtensionAvailable = { Self.isExtensionBundled() }
    super.init()
  }

  init(
    store: ASCredentialIdentityStore = .shared,
    isExtensionAvailable: @escaping () -> Bool = {
      VaultAutofillQuickTypeChannel.isExtensionBundled()
    }
  ) {
    self.store = store
    self.isExtensionAvailable = isExtensionAvailable
    super.init()
  }

  /// Whether `PlugIns/CredentialProvider.appex` is embedded in `bundle`.
  ///
  /// Until the extension is signed and embedded in `Runner.app` (#3662), iOS
  /// Settings never lists Quark under AutoFill & Passwords, so the QuickType
  /// Settings switch stays hidden.
  static func isExtensionBundled(in bundle: Bundle = .main) -> Bool {
    guard let plugInsURL = bundle.builtInPlugInsURL else {
      return false
    }
    let extensionURL = plugInsURL.appendingPathComponent(
      credentialProviderBundleName,
      isDirectory: true
    )
    return FileManager.default.fileExists(atPath: extensionURL.path)
  }

  /// Registers the method channel handler on [messenger].
  func attach(messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(
      name: Self.channelName,
      binaryMessenger: messenger
    )
    channel.setMethodCallHandler { call, result in
      self.handle(call, result: result)
    }
  }

  /// Registers a default `VaultAutofillQuickTypeChannel` on [messenger].
  static func attach(messenger: FlutterBinaryMessenger) {
    VaultAutofillQuickTypeChannel().attach(messenger: messenger)
  }

  /// Handles `isExtensionAvailable`, `isProviderEnabled`, `replaceIdentities`,
  /// and `removeAllIdentities`.
  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "isExtensionAvailable":
      result(isExtensionAvailable())
    case "isProviderEnabled":
      store.getState { state in
        DispatchQueue.main.async {
          result(state.isEnabled)
        }
      }
    case "replaceIdentities":
      guard let args = call.arguments as? [String: Any],
        let identities = Self.parseIdentities(args["identities"])
      else {
        result(
          FlutterError(
            code: "invalid_identities",
            message: "invalid credential identities",
            details: nil
          )
        )
        return
      }
      replace(identities, result: result)
    case "removeAllIdentities":
      store.removeAllCredentialIdentities { success, _ in
        DispatchQueue.main.async {
          if success {
            result(nil)
          } else {
            result(
              FlutterError(
                code: "store_failed",
                message: "failed to clear credential identities",
                details: nil
              )
            )
          }
        }
      }
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func replace(
    _ identities: [ASPasswordCredentialIdentity],
    result: @escaping FlutterResult
  ) {
    store.getState { [store] state in
      guard state.isEnabled else {
        DispatchQueue.main.async {
          result(false)
        }
        return
      }
      let done: (Bool, Error?) -> Void = { success, _ in
        DispatchQueue.main.async {
          if success {
            result(true)
          } else {
            result(
              FlutterError(
                code: "store_failed",
                message: "failed to update credential identities",
                details: nil
              )
            )
          }
        }
      }
      if #available(iOS 17.0, *) {
        store.replaceCredentialIdentities(identities, completion: done)
      } else {
        store.replaceCredentialIdentities(with: identities, completion: done)
      }
    }
  }

  /// Parses and validates a list of password-free identity maps, returning
  /// `nil` if any entry is malformed or contains unexpected keys.
  static func parseIdentities(_ raw: Any?) -> [ASPasswordCredentialIdentity]? {
    guard let list = raw as? [[String: Any]] else {
      return nil
    }
    var parsed: [ASPasswordCredentialIdentity] = []
    parsed.reserveCapacity(list.count)
    for entry in list {
      guard entry.keys.allSatisfy({ allowedIdentityKeys.contains($0) }),
        let rawDomain = entry["domain"] as? String,
        let username = entry["username"] as? String,
        let recordIdentifier = entry["recordIdentifier"] as? String
      else {
        return nil
      }
      let domain = rawDomain.trimmingCharacters(in: .whitespacesAndNewlines)
      let trimmedUsername = username.trimmingCharacters(in: .whitespacesAndNewlines)
      guard isValidDomain(domain),
        !trimmedUsername.isEmpty,
        isValidRecordIdentifier(recordIdentifier)
      else {
        return nil
      }
      let serviceIdentifier = ASCredentialServiceIdentifier(
        identifier: domain,
        type: .domain
      )
      parsed.append(
        ASPasswordCredentialIdentity(
          serviceIdentifier: serviceIdentifier,
          user: username,
          recordIdentifier: recordIdentifier
        )
      )
    }
    return parsed
  }

  /// Accepts a host/domain only, rejecting full URLs, paths, queries,
  /// user credentials, or whitespace so no secret URL component enters the store.
  static func isValidDomain(_ raw: String) -> Bool {
    guard !raw.isEmpty, !raw.contains("://") else {
      return false
    }
    let forbidden = CharacterSet.whitespacesAndNewlines
      .union(.controlCharacters)
      .union(CharacterSet(charactersIn: "/?#@"))
    return raw.rangeOfCharacter(from: forbidden) == nil
  }

  /// Validates `<accountKey>:<itemId>` matching `CredentialIdentityRecord.parse`
  /// in `ios/CredentialProvider/CredentialIdentityStoreHelper.swift`.
  static func isValidRecordIdentifier(_ raw: String) -> Bool {
    guard let colon = raw.firstIndex(of: ":") else {
      return false
    }
    let accountPart = raw[..<colon]
    let idPart = raw[raw.index(after: colon)...]
    guard accountPart.hasPrefix("acct_"), accountPart.count == 69 else {
      return false
    }
    let hex = accountPart.dropFirst(5)
    guard hex.allSatisfy({ ("0"..."9").contains($0) || ("a"..."f").contains($0) }) else {
      return false
    }
    guard !idPart.isEmpty,
      idPart.allSatisfy({ ("0"..."9").contains($0) }),
      let itemId = Int64(idPart),
      itemId > 0
    else {
      return false
    }
    return true
  }
}
