import Foundation
import LocalAuthentication

/// Configuration constants for the Quark iOS AutoFill Credential Provider
/// extension (#3598).
///
/// Storage and Keychain constants are read directly from
/// `ios/Shared/VaultAutofillReader.swift` (#3597) so the extension and app
/// stay pinned to the exact same App Group, Keychain service, and cache path.
enum CredentialProviderConfig {
  /// Bundle identifier of this AutoFill extension target.
  static let bundleIdentifier = "org.autobutler.quark.CredentialProvider"

  /// App Group shared with `Runner` for the encrypted vault ciphertext cache
  /// (#3596).
  static let appGroupIdentifier = VaultKeychainStore.defaultAppGroupIdentifier

  /// Keychain service name holding biometric-protected vault keys (#3595).
  static let keychainServiceName = VaultKeychainStore.defaultServiceName

  /// Keychain service name holding non-biometric 65-byte vault head pins (#5486).
  static let keychainHeadServiceName = VaultKeychainStore.defaultHeadServiceName

  /// Suffix of the shared Keychain access group declared in both
  /// `Runner.entitlements` and `CredentialProvider.entitlements` (#3633).
  static let sharedKeychainAccessGroupSuffix = "org.autobutler.quark.shared"

  /// Info.plist key populated from Xcode's `$(AppIdentifierPrefix)` build
  /// setting so the team prefix is never hardcoded in Swift source.
  static let appIdentifierPrefixInfoKey = "AppIdentifierPrefix"

  /// Deep link into Quark's Vault page (`AppRoutes.vault = '/vault'`), using
  /// the `quark://app/...` host+path format routed by `go_router`.
  static let openVaultURL = URL(string: "quark://app/vault")!

  /// Idle timeout while the extension UI is open, matching `VaultConfig`
  /// in the Flutter app (15 minutes).
  static let idleLockInterval: TimeInterval = 15 * 60

  /// Resolves the full `<TeamID>.org.autobutler.quark.shared` Keychain access
  /// group from `bundle`'s Info.plist, or returns `nil` when unset (for
  /// example in standalone unit tests without entitlements).
  static func sharedKeychainAccessGroup(from bundle: Bundle = .main) -> String? {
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

  /// Creates the `VaultKeychainStore` configured for this extension.
  static func makeKeychainStore(bundle: Bundle = .main) -> VaultKeychainStore {
    VaultKeychainStore(
      serviceName: keychainServiceName,
      headServiceName: keychainHeadServiceName,
      appGroupIdentifier: appGroupIdentifier,
      cacheDirectoryName: VaultKeychainStore.defaultCacheDirectoryName,
      accessGroup: sharedKeychainAccessGroup(from: bundle)
    )
  }
}

/// Plain-language user copy for the AutoFill extension.
///
/// Follows the failure UX principles in #3633: plain words for older,
/// non-technical users, one clear next step, no error codes, no raw host URLs,
/// and no security jargon.
enum CredentialProviderCopy {
  enum BiometryKind {
    case faceID
    case touchID
    case other

    static func current() -> BiometryKind {
      let context = LAContext()
      var error: NSError?
      _ = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error)
      switch context.biometryType {
      case .faceID:
        return .faceID
      case .touchID:
        return .touchID
      default:
        return .other
      }
    }

    var shortName: String {
      switch self {
      case .faceID: return "Face ID"
      case .touchID: return "Touch ID"
      case .other: return "Face ID or Touch ID"
      }
    }

    var symbolName: String {
      switch self {
      case .faceID: return "faceid"
      case .touchID: return "touchid"
      case .other: return "lock.shield.fill"
      }
    }
  }

  static let navigationTitle = "Quark Vault"
  static let searchPlaceholder = "Search by website or name"
  static let searchAccessibilityLabel = "Search saved logins by website or name"
  static let openQuarkButton = "Open Quark"
  static let clearSearchButton = "Clear search"
  static let allLoginsSectionTitle = "All logins"
  static let searchResultsSectionTitle = "Search results"
  static let suggestedSectionFallbackTitle = "Suggested"
  static let fallbackEntryTitle = "Saved login"
  static let loadingMessage = "Opening your logins..."

  static func unlockTitle(forSite site: String?) -> String {
    if let site = site, !site.isEmpty {
      return "Unlock to fill \(site)"
    }
    return "Unlock Quark Vault"
  }

  static func unlockSubtitle(biometry: BiometryKind) -> String {
    "Use \(biometry.shortName) to view and fill your saved logins."
  }

  static func unlockButtonTitle(biometry: BiometryKind) -> String {
    "Unlock with \(biometry.shortName)"
  }

  static func biometricPromptReason(forSite site: String?) -> String {
    if let site = site, !site.isEmpty {
      return "Unlock your Quark vault to fill your login for \(site)."
    }
    return "Unlock your Quark vault to view your saved logins."
  }

  static func suggestedSectionTitle(forSite site: String?) -> String {
    if let site = site, !site.isEmpty {
      return "Suggested for \(site)"
    }
    return suggestedSectionFallbackTitle
  }

  static func noMatchTitle(forSite site: String?) -> String {
    if let site = site, !site.isEmpty {
      return "No saved login for \(site)"
    }
    return "No matching saved login"
  }

  static let noMatchSubtitle =
    "You can search your other saved logins below, or open Quark to add one."

  static let emptyVaultTitle = "No saved logins yet"
  static let emptyVaultSubtitle =
    "Open Quark and add logins to your vault so they appear here."

  static func noSearchResultsTitle(query: String) -> String {
    "No logins match \"\(query)\""
  }

  static let noSearchResultsSubtitle =
    "Try a different website name or username."

  static let lockedNeedsSetupTitle = "Open Quark to unlock your vault"
  static func lockedNeedsSetupSubtitle(biometry: BiometryKind) -> String {
    "Open Quark, unlock your vault with your Quark password, and turn on \(biometry.shortName) unlock."
  }

  static let biometryChangedTitle = "Unlock once in Quark"
  static let biometryChangedSubtitle =
    "Your face or fingerprint settings changed. Open Quark and unlock your vault with your Quark password once."

  static let needsRefreshTitle = "Refresh your logins in Quark"
  static let needsRefreshSubtitle =
    "Your saved logins need a quick refresh. Open Quark and unlock your vault."

  static let checkVaultTitle = "Open Quark to check your vault"
  static let checkVaultSubtitle =
    "Your saved logins couldn't be verified on this device. Open Quark and unlock your vault to review them."

  static let fillFailedTitle = "Could not fill this login"
  static let fillFailedSubtitle =
    "Open Quark and unlock your vault, then try again."

  static let openQuarkFallbackNotice =
    "Switch to the Quark app on your Home Screen and unlock your vault with your Quark password."

  static let idleLockedTitle = "Vault locked"
  static func idleLockedSubtitle(biometry: BiometryKind) -> String {
    "Your vault locked while idle. Use \(biometry.shortName) to open it again."
  }

  static func staleFooter(lastSyncedAt: Date) -> String {
    let formatter = DateFormatter()
    formatter.dateStyle = .medium
    formatter.timeStyle = .none
    return "Last updated \(formatter.string(from: lastSyncedAt)). Open Quark to refresh."
  }
}
