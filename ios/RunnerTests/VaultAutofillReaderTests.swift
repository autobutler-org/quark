// cspell:ignore octocat
import Foundation
import XCTest

@testable import Runner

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
}
