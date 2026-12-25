import AuthenticationServices
import Foundation
import LocalAuthentication

/// Coordinates biometric authentication, shared App Group cache reads, and
/// on-demand single-item decryption for the iOS AutoFill extension (#3598).
///
/// All cryptography, host matching, JSON decoding, and Keychain access live in
/// `ios/Shared/VaultAutofillReader.swift` (#3597). This session never runs
/// Argon2id, never contacts the Quark server, never writes plaintext to disk,
/// and never holds plaintext passwords across the credential list.
final class CredentialVaultSession {
  /// Result of inspecting the shared cache before prompting for biometrics.
  enum CacheAvailability: Equatable {
    /// At least one cached account snapshot matches its Keychain fingerprint and
    /// passes pre-unlock manifest/head-pin verification.
    case ready(accountCount: Int)
    /// No App Group container, no cached snapshots, or no Keychain key exists.
    case needsUnlockInApp
    /// A cached snapshot exists, but is malformed or disagrees with the Keychain
    /// fingerprint and must be refreshed by opening Quark.
    case needsRefreshInApp
    /// A cached snapshot or stored head pin failed vault integrity verification
    /// and requires opening Quark to review the vault (#5486).
    case needsIntegrityCheckInApp
  }

  /// Decrypted, password-free list payload returned after biometric unlock.
  struct UnlockedVault {
    let entries: [CredentialListEntry]
    let oldestStaleDate: Date?
    let hasMultipleAccounts: Bool
  }

  /// Outcome of resolving a QuickType identity request (#3599 ready).
  enum IdentityResolution {
    case credential(ASPasswordCredential)
    /// The specific QuickType entry was removed or changed; reuse the same
    /// authenticated session to show the credential list without a second
    /// biometric prompt.
    case fallbackList(UnlockedVault)
  }

  private let store: VaultKeychainStore
  private let queue = DispatchQueue(
    label: "org.autobutler.quark.credential_provider.session",
    qos: .userInitiated
  )

  // Guarded by `queue`. Never stores plaintext passwords or raw vault keys.
  private var activeContext: LAContext?
  private var ciphertextIndex: [String: [Int64: VaultCiphertextItem]] = [:]
  private var snapshotFingerprints: [String: Data] = [:]

  init(store: VaultKeychainStore = CredentialProviderConfig.makeKeychainStore()) {
    self.store = store
  }

  deinit {
    activeContext?.invalidate()
  }

  /// Checks whether at least one valid encrypted cache file and matching
  /// Keychain key are present, without showing any biometric prompt.
  func checkAvailability(completion: @escaping (CacheAvailability) -> Void) {
    queue.async { [store] in
      let availability = Self.inspectAvailability(store: store)
      DispatchQueue.main.async {
        completion(availability)
      }
    }
  }

  /// Prompts for Face ID or Touch ID once, loads each cached account's vault
  /// key, opens only the metadata needed to display and search the credential
  /// list, and zeroes every key and plaintext buffer before returning.
  func unlockAndLoadEntries(
    for serviceIdentifiers: [ASCredentialServiceIdentifier],
    reason: String,
    completion: @escaping (Result<UnlockedVault, VaultAutofillError>) -> Void
  ) {
    queue.async { [weak self] in
      guard let self = self else { return }
      let accountKeys = self.store.listCachedAccountKeys()
      guard !accountKeys.isEmpty else {
        DispatchQueue.main.async { completion(.failure(.unavailable)) }
        return
      }

      self.evaluateBiometrics(reason: reason) { authResult in
        self.queue.async {
          switch authResult {
          case let .failure(error):
            DispatchQueue.main.async { completion(.failure(error)) }
          case let .success(context):
            let result = self.loadUnlockedVault(
              accountKeys: accountKeys,
              serviceIdentifiers: serviceIdentifiers,
              context: context
            )
            if case .success = result {
              self.activeContext?.invalidate()
              self.activeContext = context
            } else {
              context.invalidate()
            }
            DispatchQueue.main.async { completion(result) }
          }
        }
      }
    }
  }

  /// Decrypts only the chosen vault entry on demand and returns its
  /// `ASPasswordCredential`, wiping the vault key and plaintext immediately.
  func resolvePasswordCredential(
    for entry: CredentialListEntry,
    reason: String,
    completion: @escaping (Result<ASPasswordCredential, VaultAutofillError>) -> Void
  ) {
    queue.async { [weak self] in
      guard let self = self else { return }
      guard let ciphertextItem = self.ciphertextIndex[entry.accountKey]?[entry.itemId],
        let expectedFingerprint = self.snapshotFingerprints[entry.accountKey]
      else {
        DispatchQueue.main.async { completion(.failure(.unavailable)) }
        return
      }

      if let context = self.activeContext {
        switch self.decryptSingleCredential(
          accountKey: entry.accountKey,
          ciphertextItem: ciphertextItem,
          expectedFingerprint: expectedFingerprint,
          context: context
        ) {
        case let .success(credential):
          DispatchQueue.main.async { completion(.success(credential)) }
          return
        case .failure(.canceled):
          DispatchQueue.main.async { completion(.failure(.canceled)) }
          return
        case .failure(.integrityFailed):
          DispatchQueue.main.async { completion(.failure(.integrityFailed)) }
          return
        case .failure(.fingerprintMismatch), .failure(.malformedCache):
          DispatchQueue.main.async { completion(.failure(.fingerprintMismatch)) }
          return
        case .failure(.invalidated), .failure(.unavailable), .failure(.failed):
          // The prior LAContext may have expired while the user browsed the
          // list; re-evaluate biometrics once before failing closed.
          self.activeContext?.invalidate()
          self.activeContext = nil
        }
      }

      self.evaluateBiometrics(reason: reason) { authResult in
        self.queue.async {
          switch authResult {
          case let .failure(error):
            DispatchQueue.main.async { completion(.failure(error)) }
          case let .success(context):
            let result = self.decryptSingleCredential(
              accountKey: entry.accountKey,
              ciphertextItem: ciphertextItem,
              expectedFingerprint: expectedFingerprint,
              context: context
            )
            if case .success = result {
              self.activeContext?.invalidate()
              self.activeContext = context
            } else {
              context.invalidate()
            }
            DispatchQueue.main.async { completion(result) }
          }
        }
      }
    }
  }

  /// Unlocks with biometrics and resolves a specific
  /// `ASPasswordCredentialIdentity` tapped from QuickType (#3599 ready),
  /// decrypting only the referenced item when `recordIdentifier` names an ID.
  func unlockAndResolveIdentity(
    _ identity: ASPasswordCredentialIdentity,
    reason: String,
    completion: @escaping (Result<IdentityResolution, VaultAutofillError>) -> Void
  ) {
    queue.async { [weak self] in
      guard let self = self else { return }
      let allAccountKeys = self.store.listCachedAccountKeys()
      guard !allAccountKeys.isEmpty else {
        DispatchQueue.main.async { completion(.failure(.unavailable)) }
        return
      }

      let parsedRecord = CredentialIdentityRecord.parse(identity.recordIdentifier)
      let candidateAccounts: [String]
      if let targetAccount = parsedRecord?.accountKey {
        candidateAccounts = allAccountKeys.contains(targetAccount) ? [targetAccount] : []
      } else {
        candidateAccounts = allAccountKeys
      }

      self.evaluateBiometrics(reason: reason) { authResult in
        self.queue.async {
          switch authResult {
          case let .failure(error):
            DispatchQueue.main.async { completion(.failure(error)) }
          case let .success(context):
            let fastResult = self.findCredentialForIdentity(
              identity,
              record: parsedRecord,
              accountKeys: candidateAccounts,
              context: context
            )
            switch fastResult {
            case let .success(.credential(credential)):
              context.invalidate()
              DispatchQueue.main.async { completion(.success(.credential(credential))) }
            case .success(.fallbackList):
              let listResult = self.loadUnlockedVault(
                accountKeys: allAccountKeys,
                serviceIdentifiers: [identity.serviceIdentifier],
                context: context
              )
              switch listResult {
              case let .success(unlocked):
                self.activeContext?.invalidate()
                self.activeContext = context
                DispatchQueue.main.async { completion(.success(.fallbackList(unlocked))) }
              case let .failure(error):
                context.invalidate()
                DispatchQueue.main.async { completion(.failure(error)) }
              }
            case let .failure(error):
              context.invalidate()
              DispatchQueue.main.async { completion(.failure(error)) }
            }
          }
        }
      }
    }
  }

  /// Invalidates the authenticated `LAContext` and clears all cached
  /// references held in memory for this presentation.
  func lock() {
    queue.async { [weak self] in
      guard let self = self else { return }
      self.activeContext?.invalidate()
      self.activeContext = nil
      self.ciphertextIndex.removeAll()
      self.snapshotFingerprints.removeAll()
    }
  }

  // MARK: - Private Helpers

  private static func inspectAvailability(store: VaultKeychainStore) -> CacheAvailability {
    let accountKeys = store.listCachedAccountKeys()
    guard !accountKeys.isEmpty else {
      return .needsUnlockInApp
    }

    var readyAccounts = 0
    var sawMalformedOrMismatch = false
    var sawIntegrityFailure = false
    for accountKey in accountKeys {
      let snapshot: VaultAutofillSnapshot
      do {
        snapshot = try store.readSnapshot(accountKey: accountKey)
      } catch VaultAutofillError.malformedCache {
        sawMalformedOrMismatch = true
        continue
      } catch {
        continue
      }

      guard let storedFingerprint = store.readFingerprint(accountKey: accountKey) else {
        continue
      }
      guard VaultCrypto.constantTimeEqual(storedFingerprint, snapshot.keyFingerprint) else {
        sawMalformedOrMismatch = true
        continue
      }
      let headPinResult = store.readHeadPin(accountKey: accountKey)
      if VaultIntegrity.verifyPreUnlock(
        snapshot: snapshot,
        expectedFingerprint: storedFingerprint,
        headPinResult: headPinResult
      ) {
        readyAccounts += 1
      } else {
        sawIntegrityFailure = true
      }
    }

    if readyAccounts > 0 {
      return .ready(accountCount: readyAccounts)
    }
    if sawIntegrityFailure {
      return .needsIntegrityCheckInApp
    }
    if sawMalformedOrMismatch {
      return .needsRefreshInApp
    }
    return .needsUnlockInApp
  }

  private func evaluateBiometrics(
    reason: String,
    completion: @escaping (Result<LAContext, VaultAutofillError>) -> Void
  ) {
    let context = LAContext()
    // Match `VaultKeystoreChannel.swift` and #3633 Decision 2: exclude device
    // passcode fallback so `.biometryCurrentSet` remains enforced.
    context.localizedFallbackTitle = ""

    var laError: NSError?
    guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &laError)
    else {
      let code = (laError as? LAError)?.code
      if code == .biometryNotEnrolled || code == .passcodeNotSet {
        completion(.failure(.invalidated))
      } else {
        completion(.failure(.unavailable))
      }
      return
    }

    context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: reason) {
      success, evalError in
      guard success else {
        context.invalidate()
        let code = (evalError as? LAError)?.code
        switch code {
        case .userCancel, .appCancel, .systemCancel:
          completion(.failure(.canceled))
        case .biometryNotEnrolled, .passcodeNotSet:
          completion(.failure(.invalidated))
        default:
          completion(.failure(.failed))
        }
        return
      }
      completion(.success(context))
    }
  }

  private func loadUnlockedVault(
    accountKeys: [String],
    serviceIdentifiers: [ASCredentialServiceIdentifier],
    context: LAContext
  ) -> Result<UnlockedVault, VaultAutofillError> {
    var snapshots: [(accountKey: String, snapshot: VaultAutofillSnapshot)] = []
    var lastError: VaultAutofillError = .unavailable

    for accountKey in accountKeys {
      do {
        let snapshot = try store.readSnapshot(accountKey: accountKey)
        snapshots.append((accountKey, snapshot))
      } catch let error as VaultAutofillError {
        lastError = error
      } catch {
        lastError = .failed
      }
    }

    guard !snapshots.isEmpty else {
      return .failure(lastError)
    }

    let usernameCounts = Dictionary(
      snapshots.map { ($0.snapshot.username.lowercased(), 1) },
      uniquingKeysWith: +
    )

    var newIndex: [String: [Int64: VaultCiphertextItem]] = [:]
    var newFingerprints: [String: Data] = [:]
    var entries: [CredentialListEntry] = []
    var unlockedAccounts = 0
    var oldestStaleDate: Date?
    let now = Date()

    for (accountKey, snapshot) in snapshots {
      if let storedFingerprint = store.readFingerprint(accountKey: accountKey),
        !VaultCrypto.constantTimeEqual(storedFingerprint, snapshot.keyFingerprint)
      {
        lastError = .fingerprintMismatch
        continue
      }

      var loaded: (key: Data, fingerprint: Data)
      do {
        loaded = try store.loadKey(accountKey: accountKey, context: context)
      } catch let error as VaultAutofillError {
        lastError = error
        continue
      } catch {
        lastError = .failed
        continue
      }
      defer { VaultCrypto.wipe(&loaded.key) }

      guard VaultCrypto.constantTimeEqual(loaded.fingerprint, snapshot.keyFingerprint) else {
        lastError = .fingerprintMismatch
        continue
      }

      let headPinResult = store.readHeadPin(accountKey: accountKey)
      do {
        try VaultAutofillReader.verifySnapshot(
          snapshot,
          vaultKey: loaded.key,
          headPinResult: headPinResult
        )
      } catch let error as VaultAutofillError {
        lastError = error
        continue
      } catch {
        lastError = .integrityFailed
        continue
      }

      unlockedAccounts += 1
      newFingerprints[accountKey] = snapshot.keyFingerprint
      if snapshot.isStale(at: now) {
        if let currentOldest = oldestStaleDate {
          oldestStaleDate = min(currentOldest, snapshot.syncedAt)
        } else {
          oldestStaleDate = snapshot.syncedAt
        }
      }

      let label: String
      if (usernameCounts[snapshot.username.lowercased()] ?? 0) > 1 {
        let host = VaultHosts.hostOf(snapshot.host)
        label = host.isEmpty ? snapshot.username : "\(snapshot.username) (\(host))"
      } else {
        label = snapshot.username
      }

      var accountCiphertexts: [Int64: VaultCiphertextItem] = [:]
      accountCiphertexts.reserveCapacity(snapshot.items.count)

      for item in snapshot.items {
        guard item.formatVersion == VaultCrypto.formatVersion else { continue }
        autoreleasepool {
          guard
            var plaintext = VaultCrypto.openItem(
              ciphertext: item.ciphertext,
              nonce: item.nonce,
              formatVersion: item.formatVersion,
              vaultKey: loaded.key
            )
          else {
            return
          }
          defer { VaultCrypto.wipe(&plaintext) }
          guard let decoded = VaultItemData.decode(plaintext),
            decoded.kind == .entry
          else {
            return
          }

          accountCiphertexts[item.id] = item
          let match = CredentialSearch.matchKind(
            for: decoded,
            serviceIdentifiers: serviceIdentifiers
          )
          entries.append(
            CredentialListEntry(
              accountKey: accountKey,
              accountLabel: label,
              itemId: item.id,
              name: decoded.name,
              username: decoded.username,
              url: decoded.url,
              urlHost: decoded.urlHost,
              matchesRequestedService: match.matches,
              isExactHostMatch: match.isExactHost
            )
          )
        }
      }

      newIndex[accountKey] = accountCiphertexts
    }

    guard unlockedAccounts > 0 else {
      return .failure(lastError)
    }

    self.ciphertextIndex = newIndex
    self.snapshotFingerprints = newFingerprints
    return .success(
      UnlockedVault(
        entries: entries,
        oldestStaleDate: oldestStaleDate,
        hasMultipleAccounts: unlockedAccounts > 1
      )
    )
  }

  private func decryptSingleCredential(
    accountKey: String,
    ciphertextItem: VaultCiphertextItem,
    expectedFingerprint: Data,
    context: LAContext
  ) -> Result<ASPasswordCredential, VaultAutofillError> {
    let snapshot: VaultAutofillSnapshot
    do {
      snapshot = try store.readSnapshot(accountKey: accountKey)
    } catch let error as VaultAutofillError {
      return .failure(error)
    } catch {
      return .failure(.failed)
    }

    guard VaultCrypto.constantTimeEqual(snapshot.keyFingerprint, expectedFingerprint) else {
      return .failure(.fingerprintMismatch)
    }

    let headPinResult = store.readHeadPin(accountKey: accountKey)
    var loaded: (key: Data, fingerprint: Data)
    do {
      loaded = try store.loadKey(accountKey: accountKey, context: context)
    } catch let error as VaultAutofillError {
      return .failure(error)
    } catch {
      return .failure(.failed)
    }
    defer { VaultCrypto.wipe(&loaded.key) }

    guard VaultCrypto.constantTimeEqual(loaded.fingerprint, expectedFingerprint) else {
      return .failure(.fingerprintMismatch)
    }

    do {
      try VaultAutofillReader.verifySnapshot(
        snapshot,
        vaultKey: loaded.key,
        headPinResult: headPinResult
      )
    } catch let error as VaultAutofillError {
      return .failure(error)
    } catch {
      return .failure(.integrityFailed)
    }

    guard
      let verifiedItem = snapshot.items.first(where: { $0.id == ciphertextItem.id }),
      verifiedItem == ciphertextItem,
      var plaintext = VaultCrypto.openItem(
        ciphertext: verifiedItem.ciphertext,
        nonce: verifiedItem.nonce,
        formatVersion: verifiedItem.formatVersion,
        vaultKey: loaded.key
      )
    else {
      return .failure(.integrityFailed)
    }
    defer { VaultCrypto.wipe(&plaintext) }

    guard let decoded = VaultItemData.decode(plaintext),
      decoded.kind == .entry
    else {
      return .failure(.malformedCache)
    }

    return .success(ASPasswordCredential(user: decoded.username, password: decoded.password))
  }

  private func findCredentialForIdentity(
    _ identity: ASPasswordCredentialIdentity,
    record: CredentialIdentityRecord?,
    accountKeys: [String],
    context: LAContext
  ) -> Result<IdentityResolution, VaultAutofillError> {
    var lastError: VaultAutofillError?
    var unlockedAny = false

    for accountKey in accountKeys {
      let snapshot: VaultAutofillSnapshot
      do {
        snapshot = try store.readSnapshot(accountKey: accountKey)
      } catch let error as VaultAutofillError {
        lastError = error
        continue
      } catch {
        lastError = .failed
        continue
      }

      var loaded: (key: Data, fingerprint: Data)
      do {
        loaded = try store.loadKey(accountKey: accountKey, context: context)
      } catch let error as VaultAutofillError {
        lastError = error
        continue
      } catch {
        lastError = .failed
        continue
      }
      defer { VaultCrypto.wipe(&loaded.key) }

      guard VaultCrypto.constantTimeEqual(loaded.fingerprint, snapshot.keyFingerprint) else {
        lastError = .fingerprintMismatch
        continue
      }

      let headPinResult = store.readHeadPin(accountKey: accountKey)
      do {
        try VaultAutofillReader.verifySnapshot(
          snapshot,
          vaultKey: loaded.key,
          headPinResult: headPinResult
        )
      } catch let error as VaultAutofillError {
        lastError = error
        continue
      } catch {
        lastError = .integrityFailed
        continue
      }
      unlockedAny = true

      // Fast path (#3599): decrypt only the single item named by `recordIdentifier`.
      if let targetId = record?.itemId,
        let targetItem = snapshot.items.first(where: { $0.id == targetId }),
        targetItem.formatVersion == VaultCrypto.formatVersion
      {
        var matchedCredential: ASPasswordCredential?
        autoreleasepool {
          guard
            var plaintext = VaultCrypto.openItem(
              ciphertext: targetItem.ciphertext,
              nonce: targetItem.nonce,
              formatVersion: targetItem.formatVersion,
              vaultKey: loaded.key
            )
          else {
            return
          }
          defer { VaultCrypto.wipe(&plaintext) }
          guard let decoded = VaultItemData.decode(plaintext),
            decoded.kind == .entry,
            decoded.matchMode != .never,
            VaultHosts.matches(url: identity.serviceIdentifier.identifier, item: decoded)
          else {
            return
          }
          if !identity.user.isEmpty && decoded.username != identity.user {
            return
          }
          matchedCredential = ASPasswordCredential(
            user: decoded.username,
            password: decoded.password
          )
        }
        if let credential = matchedCredential {
          return .success(.credential(credential))
        }
      }
    }

    if unlockedAny || accountKeys.isEmpty {
      return .success(
        .fallbackList(
          UnlockedVault(entries: [], oldestStaleDate: nil, hasMultipleAccounts: false)
        )
      )
    }
    return .failure(lastError ?? .unavailable)
  }
}
