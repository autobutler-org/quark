// cspell:ignore octocat
import AuthenticationServices
import Foundation
import XCTest

#if canImport(Runner)
  @testable import Runner
#endif

final class VaultAutofillReaderTests: XCTestCase {
  private func loadVectors() throws -> [String: Any] {
    let thisFile = URL(fileURLWithPath: #filePath)
    let repoRoot =
      thisFile
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .deletingLastPathComponent()
    let vectorURL = repoRoot.appendingPathComponent("test/testdata/vault_autofill_vectors.json")
    let data = try Data(contentsOf: vectorURL)
    let json = try JSONSerialization.jsonObject(with: data)
    return try XCTUnwrap(json as? [String: Any])
  }

  private func byteArray(_ raw: Any?) throws -> Data {
    let numbers = try XCTUnwrap(raw as? [NSNumber])
    return Data(numbers.map { UInt8(truncating: $0) })
  }

  private func b64(_ raw: Any?) throws -> Data {
    let str = try XCTUnwrap(raw as? String)
    return try XCTUnwrap(Data(base64Encoded: str))
  }

  func testWrapAndItemVectorsMatch() throws {
    let vectors = try loadVectors()
    let wrap = try XCTUnwrap(vectors["wrap"] as? [String: Any])
    let wrapKey = try byteArray(wrap["vaultWrapKey"])
    let wrapped = try b64(wrap["wrapped"])
    let expectedVaultKey = try byteArray(wrap["vaultKey"])

    XCTAssertEqual(VaultCrypto.unwrapVaultKey(wrapped, wrapKey: wrapKey), expectedVaultKey)

    let wrapRejections = try XCTUnwrap(wrap["rejections"] as? [[String: Any]])
    for rej in wrapRejections {
      let name = (rej["name"] as? String) ?? "wrap rejection"
      let badKey = try byteArray(rej["key"])
      let badWrapped = try b64(rej["wrapped"])
      XCTAssertNil(VaultCrypto.unwrapVaultKey(badWrapped, wrapKey: badKey), name)
    }

    let item = try XCTUnwrap(vectors["item"] as? [String: Any])
    let key = try byteArray(item["key"])
    let nonce = try b64(item["nonce"])
    let expectedSubkey = try b64(item["hChaCha20Subkey"])
    XCTAssertEqual(VaultCrypto.hChaCha20(key: key, nonce16: Data(nonce.prefix(16))), expectedSubkey)

    let plaintext = try XCTUnwrap(
      VaultCrypto.openItem(
        ciphertext: try b64(item["ciphertext"]),
        nonce: nonce,
        formatVersion: try XCTUnwrap(item["formatVersion"] as? Int),
        vaultKey: key
      )
    )
    XCTAssertEqual(String(data: plaintext, encoding: .utf8), item["plaintext"] as? String)

    let itemRejections = try XCTUnwrap(item["rejections"] as? [[String: Any]])
    for rej in itemRejections {
      let name = (rej["name"] as? String) ?? "item rejection"
      XCTAssertNil(
        VaultCrypto.openItem(
          ciphertext: try b64(rej["ciphertext"]),
          nonce: try b64(rej["nonce"]),
          formatVersion: try XCTUnwrap(rej["formatVersion"] as? Int),
          vaultKey: try byteArray(rej["key"])
        ),
        name
      )
    }
  }

  func testCacheSnapshotAndLegacyOmittedDecoding() throws {
    let vectors = try loadVectors()
    let fixture = try XCTUnwrap(vectors["cacheSnapshot"] as? [String: Any])
    let vaultKey = try byteArray(fixture["vaultKey"])

    let rawJson = try XCTUnwrap((fixture["json"] as? String)?.data(using: .utf8))
    let snapshot = try XCTUnwrap(VaultAutofillSnapshot.decode(rawJson))
    XCTAssertEqual(snapshot.counter, 0)
    XCTAssertNil(snapshot.manifest)

    let legacyRaw = try XCTUnwrap(
      (fixture["legacyOmittedManifestJson"] as? String)?.data(using: .utf8)
    )
    let legacySnapshot = try XCTUnwrap(VaultAutofillSnapshot.decode(legacyRaw))
    XCTAssertEqual(snapshot, legacySnapshot)

    let opened = try VaultAutofillReader.openSnapshot(snapshot, vaultKey: vaultKey)
    let expectedIds = try XCTUnwrap(fixture["expectedOpenedIds"] as? [NSNumber]).map {
      $0.int64Value
    }
    XCTAssertEqual(opened.map(\.id), expectedIds)

    let invalidSnapshots = try XCTUnwrap(fixture["invalidSnapshots"] as? [[String: Any]])
    for bad in invalidSnapshots {
      let name = (bad["name"] as? String) ?? "invalid snapshot"
      let badData = try XCTUnwrap((bad["json"] as? String)?.data(using: .utf8))
      XCTAssertNil(VaultAutofillSnapshot.decode(badData), name)
    }
  }

  func testManifestAutofillPrimitivesAndAllVerificationCases() throws {
    let vectors = try loadVectors()
    let section = try XCTUnwrap(vectors["manifestAutofill"] as? [String: Any])
    let vaultKey = try byteArray(section["vaultKey"])
    let expectedKeyFp = try b64(section["keyFingerprint"])
    let expectedManifestKey = try b64(section["manifestKey"])
    let matchUrl = try XCTUnwrap(section["matchUrl"] as? String)

    XCTAssertEqual(VaultCrypto.fingerprint(vaultKey: vaultKey), expectedKeyFp)
    XCTAssertEqual(VaultCrypto.manifestKey(vaultKey: vaultKey), expectedManifestKey)

    let items = try XCTUnwrap(section["items"] as? [[String: Any]])
    for row in items {
      let id = try XCTUnwrap(row["id"] as? NSNumber).int64Value
      let item = VaultCiphertextItem(
        id: id,
        ciphertext: try b64(row["ciphertext"]),
        nonce: try b64(row["nonce"]),
        formatVersion: try XCTUnwrap(row["formatVersion"] as? Int)
      )
      XCTAssertEqual(VaultIntegrity.itemDigest(item), try b64(row["itemDigest"]), "item \(id)")
    }

    for pinKey in ["pinCounter5", "pinCounter6"] {
      let pinObj = try XCTUnwrap(section[pinKey] as? [String: Any])
      let expectedCounter = try XCTUnwrap(pinObj["counter"] as? NSNumber).int64Value
      let expectedWrittenAt = try XCTUnwrap(pinObj["writtenAtMillis"] as? NSNumber).int64Value
      let manifestData = try b64(pinObj["manifest"])
      let expectedHeadHash = try b64(pinObj["headHash"])
      let encodedPinData = try b64(pinObj["encodedPin"])

      let parsedManifest = try XCTUnwrap(
        VaultIntegrity.parseAndVerify(data: manifestData, vaultKey: vaultKey),
        pinKey
      )
      XCTAssertEqual(parsedManifest.counter, expectedCounter, pinKey)
      XCTAssertEqual(parsedManifest.writtenAtMillis, expectedWrittenAt, pinKey)
      XCTAssertEqual(parsedManifest.headHash, expectedHeadHash, pinKey)

      let decodedPin = try XCTUnwrap(VaultIntegrityPin.decode(encodedPinData), pinKey)
      XCTAssertEqual(decodedPin.counter, expectedCounter, pinKey)
      XCTAssertEqual(decodedPin.writtenAtMillis, expectedWrittenAt, pinKey)
      XCTAssertEqual(decodedPin.keyFp, expectedKeyFp, pinKey)
      XCTAssertEqual(decodedPin.headHash, expectedHeadHash, pinKey)
      XCTAssertEqual(decodedPin.encode(), encodedPinData, pinKey)
    }

    let cases = try XCTUnwrap(section["cases"] as? [[String: Any]])
    XCTAssertFalse(cases.isEmpty)

    for testCase in cases {
      let name = try XCTUnwrap(testCase["name"] as? String)
      let snapshotData = try XCTUnwrap((testCase["snapshotJson"] as? String)?.data(using: .utf8))
      let snapshot = try XCTUnwrap(VaultAutofillSnapshot.decode(snapshotData), name)

      let headPinResult: VaultHeadPinReadResult
      if let rawPin = testCase["headPin"] as? String {
        let pinData = try XCTUnwrap(Data(base64Encoded: rawPin), name)
        if let decoded = VaultIntegrityPin.decode(pinData) {
          headPinResult = .present(decoded)
        } else {
          headPinResult = .corrupt
        }
      } else {
        headPinResult = .absent
      }

      let expectOk = try XCTUnwrap(testCase["expectOk"] as? Bool)
      if expectOk {
        let opened = try VaultAutofillReader.openSnapshot(
          snapshot,
          vaultKey: vaultKey,
          headPinResult: headPinResult
        )
        let expectedOpenedIds = try XCTUnwrap(testCase["expectedOpenedIds"] as? [NSNumber]).map {
          $0.int64Value
        }
        XCTAssertEqual(opened.map(\.id), expectedOpenedIds, name)

        let matched = try VaultAutofillReader.matchingEntries(
          in: snapshot,
          vaultKey: vaultKey,
          for: matchUrl,
          headPinResult: headPinResult
        )
        let expectedMatchIds = try XCTUnwrap(testCase["expectedGithubMatchIds"] as? [NSNumber])
          .map { $0.int64Value }
        XCTAssertEqual(matched.map(\.id), expectedMatchIds, name)
      } else {
        let expectedCode = try XCTUnwrap(testCase["expectedError"] as? String)
        let expectedError: VaultAutofillError =
          expectedCode == "fingerprintMismatch" ? .fingerprintMismatch : .integrityFailed

        XCTAssertThrowsError(
          try VaultAutofillReader.openSnapshot(
            snapshot,
            vaultKey: vaultKey,
            headPinResult: headPinResult
          ),
          name
        ) { error in
          XCTAssertEqual(error as? VaultAutofillError, expectedError, name)
        }

        XCTAssertThrowsError(
          try VaultAutofillReader.matchingEntries(
            in: snapshot,
            vaultKey: vaultKey,
            for: matchUrl,
            headPinResult: headPinResult
          ),
          name
        ) { error in
          XCTAssertEqual(error as? VaultAutofillError, expectedError, name)
        }

        if !name.contains("tampered manifest MAC") {
          XCTAssertFalse(
            VaultIntegrity.verifyPreUnlock(
              snapshot: snapshot,
              expectedFingerprint: expectedKeyFp,
              headPinResult: headPinResult
            ),
            name
          )
        }
      }
    }
  }

  func testKeystoreChannelReadHeadPinDistinguishesAbsentCorruptAndStorageError() throws {
    let vectors = try loadVectors()
    let section = try XCTUnwrap(vectors["manifestAutofill"] as? [String: Any])
    let pinObj = try XCTUnwrap(section["pinCounter5"] as? [String: Any])
    let validPinData = try b64(pinObj["encodedPin"])
    let accountKey = "acct_" + String(repeating: "a", count: 64)

    // errSecItemNotFound in both shared group and ungrouped fallback -> .absent
    let absent = VaultHeadPinKeychain.readHeadPin(
      accountKey: accountKey,
      sharedGroup: "TEAM123.org.autobutler.quark.shared",
      copyMatching: { _, _ in errSecItemNotFound }
    )
    XCTAssertEqual(absent, .absent)

    // Valid 65-byte pin in shared group -> .present
    let present = VaultHeadPinKeychain.readHeadPin(
      accountKey: accountKey,
      sharedGroup: "TEAM123.org.autobutler.quark.shared",
      copyMatching: { _, itemPtr in
        itemPtr?.pointee = validPinData as CFData
        return errSecSuccess
      }
    )
    XCTAssertEqual(present, .present(validPinData))

    // Wrong-length or malformed data on errSecSuccess -> .corrupt
    let wrongLen = VaultHeadPinKeychain.readHeadPin(
      accountKey: accountKey,
      sharedGroup: nil,
      copyMatching: { _, itemPtr in
        itemPtr?.pointee = Data([1, 2, 3]) as CFData
        return errSecSuccess
      }
    )
    if case .corrupt = wrongLen {} else {
      XCTFail("Expected .corrupt for wrong-length data, got \(wrongLen)")
    }

    // errSecDecode -> .corrupt
    let decodeErr = VaultHeadPinKeychain.readHeadPin(
      accountKey: accountKey,
      sharedGroup: nil,
      copyMatching: { _, _ in errSecDecode }
    )
    if case .corrupt = decodeErr {} else {
      XCTFail("Expected .corrupt for errSecDecode, got \(decodeErr)")
    }

    // Non-errSecItemNotFound Keychain error -> .storageError
    let lockedErr = VaultHeadPinKeychain.readHeadPin(
      accountKey: accountKey,
      sharedGroup: nil,
      copyMatching: { _, _ in errSecInteractionNotAllowed }
    )
    XCTAssertEqual(lockedErr, .storageError(errSecInteractionNotAllowed))

    // Legacy fallback error when shared group returns errSecItemNotFound -> .storageError
    var calls = 0
    let legacyStorageErr = VaultHeadPinKeychain.readHeadPin(
      accountKey: accountKey,
      sharedGroup: "TEAM123.org.autobutler.quark.shared",
      copyMatching: { _, _ in
        calls += 1
        return calls == 1 ? errSecItemNotFound : errSecInteractionNotAllowed
      }
    )
    XCTAssertEqual(legacyStorageErr, .storageError(errSecInteractionNotAllowed))
  }
}

final class VaultAutofillSecurityTests: XCTestCase {
  private var repoRoot: URL {
    URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .deletingLastPathComponent()
  }

  private func stripComments(_ source: String) -> String {
    let withoutBlocks = source.replacingOccurrences(
      of: #"/\*[\s\S]*?\*/"#,
      with: "",
      options: .regularExpression
    )
    return withoutBlocks.replacingOccurrences(
      of: #"//.*"#,
      with: "",
      options: .regularExpression
    )
  }

  private func hasForbiddenSwiftLogging(_ source: String) -> Bool {
    let code = stripComments(source)
    return code.range(
      of: #"\b(?:print|debugPrint|dump|NSLog|os_log|Logger)\s*\(|\bimport\s+os\b"#,
      options: .regularExpression
    ) != nil
  }

  func testVaultCryptoWipeAndModelDescriptionsRedactSecrets() throws {
    var secret = Data([0x11, 0x22, 0x33, 0x44])
    VaultCrypto.wipe(&secret)
    XCTAssertTrue(secret.allSatisfy { $0 == 0 })

    var empty = Data()
    VaultCrypto.wipe(&empty)
    XCTAssertTrue(empty.isEmpty)

    let field = VaultCustomField(label: "Secret PIN", value: "9876", hidden: true)
    let item = VaultItemData(
      kind: .entry,
      name: "Example Bank",
      url: "https://login.example.com",
      username: "grace@example.com",
      password: "super-secret-password",
      notes: "private-note",
      totpSecret: "JBSWY3DPEHPK3PXP",
      customFields: [field]
    )

    let descriptions = [
      String(describing: item),
      String(reflecting: item),
      String(describing: field),
      String(reflecting: field),
    ].joined(separator: " ")

    for sensitive in [
      "Example Bank",
      "login.example.com",
      "grace@example.com",
      "super-secret-password",
      "private-note",
      "JBSWY3DPEHPK3PXP",
      "Secret PIN",
      "9876",
    ] {
      XCTAssertFalse(descriptions.contains(sensitive), "leaked \(sensitive)")
    }

    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("quark-vault-store-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let validAccountKey = "acct_" + String(repeating: "a", count: 64)
    try Data("{}".utf8).write(to: tempDir.appendingPathComponent("\(validAccountKey).json"))
    try Data("{}".utf8).write(to: tempDir.appendingPathComponent("not-an-account.json"))

    let store = VaultKeychainStore()
    XCTAssertEqual(store.listCachedAccountKeys(in: tempDir), [validAccountKey])
    XCTAssertThrowsError(try store.readSnapshot(accountKey: "../escape", in: tempDir)) { error in
      XCTAssertEqual(error as? VaultAutofillError, .unavailable)
    }
    XCTAssertThrowsError(try store.readSnapshot(accountKey: validAccountKey, in: tempDir)) { error in
      XCTAssertEqual(error as? VaultAutofillError, .malformedCache)
    }
  }

  #if QUARK_STANDALONE_XCTEST
    func testCredentialIdentityRecordSearchAndRedaction() {
      let validAccount = "acct_" + String(repeating: "0", count: 64)
      let parsed = CredentialIdentityRecord.parse("\(validAccount):42")
      XCTAssertEqual(parsed, CredentialIdentityRecord(accountKey: validAccount, itemId: 42))
      XCTAssertEqual(parsed?.rawValue, "\(validAccount):42")

      XCTAssertEqual(
        CredentialIdentityRecord.parse("99"),
        CredentialIdentityRecord(accountKey: nil, itemId: 99)
      )
      XCTAssertNil(CredentialIdentityRecord.parse(""))
      XCTAssertNil(CredentialIdentityRecord.parse("\(validAccount):0"))
      XCTAssertNil(CredentialIdentityRecord.parse("\(validAccount):-5"))
      XCTAssertNil(CredentialIdentityRecord.parse("bad_account:42"))

      let entry = CredentialListEntry(
        accountKey: validAccount,
        accountLabel: "grace",
        itemId: 7,
        name: "Example Bank",
        username: "grace@example.com",
        url: "https://login.example.com",
        urlHost: "login.example.com",
        matchesRequestedService: true,
        isExactHostMatch: true
      )
      for rendered in [String(describing: entry), String(reflecting: entry)] {
        XCTAssertFalse(rendered.contains("Example Bank"))
        XCTAssertFalse(rendered.contains("grace@example.com"))
        XCTAssertFalse(rendered.contains("login.example.com"))
        XCTAssertFalse(rendered.contains(validAccount))
      }

      let id = ASCredentialServiceIdentifier(identifier: "https://login.example.com/auth", type: .URL)
      XCTAssertEqual(CredentialSearch.displayHost(for: [id]), "login.example.com")
      XCTAssertTrue(CredentialSearch.matches(entry: entry, query: "bank example"))
      XCTAssertFalse(CredentialSearch.matches(entry: entry, query: "other"))

      let sections = CredentialSearch.sections(
        entries: [entry],
        query: "",
        requestedSiteHost: "login.example.com"
      )
      XCTAssertEqual(sections.count, 1)
      XCTAssertEqual(sections.first?.kind, .suggested)

      let expectation = expectation(description: "empty cache needs unlock in app")
      let session = CredentialVaultSession(
        store: VaultKeychainStore(appGroupIdentifier: "group.org.autobutler.quark.nonexistent.test")
      )
      session.checkAvailability { availability in
        XCTAssertEqual(availability, .needsUnlockInApp)
        expectation.fulfill()
      }
      wait(for: [expectation], timeout: 5.0)
    }
  #endif

  func testNativeIOSSourcesEnforceNoSecretLoggingAndQuickTypeGuardrails() throws {
    XCTAssertTrue(hasForbiddenSwiftLogging(#"print("secret")"#))
    XCTAssertTrue(hasForbiddenSwiftLogging(#"debugPrint(entry)"#))
    XCTAssertTrue(hasForbiddenSwiftLogging(#"NSLog("%@", username)"#))
    XCTAssertTrue(hasForbiddenSwiftLogging(#"os_log("domain")"#))
    XCTAssertTrue(hasForbiddenSwiftLogging(#"Logger().info("secret")"#))
    XCTAssertTrue(hasForbiddenSwiftLogging("import os.log"))
    XCTAssertFalse(
      hasForbiddenSwiftLogging(
        """
        /// Never calls print(secret), NSLog, or os_log.
        let fp = VaultCrypto.fingerprint(vaultKey: key)
        """
      )
    )

    let credentialProviderDir = repoRoot.appendingPathComponent("ios/CredentialProvider")
    let credentialProviderFiles = try FileManager.default
      .contentsOfDirectory(at: credentialProviderDir, includingPropertiesForKeys: nil)
      .filter { $0.pathExtension == "swift" }
      .sorted { $0.lastPathComponent < $1.lastPathComponent }
    XCTAssertGreaterThanOrEqual(credentialProviderFiles.count, 6)

    let guardedFiles =
      [
        repoRoot.appendingPathComponent("ios/Shared/VaultAutofillReader.swift"),
        repoRoot.appendingPathComponent("ios/Runner/VaultAutofillQuickTypeChannel.swift"),
        repoRoot.appendingPathComponent("ios/Runner/VaultKeystoreChannel.swift"),
      ] + credentialProviderFiles

    for fileURL in guardedFiles {
      let raw = try String(contentsOf: fileURL, encoding: .utf8)
      XCTAssertFalse(
        hasForbiddenSwiftLogging(raw),
        "Forbidden logging call in \(fileURL.lastPathComponent)"
      )
      XCTAssertTrue(hasForbiddenSwiftLogging(raw + "\nprint(\"leak\")"))
    }

    let quickTypeRaw = try String(
      contentsOf: repoRoot.appendingPathComponent("ios/Runner/VaultAutofillQuickTypeChannel.swift"),
      encoding: .utf8
    )
    let quickTypeCode = stripComments(quickTypeRaw)
    XCTAssertTrue(quickTypeCode.contains("guard state.isEnabled"))
    XCTAssertTrue(quickTypeCode.contains("allowedIdentityKeys"))
    XCTAssertFalse(quickTypeCode.contains("\"password\""))
    XCTAssertFalse(quickTypeCode.contains("CryptoKit"))
    XCTAssertTrue(quickTypeCode.contains("accountPart.hasPrefix(\"acct_\")"))
    XCTAssertTrue(quickTypeCode.contains("accountPart.count == 69"))

    let helperCode = stripComments(
      try String(
        contentsOf: repoRoot.appendingPathComponent(
          "ios/CredentialProvider/CredentialIdentityStoreHelper.swift"
        ),
        encoding: .utf8
      )
    )
    XCTAssertTrue(helperCode.contains(#"\(accountKey):\(itemId)"#))

    let providerVCCode = stripComments(
      try String(
        contentsOf: repoRoot.appendingPathComponent(
          "ios/CredentialProvider/CredentialProviderViewController.swift"
        ),
        encoding: .utf8
      )
    )
    XCTAssertTrue(providerVCCode.contains(".userInteractionRequired"))

    let sessionCode = stripComments(
      try String(
        contentsOf: repoRoot.appendingPathComponent(
          "ios/CredentialProvider/CredentialVaultSession.swift"
        ),
        encoding: .utf8
      )
    )
    XCTAssertTrue(sessionCode.contains("localizedFallbackTitle = \"\""))
    XCTAssertTrue(sessionCode.contains("VaultCrypto.wipe(&"))
  }
}
