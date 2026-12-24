import AuthenticationServices
import Foundation

/// Parsed `ASPasswordCredentialIdentity.recordIdentifier` linking a QuickType
/// identity back to a vault item without storing any secret (#3598, #3599).
///
/// Supports both `<accountKey>:<itemId>` (disambiguating multiple Quark
/// accounts) and plain `<itemId>` so the opt-in QuickType sync in #3599 can
/// pick either form without changing the extension.
struct CredentialIdentityRecord: Equatable {
  let accountKey: String?
  let itemId: Int64

  /// Formats a stable `recordIdentifier` containing only the opaque account
  /// key and numeric vault item ID (never a password or plaintext field).
  var rawValue: String {
    if let accountKey = accountKey, VaultCrypto.isValidAccountKey(accountKey) {
      return "\(accountKey):\(itemId)"
    }
    return String(itemId)
  }

  /// Parses `raw` into a ``CredentialIdentityRecord``, returning `nil` if
  /// malformed.
  static func parse(_ raw: String?) -> CredentialIdentityRecord? {
    guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
      return nil
    }
    if let colon = raw.firstIndex(of: ":") {
      let accountPart = String(raw[..<colon])
      let idPart = String(raw[raw.index(after: colon)...])
      guard VaultCrypto.isValidAccountKey(accountPart),
        let itemId = Int64(idPart), itemId > 0
      else {
        return nil
      }
      return CredentialIdentityRecord(accountKey: accountPart, itemId: itemId)
    }
    guard let itemId = Int64(raw), itemId > 0 else {
      return nil
    }
    return CredentialIdentityRecord(accountKey: nil, itemId: itemId)
  }
}

/// Structured boundary around `ASCredentialIdentityStore` reserved for opt-in
/// QuickType suggestions (#3599).
///
/// Privacy note (#3599, #3633): `ASPasswordCredentialIdentity` stores site
/// domains/URLs and usernames in plaintext in the OS identity store, outside
/// Quark's vault encryption. Populating the store is therefore opt-in and off
/// by default, and is intentionally NOT called by #3598. This helper keeps the
/// identity construction, state check, and clearing entry points ready so #3599
/// can wire them behind its opt-in setting and revocation hooks.
enum CredentialIdentityStoreHelper {
  /// Reports whether Quark is currently enabled as an AutoFill provider in iOS
  /// Settings.
  static func isEnabled(
    store: ASCredentialIdentityStore = .shared,
    completion: @escaping (Bool) -> Void
  ) {
    store.getState { state in
      DispatchQueue.main.async {
        completion(state.isEnabled)
      }
    }
  }

  /// Builds an `ASPasswordCredentialIdentity` for a decrypted entry if it has
  /// a valid host and username. Never embeds passwords or notes.
  static func makePasswordIdentity(
    for entry: CredentialListEntry
  ) -> ASPasswordCredentialIdentity? {
    let host = entry.urlHost
    let user = entry.username.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !host.isEmpty, !user.isEmpty else {
      return nil
    }
    let serviceIdentifier = ASCredentialServiceIdentifier(
      identifier: host,
      type: .domain
    )
    let record = CredentialIdentityRecord(
      accountKey: entry.accountKey,
      itemId: entry.itemId
    )
    return ASPasswordCredentialIdentity(
      serviceIdentifier: serviceIdentifier,
      user: user,
      recordIdentifier: record.rawValue
    )
  }

  /// Removes every Quark entry from the OS credential identity store.
  static func clearAll(
    store: ASCredentialIdentityStore = .shared,
    completion: ((Bool) -> Void)? = nil
  ) {
    store.removeAllCredentialIdentities { success, _ in
      DispatchQueue.main.async {
        completion?(success)
      }
    }
  }
}
