import CryptoKit
import Foundation
import LocalAuthentication
import Security

/// Native iOS reader for Quark's shared encrypted autofill vault (#3597).
///
/// Designed as a single self-contained file under `ios/Shared/` that both
/// `Runner` and the `CredentialProvider` AutoFill extension can include with
/// zero third-party dependencies, using only Apple platform frameworks
/// (`CryptoKit`, `Foundation`, `LocalAuthentication`, `Security`).
///
/// Wire and storage parity:
/// - Vault item encryption: `lib/services/account_crypto.dart`
///   (`XChaCha20-Poly1305` = `HChaCha20` + `CryptoKit.ChaChaPoly`, with
///   additional data `utf8("quark-vault-item-v1") || 0x00 || formatVersion`).
/// - Vault key fingerprint: `AccountCrypto.vaultKeyFingerprint` (16-byte keyed
///   BLAKE2b-128 over `utf8("quark-vault-key-fingerprint-v1")`).
/// - Shared ciphertext cache: `lib/services/vault_autofill_cache.dart`
///   (`vault-autofill/<accountKey>.json`, schema 1).
/// - Keychain storage: `ios/Runner/VaultKeystoreChannel.swift`
///   (`org.autobutler.quark.vault`, App Group `group.org.autobutler.quark`).
/// - Shared test vectors: `test/testdata/vault_autofill_vectors.json`.
///
/// Never runs Argon2id, never contacts the Quark server, and never logs
/// plaintext secrets, passwords, usernames, or vault keys.

// MARK: - Cryptographic Primitives

/// Vault cryptographic operations pinned to `lib/services/account_crypto.dart`
/// by `test/testdata/vault_autofill_vectors.json`.
///
/// Every decryption operation fails closed, returning `nil` on a wrong key,
/// tampered ciphertext or tag, invalid nonce length, or unsupported
/// `formatVersion`.
public enum VaultCrypto {
  /// Plaintext layout version supported by this reader (`VaultItemData.formatVersion`).
  public static let formatVersion = 1

  /// Length in bytes of a vault key and a vault wrap key.
  public static let keyBytes = 32

  /// Length in bytes of an XChaCha20-Poly1305 nonce.
  public static let nonceBytes = 24

  /// Length in bytes of a Poly1305 authentication tag.
  public static let tagBytes = 16

  /// Length in bytes of a vault key's keyed BLAKE2b fingerprint.
  public static let fingerprintBytes = 16

  private static let itemAdPrefix = Data("quark-vault-item-v1".utf8)
  private static let fingerprintMessage = Data("quark-vault-key-fingerprint-v1".utf8)

  /// Opens `nonce (24 bytes) || XChaCha20-Poly1305(secret)` under `wrapKey`
  /// (`AccountCrypto.unwrapVaultKey` / `unwrapWithKey`). Returns `nil` if
  /// authentication fails or the input is malformed.
  public static func unwrapVaultKey(_ wrapped: Data, wrapKey: Data) -> Data? {
    guard wrapped.count >= nonceBytes + tagBytes else { return nil }
    let nonce = wrapped.prefix(nonceBytes)
    let ciphertext = wrapped.dropFirst(nonceBytes)
    return openXChaCha20Poly1305(
      ciphertext: ciphertext,
      nonce: nonce,
      key: wrapKey,
      additionalData: nil
    )
  }

  /// Opens one encrypted vault item (`AccountCrypto.decryptVaultItem`):
  /// XChaCha20-Poly1305 with additional data
  /// `utf8("quark-vault-item-v1") || 0x00 || formatVersion`.
  ///
  /// Any `formatVersion` other than ``formatVersion`` (1) is rejected as `nil`.
  public static func openItem(
    ciphertext: Data,
    nonce: Data,
    formatVersion: Int,
    vaultKey: Data
  ) -> Data? {
    guard formatVersion == Self.formatVersion else { return nil }
    var ad = itemAdPrefix
    ad.append(0)
    ad.append(UInt8(formatVersion))
    return openXChaCha20Poly1305(
      ciphertext: ciphertext,
      nonce: nonce,
      key: vaultKey,
      additionalData: ad
    )
  }

  /// Computes the 16-byte keyed BLAKE2b-128 fingerprint of a 32-byte `vaultKey`
  /// (`AccountCrypto.vaultKeyFingerprint`), or `nil` if `vaultKey` is not 32 bytes.
  public static func fingerprint(vaultKey: Data) -> Data? {
    guard vaultKey.count == keyBytes else { return nil }
    return blake2b(outLen: fingerprintBytes, key: vaultKey, message: fingerprintMessage)
  }

  /// Deterministic opaque account identifier matching Dart's
  /// `vaultBiometricAccountKey` and `VaultAutofillCache.accountKey`:
  /// `acct_<hex(sha256(normalizedHost + "\0" + username))>`.
  public static func accountKey(host: String, username: String) -> String? {
    let trimmedHost = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    var normalizedHost = trimmedHost
    while normalizedHost.hasSuffix("/") {
      normalizedHost.removeLast()
    }
    let effectiveHost = normalizedHost.isEmpty ? trimmedHost : normalizedHost
    guard !effectiveHost.isEmpty, !username.isEmpty else { return nil }
    var payload = Data(effectiveHost.utf8)
    payload.append(0)
    payload.append(contentsOf: username.utf8)
    let digest = SHA256.hash(data: payload)
    let hex = digest.map { String(format: "%02x", $0) }.joined()
    return "acct_\(hex)"
  }

  /// Whether `accountKey` matches the opaque `acct_<64 lowercase hex>` format.
  public static func isValidAccountKey(_ accountKey: String) -> Bool {
    guard accountKey.hasPrefix("acct_"), accountKey.count == 69 else { return false }
    let hex = accountKey.dropFirst(5)
    return hex.unicodeScalars.allSatisfy { scalar in
      ("0"..."9").contains(scalar) || ("a"..."f").contains(scalar)
    }
  }

  /// Constant-time equality comparison for authentication tags and fingerprints.
  public static func constantTimeEqual(_ lhs: Data, _ rhs: Data) -> Bool {
    guard lhs.count == rhs.count else { return false }
    return lhs.withUnsafeBytes { leftBuf in
      rhs.withUnsafeBytes { rightBuf in
        var diff: UInt8 = 0
        for i in 0..<leftBuf.count {
          diff |= leftBuf[i] ^ rightBuf[i]
        }
        return diff == 0
      }
    }
  }

  /// Overwrites every byte of `data` with zeroes to clear key or plaintext material.
  public static func wipe(_ data: inout Data) {
    guard !data.isEmpty else { return }
    data.withUnsafeMutableBytes { raw in
      _ = raw.initializeMemory(as: UInt8.self, repeating: 0)
    }
  }

  /// Derives the 32-byte XChaCha20 subkey `HChaCha20(key, nonce16)` per
  /// `draft-irtf-cfrg-xchacha`. Returns `nil` when lengths are not 32 and 16.
  public static func hChaCha20(key: Data, nonce16: Data) -> Data? {
    guard key.count == keyBytes, nonce16.count == 16 else { return nil }

    var state = [UInt32](repeating: 0, count: 16)
    defer {
      for i in 0..<state.count { state[i] = 0 }
    }

    // "expand 32-byte k"
    state[0] = 0x6170_7865
    state[1] = 0x3320_646e
    state[2] = 0x7962_2d32
    state[3] = 0x6b20_6574

    key.withUnsafeBytes { raw in
      for i in 0..<8 {
        state[4 + i] = loadLE32(raw, offset: i * 4)
      }
    }
    nonce16.withUnsafeBytes { raw in
      for i in 0..<4 {
        state[12 + i] = loadLE32(raw, offset: i * 4)
      }
    }

    for _ in 0..<10 {
      quarterRound(&state, 0, 4, 8, 12)
      quarterRound(&state, 1, 5, 9, 13)
      quarterRound(&state, 2, 6, 10, 14)
      quarterRound(&state, 3, 7, 11, 15)

      quarterRound(&state, 0, 5, 10, 15)
      quarterRound(&state, 1, 6, 11, 12)
      quarterRound(&state, 2, 7, 8, 13)
      quarterRound(&state, 3, 4, 9, 14)
    }

    var out = Data(count: keyBytes)
    out.withUnsafeMutableBytes { raw in
      for i in 0..<4 {
        storeLE32(state[i], into: raw, offset: i * 4)
        storeLE32(state[12 + i], into: raw, offset: 16 + i * 4)
      }
    }
    return out
  }

  /// Opens XChaCha20-Poly1305 by deriving the HChaCha20 subkey and delegating
  /// the AEAD decryption and Poly1305 verification to `CryptoKit.ChaChaPoly`.
  private static func openXChaCha20Poly1305(
    ciphertext: Data,
    nonce: Data,
    key: Data,
    additionalData: Data?
  ) -> Data? {
    guard key.count == keyBytes, nonce.count == nonceBytes, ciphertext.count >= tagBytes else {
      return nil
    }
    guard var subkey = hChaCha20(key: key, nonce16: Data(nonce.prefix(16))) else {
      return nil
    }
    defer { wipe(&subkey) }

    var ietfNonce = Data(count: 12)
    ietfNonce.replaceSubrange(4..<12, with: nonce.suffix(8))

    let bodyCount = ciphertext.count - tagBytes
    let body = ciphertext.prefix(bodyCount)
    let tag = ciphertext.suffix(tagBytes)

    do {
      let box = try ChaChaPoly.SealedBox(
        nonce: ChaChaPoly.Nonce(data: ietfNonce),
        ciphertext: body,
        tag: tag
      )
      let symmetricKey = SymmetricKey(data: subkey)
      if let aad = additionalData, !aad.isEmpty {
        return try ChaChaPoly.open(box, using: symmetricKey, authenticating: aad)
      }
      return try ChaChaPoly.open(box, using: symmetricKey)
    } catch {
      return nil
    }
  }

  private static func quarterRound(
    _ x: inout [UInt32],
    _ a: Int,
    _ b: Int,
    _ c: Int,
    _ d: Int
  ) {
    x[a] = x[a] &+ x[b]
    x[d] = rotl32(x[d] ^ x[a], 16)
    x[c] = x[c] &+ x[d]
    x[b] = rotl32(x[b] ^ x[c], 12)
    x[a] = x[a] &+ x[b]
    x[d] = rotl32(x[d] ^ x[a], 8)
    x[c] = x[c] &+ x[d]
    x[b] = rotl32(x[b] ^ x[c], 7)
  }

  private static func rotl32(_ value: UInt32, _ bits: UInt32) -> UInt32 {
    (value << bits) | (value >> (32 - bits))
  }

  private static func rotr64(_ value: UInt64, _ bits: UInt64) -> UInt64 {
    (value >> bits) | (value << (64 - bits))
  }

  private static func loadLE32(_ raw: UnsafeRawBufferPointer, offset: Int) -> UInt32 {
    UInt32(raw[offset])
      | (UInt32(raw[offset + 1]) << 8)
      | (UInt32(raw[offset + 2]) << 16)
      | (UInt32(raw[offset + 3]) << 24)
  }

  private static func storeLE32(_ value: UInt32, into raw: UnsafeMutableRawBufferPointer, offset: Int) {
    raw[offset] = UInt8(value & 0xff)
    raw[offset + 1] = UInt8((value >> 8) & 0xff)
    raw[offset + 2] = UInt8((value >> 16) & 0xff)
    raw[offset + 3] = UInt8((value >> 24) & 0xff)
  }

  private static func loadLE64(_ bytes: [UInt8], offset: Int) -> UInt64 {
    var result: UInt64 = 0
    for i in 0..<8 {
      result |= UInt64(bytes[offset + i]) << (UInt64(i) * 8)
    }
    return result
  }

  // RFC 7693 BLAKE2b constants.
  private static let blake2bIV: [UInt64] = [
    0x6a09_e667_f3bc_c908, 0xbb67_ae85_84ca_a73b,
    0x3c6e_f372_fe94_f82b, 0xa54f_f53a_5f1d_36f1,
    0x510e_527f_ade6_82d1, 0x9b05_688c_2b3e_6c1f,
    0x1f83_d9ab_fb41_bd6b, 0x5be0_cd19_137e_2179,
  ]

  private static let blake2bSigma: [[Int]] = [
    [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15],
    [14, 10, 4, 8, 9, 15, 13, 6, 1, 12, 0, 2, 11, 7, 5, 3],
    [11, 8, 12, 0, 5, 2, 15, 13, 10, 14, 3, 6, 7, 1, 9, 4],
    [7, 9, 3, 1, 13, 12, 11, 14, 2, 6, 5, 10, 4, 0, 15, 8],
    [9, 0, 5, 7, 2, 4, 10, 15, 14, 1, 11, 12, 6, 8, 3, 13],
    [2, 12, 6, 10, 0, 11, 8, 3, 4, 13, 7, 5, 15, 14, 1, 9],
    [12, 5, 1, 15, 14, 13, 4, 10, 0, 7, 6, 3, 9, 2, 8, 11],
    [13, 11, 7, 14, 12, 1, 3, 9, 5, 0, 15, 4, 8, 6, 2, 10],
    [6, 15, 14, 9, 11, 3, 0, 8, 12, 2, 13, 7, 1, 4, 10, 5],
    [10, 2, 8, 4, 7, 6, 1, 5, 15, 11, 9, 14, 3, 12, 13, 0],
  ]

  /// RFC 7693 keyed BLAKE2b (1 <= outLen <= 64, 0 <= key.count <= 64).
  private static func blake2b(outLen: Int, key: Data, message: Data) -> Data {
    var h = blake2bIV
    defer {
      for i in 0..<h.count { h[i] = 0 }
    }
    h[0] ^= 0x0101_0000 ^ (UInt64(key.count) << 8) ^ UInt64(outLen)

    var stream: [UInt8] = []
    stream.reserveCapacity((key.isEmpty ? 0 : 128) + message.count)
    if !key.isEmpty {
      var keyBlock = [UInt8](repeating: 0, count: 128)
      key.withUnsafeBytes { raw in
        for i in 0..<key.count { keyBlock[i] = raw[i] }
      }
      stream.append(contentsOf: keyBlock)
      for i in 0..<keyBlock.count { keyBlock[i] = 0 }
    }
    stream.append(contentsOf: message)
    defer {
      for i in 0..<stream.count { stream[i] = 0 }
    }

    var block = [UInt8](repeating: 0, count: 128)
    defer {
      for i in 0..<block.count { block[i] = 0 }
    }

    if stream.isEmpty {
      blake2bCompress(&h, block: block, t: 0, isLast: true)
    } else {
      var offset = 0
      while offset + 128 < stream.count {
        for i in 0..<128 { block[i] = stream[offset + i] }
        offset += 128
        blake2bCompress(&h, block: block, t: UInt64(offset), isLast: false)
      }
      for i in 0..<128 { block[i] = 0 }
      let remaining = stream.count - offset
      for i in 0..<remaining { block[i] = stream[offset + i] }
      blake2bCompress(&h, block: block, t: UInt64(stream.count), isLast: true)
    }

    var out = Data(count: outLen)
    out.withUnsafeMutableBytes { raw in
      for i in 0..<outLen {
        let word = h[i / 8]
        raw[i] = UInt8((word >> UInt64((i % 8) * 8)) & 0xff)
      }
    }
    return out
  }

  private static func blake2bCompress(
    _ h: inout [UInt64],
    block: [UInt8],
    t: UInt64,
    isLast: Bool
  ) {
    var v = [UInt64](repeating: 0, count: 16)
    var m = [UInt64](repeating: 0, count: 16)
    defer {
      for i in 0..<16 {
        v[i] = 0
        m[i] = 0
      }
    }

    for i in 0..<8 {
      v[i] = h[i]
      v[i + 8] = blake2bIV[i]
    }
    v[12] ^= t
    if isLast {
      v[14] ^= UInt64.max
    }
    for i in 0..<16 {
      m[i] = loadLE64(block, offset: i * 8)
    }

    for r in 0..<12 {
      let s = blake2bSigma[r % 10]
      blake2bG(&v, 0, 4, 8, 12, m[s[0]], m[s[1]])
      blake2bG(&v, 1, 5, 9, 13, m[s[2]], m[s[3]])
      blake2bG(&v, 2, 6, 10, 14, m[s[4]], m[s[5]])
      blake2bG(&v, 3, 7, 11, 15, m[s[6]], m[s[7]])
      blake2bG(&v, 0, 5, 10, 15, m[s[8]], m[s[9]])
      blake2bG(&v, 1, 6, 11, 12, m[s[10]], m[s[11]])
      blake2bG(&v, 2, 7, 8, 13, m[s[12]], m[s[13]])
      blake2bG(&v, 3, 4, 9, 14, m[s[14]], m[s[15]])
    }

    for i in 0..<8 {
      h[i] ^= v[i] ^ v[i + 8]
    }
  }

  private static func blake2bG(
    _ v: inout [UInt64],
    _ a: Int,
    _ b: Int,
    _ c: Int,
    _ d: Int,
    _ x: UInt64,
    _ y: UInt64
  ) {
    v[a] = v[a] &+ v[b] &+ x
    v[d] = rotr64(v[d] ^ v[a], 32)
    v[c] = v[c] &+ v[d]
    v[b] = rotr64(v[b] ^ v[c], 24)
    v[a] = v[a] &+ v[b] &+ y
    v[d] = rotr64(v[d] ^ v[a], 16)
    v[c] = v[c] &+ v[d]
    v[b] = rotr64(v[b] ^ v[c], 63)
  }
}

// MARK: - Host Parsing & Matching

/// Host extraction and domain matching pinned to `VaultItemData.hostOf`
/// (`lib/models/vault_item.dart`) by `test/testdata/vault_autofill_vectors.json`.
///
/// Follows Dart's `Uri.tryParse` rules rather than Foundation's `URL`:
/// backslashes end the authority, userinfo ends at the first `@`, escapes of
/// unreserved characters are decoded, disallowed host characters produce an
/// empty host, and ports follow Dart's `int.tryParse` syntax.
public enum VaultHosts {
  /// Returns the lowercased host of `url` (reading a scheme-less URL as
  /// `https`), or `""` when none can be parsed.
  public static func hostOf(_ url: String) -> String {
    let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty { return "" }
    let withScheme = trimmed.contains("://") ? trimmed : "https://" + trimmed
    let scalars = withScheme.unicodeScalars.map { $0 == "\\" ? "/" : $0 }

    var rest = scalars[...]
    if let end = scalars.firstIndex(where: { ":/?#".unicodeScalars.contains($0) }),
      end > 0,
      scalars[end] == ":"
    {
      guard isScheme(scalars[..<end]) else { return "" }
      rest = scalars[(end + 1)...]
    }
    guard rest.starts(with: ["/", "/"]) else { return "" }
    var authority = rest.dropFirst(2).prefix(while: { !"/?#".unicodeScalars.contains($0) })

    if let at = authority.firstIndex(of: "@") {
      if authority[..<at].contains("[") || authority[..<at].contains("]") { return "" }
      authority = authority[(at + 1)...]
    }

    let host: String
    let port: ArraySlice<Unicode.Scalar>
    if authority.first == "[" {
      guard let close = authority.firstIndex(of: "]") else { return "" }
      let after = authority[(close + 1)...]
      if let first = after.first, first != ":" { return "" }
      port = after.dropFirst()
      host = string(authority[(authority.startIndex + 1)..<close])
      guard isIpv6(host) else { return "" }
    } else {
      let colon = authority.firstIndex(of: ":")
      guard let name = decodeRegName(authority[..<(colon ?? authority.endIndex)]) else {
        return ""
      }
      host = name
      port = colon.map { authority[($0 + 1)...] } ?? []
    }
    if !port.isEmpty,
      !isPort(string(port).trimmingCharacters(in: .whitespacesAndNewlines))
    {
      return ""
    }
    return host.lowercased()
  }

  /// Whether an entry saved for `site` matches `url`: exact host match or
  /// `site`'s host is a parent domain of `url`'s host.
  public static func matches(url: String, site: String) -> Bool {
    let host = hostOf(url)
    let siteHost = hostOf(site)
    return !host.isEmpty && !siteHost.isEmpty
      && (host == siteHost || host.hasSuffix("." + siteHost))
  }

  /// Whether a decrypted vault item should be offered for `url`, respecting
  /// its `kind` and `matchMode`.
  public static func matches(url: String, item: VaultItemData) -> Bool {
    guard item.kind == .entry else { return false }
    switch item.matchMode {
    case .never:
      return false
    case .host:
      let host = hostOf(url)
      let siteHost = hostOf(item.url)
      return !host.isEmpty && host == siteHost
    case .baseDomain, .origin, .startsWith:
      return matches(url: url, site: item.url)
    }
  }

  private static let subDelims = "!$&'()*+,;=".unicodeScalars

  private static func string<S: Sequence>(_ scalars: S) -> String
  where S.Element == Unicode.Scalar {
    var view = String.UnicodeScalarView()
    view.append(contentsOf: scalars)
    return String(view)
  }

  private static func isLetter(_ c: Unicode.Scalar) -> Bool {
    ("a"..."z").contains(c) || ("A"..."Z").contains(c)
  }

  private static func isDigit(_ c: Unicode.Scalar) -> Bool {
    ("0"..."9").contains(c)
  }

  private static func isHex(_ c: Unicode.Scalar) -> Bool {
    isDigit(c) || ("a"..."f").contains(c) || ("A"..."F").contains(c)
  }

  private static func isUnreserved(_ c: Unicode.Scalar) -> Bool {
    isLetter(c) || isDigit(c) || "-._~".unicodeScalars.contains(c)
  }

  private static func isScheme(_ scheme: ArraySlice<Unicode.Scalar>) -> Bool {
    guard let first = scheme.first, isLetter(first) else { return false }
    return scheme.allSatisfy {
      isLetter($0) || isDigit($0) || "+-.".unicodeScalars.contains($0)
    }
  }

  private static func isPort(_ port: String) -> Bool {
    var digits = Array(port.unicodeScalars)[...]
    if let sign = digits.first, sign == "+" || sign == "-" {
      digits = digits.dropFirst()
    }
    if digits.starts(with: ["0", "x"]) || digits.starts(with: ["0", "X"]) {
      let hex = digits.dropFirst(2)
      return !hex.isEmpty && hex.allSatisfy(isHex)
    }
    return !digits.isEmpty && digits.allSatisfy(isDigit)
  }

  private static func decodeRegName(_ name: ArraySlice<Unicode.Scalar>) -> String? {
    var out: [Unicode.Scalar] = []
    var i = name.startIndex
    while i < name.endIndex {
      let c = name[i]
      if c == "%", i + 2 < name.endIndex, isHex(name[i + 1]), isHex(name[i + 2]),
        let value = UInt8(string(name[(i + 1)...(i + 2)]), radix: 16),
        isUnreserved(Unicode.Scalar(value))
      {
        out.append(Unicode.Scalar(value))
        i += 3
        continue
      }
      guard isUnreserved(c) || subDelims.contains(c) else { return nil }
      out.append(c)
      i += 1
    }
    return string(out)
  }

  private static func isIpv6(_ host: String) -> Bool {
    guard let double = host.range(of: "::") else { return ipv6Groups(host) == 8 }
    if host[double.upperBound...].contains("::") { return false }
    let left = String(host[..<double.lowerBound])
    if left.contains(".") { return false }
    guard let a = ipv6Groups(left),
      let b = ipv6Groups(String(host[double.upperBound...]))
    else { return false }
    return a + b <= 7
  }

  private static func ipv6Groups(_ part: String) -> Int? {
    if part.isEmpty { return 0 }
    let groups = part.split(separator: ":", omittingEmptySubsequences: false)
    var count = 0
    for (i, group) in groups.enumerated() {
      if i == groups.count - 1, group.contains(".") {
        let quad = group.split(separator: ".", omittingEmptySubsequences: false)
        let valid =
          quad.count == 4
          && quad.allSatisfy { q in
            let significant = q.drop(while: { $0 == "0" })
            return !q.isEmpty && q.unicodeScalars.allSatisfy(isDigit)
              && significant.count <= 3 && (Int(significant) ?? 0) <= 255
          }
        guard valid else { return nil }
        count += 2
      } else if (1...4).contains(group.unicodeScalars.count),
        group.unicodeScalars.allSatisfy(isHex)
      {
        count += 1
      } else {
        return nil
      }
    }
    return count
  }
}

// MARK: - Vault Item & Cache Models

/// Entry or folder, matching `VaultItemKind` in `lib/models/vault_item.dart`.
public enum VaultItemKind: String, Equatable, Sendable {
  case entry
  case folder
}

/// URL matching mode stored in Plaintext Layout 1 as `matchMode`.
public enum VaultMatchMode: String, Equatable, Sendable {
  case baseDomain
  case host
  case origin
  case startsWith
  case never

  static func parse(_ raw: VaultJSONValue?) -> VaultMatchMode {
    guard case let .string(name)? = raw else { return .baseDomain }
    return VaultMatchMode(rawValue: name) ?? .baseDomain
  }
}

/// A custom field stored inside a decrypted vault entry (`VaultCustomField`).
public struct VaultCustomField: Equatable, Sendable, CustomStringConvertible,
  CustomDebugStringConvertible
{
  public let label: String
  public let value: String
  public let hidden: Bool

  public init(label: String, value: String, hidden: Bool) {
    self.label = label
    self.value = value
    self.hidden = hidden
  }

  public var description: String { "VaultCustomField(hidden: \(hidden))" }
  public var debugDescription: String { description }
}

/// One decrypted vault item decoded from Plaintext Layout 1 JSON
/// (`VaultItemData` in `lib/models/vault_item.dart`).
///
/// Missing or `null` optional fields default to empty, unknown keys are
/// ignored, and unknown `kind` values or fields with wrong types fail closed.
/// `description` and `debugDescription` redact all sensitive fields so secrets
/// cannot leak through logs.
public struct VaultItemData: Equatable, Sendable, CustomStringConvertible,
  CustomDebugStringConvertible
{
  public let kind: VaultItemKind
  public let name: String
  public let url: String
  public let username: String
  public let password: String
  public let notes: String
  public let totpSecret: String
  public let customFields: [VaultCustomField]
  public let folderId: Int64?
  public let matchMode: VaultMatchMode

  public init(
    kind: VaultItemKind,
    name: String,
    url: String = "",
    username: String = "",
    password: String = "",
    notes: String = "",
    totpSecret: String = "",
    customFields: [VaultCustomField] = [],
    folderId: Int64? = nil,
    matchMode: VaultMatchMode = .baseDomain
  ) {
    self.kind = kind
    self.name = name
    self.url = url
    self.username = username
    self.password = password
    self.notes = notes
    self.totpSecret = totpSecret
    self.customFields = customFields
    self.folderId = folderId
    self.matchMode = matchMode
  }

  /// Lowercased host of ``url``, matching `VaultItemData.urlHost`.
  public var urlHost: String { VaultHosts.hostOf(url) }

  public var description: String {
    "VaultItemData(kind: \(kind.rawValue), matchMode: \(matchMode.rawValue), redacted)"
  }
  public var debugDescription: String { description }

  /// Decodes Plaintext Layout 1 UTF-8 JSON bytes returned by
  /// ``VaultCrypto/openItem(ciphertext:nonce:formatVersion:vaultKey:)``.
  public static func decode(_ plaintext: Data) -> VaultItemData? {
    guard
      case let .object(json)? = try? JSONDecoder().decode(VaultJSONValue.self, from: plaintext)
    else {
      return nil
    }
    return try? fromJSON(json)
  }

  private static func fromJSON(_ json: [String: VaultJSONValue]) throws -> VaultItemData? {
    let kindName = try json.optionalString("kind") ?? VaultItemKind.entry.rawValue
    guard let kind = VaultItemKind(rawValue: kindName) else { return nil }

    var customFields: [VaultCustomField] = []
    switch json["customFields"] {
    case nil, .null?:
      break
    case let .array(fields)?:
      for element in fields {
        guard case let .object(field) = element else { throw VaultJSONValue.WrongType() }
        customFields.append(
          VaultCustomField(
            label: try field.optionalString("label") ?? "",
            value: try field.optionalString("value") ?? "",
            hidden: try field.optionalBool("hidden") ?? false
          )
        )
      }
    default:
      throw VaultJSONValue.WrongType()
    }

    return VaultItemData(
      kind: kind,
      name: try json.optionalString("name") ?? "",
      url: try json.optionalString("url") ?? "",
      username: try json.optionalString("username") ?? "",
      password: try json.optionalString("password") ?? "",
      notes: try json.optionalString("notes") ?? "",
      totpSecret: try json.optionalString("totpSecret") ?? "",
      customFields: customFields,
      folderId: try json.optionalInt("folderId"),
      matchMode: VaultMatchMode.parse(json["matchMode"])
    )
  }
}

/// A decrypted item paired with its Quark server item ID.
public struct VaultOpenedItem: Equatable, Sendable {
  public let id: Int64
  public let data: VaultItemData

  public init(id: Int64, data: VaultItemData) {
    self.id = id
    self.data = data
  }
}

/// One ciphertext item from the shared autofill cache (`VaultCiphertext`).
public struct VaultCiphertextItem: Equatable, Sendable {
  public let id: Int64
  public let ciphertext: Data
  public let nonce: Data
  public let formatVersion: Int

  public init(id: Int64, ciphertext: Data, nonce: Data, formatVersion: Int) {
    self.id = id
    self.ciphertext = ciphertext
    self.nonce = nonce
    self.formatVersion = formatVersion
  }
}

/// Decoded shared autofill cache snapshot written by `VaultAutofillCache.encode`
/// (`lib/services/vault_autofill_cache.dart`, #3596).
public struct VaultAutofillSnapshot: Equatable, Sendable {
  /// Cache JSON schema version supported by this reader.
  public static let schema = 1

  /// Age threshold (7 days) after which the cache is considered stale.
  public static let staleAfter: TimeInterval = 7 * 24 * 60 * 60

  public let schema: Int
  public let host: String
  public let username: String
  public let keyFingerprint: Data
  public let syncedAt: Date
  public let items: [VaultCiphertextItem]

  public init(
    schema: Int,
    host: String,
    username: String,
    keyFingerprint: Data,
    syncedAt: Date,
    items: [VaultCiphertextItem]
  ) {
    self.schema = schema
    self.host = host
    self.username = username
    self.keyFingerprint = keyFingerprint
    self.syncedAt = syncedAt
    self.items = items
  }

  /// Whether this snapshot is older than ``staleAfter`` at `now`.
  public func isStale(at now: Date = Date()) -> Bool {
    now.timeIntervalSince(syncedAt) > Self.staleAfter
  }

  /// Parses an encoded `vault-autofill/<accountKey>.json` payload, or returns
  /// `nil` if malformed or using an unsupported schema.
  public static func decode(_ data: Data) -> VaultAutofillSnapshot? {
    guard
      case let .object(root)? = try? JSONDecoder().decode(VaultJSONValue.self, from: data)
    else {
      return nil
    }
    do {
      guard try root.optionalExactInt("schema") == Int64(Self.schema),
        let host = try root.optionalString("host"), !host.isEmpty,
        let username = try root.optionalString("username"), !username.isEmpty,
        let fpRaw = try root.optionalString("keyFingerprint"),
        let keyFingerprint = Data(base64Encoded: fpRaw),
        keyFingerprint.count == VaultCrypto.fingerprintBytes,
        let syncedAtRaw = try root.optionalString("syncedAt"),
        let syncedAt = parseISO8601UTC(syncedAtRaw),
        case let .array(itemsRaw)? = root["items"]
      else {
        return nil
      }

      var items: [VaultCiphertextItem] = []
      items.reserveCapacity(itemsRaw.count)
      for element in itemsRaw {
        guard case let .object(item) = element,
          let id = try item.optionalExactInt("id"),
          let ctRaw = try item.optionalString("ciphertext"),
          let ciphertext = Data(base64Encoded: ctRaw),
          let nonceRaw = try item.optionalString("nonce"),
          let nonce = Data(base64Encoded: nonceRaw),
          let version = try item.optionalExactInt("formatVersion")
        else {
          return nil
        }
        items.append(
          VaultCiphertextItem(
            id: id,
            ciphertext: ciphertext,
            nonce: nonce,
            formatVersion: Int(version)
          )
        )
      }

      return VaultAutofillSnapshot(
        schema: Self.schema,
        host: host,
        username: username,
        keyFingerprint: keyFingerprint,
        syncedAt: syncedAt,
        items: items
      )
    } catch {
      return nil
    }
  }

  private static func parseISO8601UTC(_ raw: String) -> Date? {
    let withFractional = ISO8601DateFormatter()
    withFractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    if let date = withFractional.date(from: raw) {
      return date
    }
    let plain = ISO8601DateFormatter()
    plain.formatOptions = [.withInternetDateTime]
    return plain.date(from: raw)
  }
}

// MARK: - Strict JSON Value

/// Decodes JSON while preserving `Bool` distinct from integer/double numbers,
/// matching Dart's `jsonDecode` semantics (`"hidden": 1` is not a `Bool`).
enum VaultJSONValue: Decodable, Sendable {
  case null
  case bool(Bool)
  case int(Int64)
  case double(Double)
  case string(String)
  case array([VaultJSONValue])
  case object([String: VaultJSONValue])

  struct WrongType: Error {}

  init(from decoder: Decoder) throws {
    let container = try decoder.singleValueContainer()
    if container.decodeNil() {
      self = .null
    } else if let b = try? container.decode(Bool.self) {
      self = .bool(b)
    } else if let i = try? container.decode(Int64.self) {
      self = .int(i)
    } else if let d = try? container.decode(Double.self) {
      self = .double(d)
    } else if let s = try? container.decode(String.self) {
      self = .string(s)
    } else if let a = try? container.decode([VaultJSONValue].self) {
      self = .array(a)
    } else {
      self = .object(try container.decode([String: VaultJSONValue].self))
    }
  }
}

private extension Dictionary where Key == String, Value == VaultJSONValue {
  func optionalString(_ key: String) throws -> String? {
    switch self[key] {
    case nil, .null?: return nil
    case let .string(value)?: return value
    default: throw VaultJSONValue.WrongType()
    }
  }

  func optionalBool(_ key: String) throws -> Bool? {
    switch self[key] {
    case nil, .null?: return nil
    case let .bool(value)?: return value
    default: throw VaultJSONValue.WrongType()
    }
  }

  func optionalInt(_ key: String) throws -> Int64? {
    switch self[key] {
    case nil, .null?:
      return nil
    case let .int(value)?:
      return value
    case let .double(value)?:
      guard value.isFinite,
        let converted = Int64(exactly: value.rounded(.towardZero))
      else {
        throw VaultJSONValue.WrongType()
      }
      return converted
    default:
      throw VaultJSONValue.WrongType()
    }
  }

  func optionalExactInt(_ key: String) throws -> Int64? {
    switch self[key] {
    case nil, .null?:
      return nil
    case let .int(value)?:
      return value
    case let .double(value)?:
      guard value.isFinite,
        let converted = Int64(exactly: value)
      else {
        throw VaultJSONValue.WrongType()
      }
      return converted
    default:
      throw VaultJSONValue.WrongType()
    }
  }
}

// MARK: - Keychain & Shared Cache Reader

/// Failure modes returned by ``VaultKeychainStore`` and ``VaultAutofillReader``.
public enum VaultAutofillError: Error, Equatable, Sendable {
  /// The user canceled the biometric prompt.
  case canceled
  /// Biometric enrollment changed or the Keychain item was invalidated.
  case invalidated
  /// Biometrics, App Group container, cached key, or cache file is unavailable.
  case unavailable
  /// The cached ciphertext snapshot's `keyFingerprint` disagrees with the vault key.
  case fingerprintMismatch
  /// The cached JSON file could not be parsed or uses an unsupported schema.
  case malformedCache
  /// Another Keychain or decryption failure occurred.
  case failed
}

/// Reads the biometric-protected vault key from the iOS Keychain and the
/// shared ciphertext cache from the App Group container, matching
/// `ios/Runner/VaultKeystoreChannel.swift` (#3595, #3596).
public struct VaultKeychainStore: Sendable {
  public static let defaultServiceName = "org.autobutler.quark.vault"
  public static let defaultAppGroupIdentifier = "group.org.autobutler.quark"
  public static let defaultCacheDirectoryName = "vault-autofill"

  public let serviceName: String
  public let appGroupIdentifier: String
  public let cacheDirectoryName: String
  public let accessGroup: String?

  public init(
    serviceName: String = defaultServiceName,
    appGroupIdentifier: String = defaultAppGroupIdentifier,
    cacheDirectoryName: String = defaultCacheDirectoryName,
    accessGroup: String? = nil
  ) {
    self.serviceName = serviceName
    self.appGroupIdentifier = appGroupIdentifier
    self.cacheDirectoryName = cacheDirectoryName
    self.accessGroup = accessGroup
  }

  /// Resolves `<AppGroup>/Library/Application Support/vault-autofill/`, or
  /// `nil` if the App Group entitlement is absent.
  public func cacheDirectoryURL() -> URL? {
    guard
      let container = FileManager.default.containerURL(
        forSecurityApplicationGroupIdentifier: appGroupIdentifier
      )
    else {
      return nil
    }
    return container
      .appendingPathComponent("Library", isDirectory: true)
      .appendingPathComponent("Application Support", isDirectory: true)
      .appendingPathComponent(cacheDirectoryName, isDirectory: true)
  }

  /// Lists every valid cached `accountKey` present in the autofill cache directory.
  public func listCachedAccountKeys(in directory: URL? = nil) -> [String] {
    guard let dir = directory ?? cacheDirectoryURL(),
      let entries = try? FileManager.default.contentsOfDirectory(
        at: dir,
        includingPropertiesForKeys: nil,
        options: [.skipsHiddenFiles]
      )
    else {
      return []
    }
    return entries.compactMap { url in
      guard url.pathExtension == "json" else { return nil }
      let stem = url.deletingPathExtension().lastPathComponent
      return VaultCrypto.isValidAccountKey(stem) ? stem : nil
    }.sorted()
  }

  /// Reads and parses `<accountKey>.json` from the shared autofill cache directory.
  public func readSnapshot(accountKey: String, in directory: URL? = nil) throws
    -> VaultAutofillSnapshot
  {
    guard VaultCrypto.isValidAccountKey(accountKey),
      let dir = directory ?? cacheDirectoryURL()
    else {
      throw VaultAutofillError.unavailable
    }
    let fileURL = dir.appendingPathComponent("\(accountKey).json", isDirectory: false)
    guard FileManager.default.fileExists(atPath: fileURL.path) else {
      throw VaultAutofillError.unavailable
    }
    guard let raw = try? Data(contentsOf: fileURL) else {
      throw VaultAutofillError.failed
    }
    guard let snapshot = VaultAutofillSnapshot.decode(raw) else {
      throw VaultAutofillError.malformedCache
    }
    return snapshot
  }

  /// Reads the 16-byte non-secret key fingerprint from the Keychain item's
  /// `kSecAttrGeneric` attribute without showing a biometric prompt.
  public func readFingerprint(accountKey: String) -> Data? {
    guard VaultCrypto.isValidAccountKey(accountKey) else { return nil }
    let context = LAContext()
    context.interactionNotAllowed = true
    var query = baseKeychainQuery(accountKey: accountKey)
    query[kSecReturnAttributes as String] = true
    query[kSecReturnData as String] = false
    query[kSecUseAuthenticationContext as String] = context

    var item: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &item)
    guard status == errSecSuccess,
      let attrs = item as? [String: Any],
      let fp = attrs[kSecAttrGeneric as String] as? Data,
      fp.count == VaultCrypto.fingerprintBytes
    else {
      return nil
    }
    return fp
  }

  /// Loads the 32-byte vault key and 16-byte fingerprint from the Keychain
  /// using an already-evaluated biometric `LAContext`.
  ///
  /// Verifies that `VaultCrypto.fingerprint(vaultKey:)` matches the stored
  /// `kSecAttrGeneric` fingerprint in constant time. The caller must wipe the
  /// returned `key` data via ``VaultCrypto/wipe(_:)`` once done.
  public func loadKey(accountKey: String, context: LAContext) throws -> (
    key: Data, fingerprint: Data
  ) {
    guard VaultCrypto.isValidAccountKey(accountKey) else {
      throw VaultAutofillError.unavailable
    }
    var query = baseKeychainQuery(accountKey: accountKey)
    query[kSecReturnData as String] = true
    query[kSecReturnAttributes as String] = true
    query[kSecUseAuthenticationContext as String] = context

    var item: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &item)
    if status == errSecSuccess,
      let attrs = item as? [String: Any],
      var keyData = attrs[kSecValueData as String] as? Data,
      let fpData = attrs[kSecAttrGeneric as String] as? Data,
      keyData.count == VaultCrypto.keyBytes,
      fpData.count == VaultCrypto.fingerprintBytes
    {
      guard let computed = VaultCrypto.fingerprint(vaultKey: keyData),
        VaultCrypto.constantTimeEqual(computed, fpData)
      else {
        VaultCrypto.wipe(&keyData)
        throw VaultAutofillError.fingerprintMismatch
      }
      return (key: keyData, fingerprint: fpData)
    }

    switch status {
    case errSecUserCanceled:
      throw VaultAutofillError.canceled
    case errSecItemNotFound, errSecAuthFailed, errSecDecode:
      throw VaultAutofillError.invalidated
    default:
      throw VaultAutofillError.failed
    }
  }

  /// Evaluates biometrics (with device passcode fallback disabled, matching
  /// `VaultKeystoreChannel.swift`) and loads the cached vault key.
  public func authenticateAndLoadKey(
    accountKey: String,
    reason: String,
    cancelTitle: String? = nil,
    completion: @escaping (Result<(key: Data, fingerprint: Data), VaultAutofillError>) -> Void
  ) {
    let context = LAContext()
    context.localizedFallbackTitle = ""
    if let cancelTitle = cancelTitle, !cancelTitle.isEmpty {
      context.localizedCancelTitle = cancelTitle
    }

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
      do {
        let loaded = try loadKey(accountKey: accountKey, context: context)
        completion(.success(loaded))
      } catch let error as VaultAutofillError {
        completion(.failure(error))
      } catch {
        completion(.failure(.failed))
      }
    }
  }

  private func baseKeychainQuery(accountKey: String) -> [String: Any] {
    var query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: serviceName,
      kSecAttrAccount as String: accountKey,
    ]
    if let accessGroup = accessGroup, !accessGroup.isEmpty {
      query[kSecAttrAccessGroup as String] = accessGroup
    }
    return query
  }
}

/// High-level native reader that combines the Keychain vault key, the shared
/// ciphertext cache, XChaCha20-Poly1305 decryption, and host matching.
public enum VaultAutofillReader {
  /// Opens every `formatVersion == 1` item in `snapshot` using `vaultKey`.
  ///
  /// Rejects the entire snapshot with ``VaultAutofillError/fingerprintMismatch``
  /// if `VaultCrypto.fingerprint(vaultKey:)` disagrees with
  /// `snapshot.keyFingerprint`. Items with an unsupported `formatVersion` or
  /// malformed ciphertext/JSON are skipped so a single future or corrupted item
  /// never crashes autofill.
  public static func openSnapshot(_ snapshot: VaultAutofillSnapshot, vaultKey: Data) throws
    -> [VaultOpenedItem]
  {
    guard snapshot.schema == VaultAutofillSnapshot.schema else {
      throw VaultAutofillError.malformedCache
    }
    guard let computedFingerprint = VaultCrypto.fingerprint(vaultKey: vaultKey),
      VaultCrypto.constantTimeEqual(computedFingerprint, snapshot.keyFingerprint)
    else {
      throw VaultAutofillError.fingerprintMismatch
    }

    var opened: [VaultOpenedItem] = []
    for item in snapshot.items {
      guard item.formatVersion == VaultCrypto.formatVersion else { continue }
      guard
        var plaintext = VaultCrypto.openItem(
          ciphertext: item.ciphertext,
          nonce: item.nonce,
          formatVersion: item.formatVersion,
          vaultKey: vaultKey
        )
      else {
        continue
      }
      defer { VaultCrypto.wipe(&plaintext) }
      if let decoded = VaultItemData.decode(plaintext) {
        opened.append(VaultOpenedItem(id: item.id, data: decoded))
      }
    }
    return opened
  }

  /// Opens `snapshot` with `vaultKey` and returns the login entries matching `url`.
  public static func matchingEntries(
    in snapshot: VaultAutofillSnapshot,
    vaultKey: Data,
    for url: String
  ) throws -> [VaultOpenedItem] {
    let items = try openSnapshot(snapshot, vaultKey: vaultKey)
    return items.filter { VaultHosts.matches(url: url, item: $0.data) }
  }

  /// Reads the cached snapshot for `accountKey`, verifies its fingerprint
  /// against the Keychain item, loads the vault key using the authenticated
  /// `LAContext`, decrypts matching login entries for `url`, and zeroes the
  /// vault key before returning.
  public static func readAndMatch(
    accountKey: String,
    url: String,
    context: LAContext,
    store: VaultKeychainStore = VaultKeychainStore(),
    cacheDirectory: URL? = nil
  ) throws -> [VaultOpenedItem] {
    let snapshot = try store.readSnapshot(accountKey: accountKey, in: cacheDirectory)
    if let storedFingerprint = store.readFingerprint(accountKey: accountKey),
      !VaultCrypto.constantTimeEqual(storedFingerprint, snapshot.keyFingerprint)
    {
      throw VaultAutofillError.fingerprintMismatch
    }
    var loaded = try store.loadKey(accountKey: accountKey, context: context)
    defer { VaultCrypto.wipe(&loaded.key) }
    guard VaultCrypto.constantTimeEqual(loaded.fingerprint, snapshot.keyFingerprint) else {
      throw VaultAutofillError.fingerprintMismatch
    }
    return try matchingEntries(in: snapshot, vaultKey: loaded.key, for: url)
  }
}
