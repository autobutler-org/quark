// cspell:ignore generichash outlen unkeyed
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show immutable;
import 'package:quark/models/vault_item.dart';
import 'package:quark/services/account_crypto.dart';
import 'package:sodium/sodium_sumo.dart' show SecureKey;

/// Maximum safe positive integer item ID representable cleanly in both Dart VM
/// and Dart Web / JavaScript (`2^53 - 1`, `Number.MAX_SAFE_INTEGER`).
const int vaultIntegrityMaxSafeInt = 0x1FFFFFFFFFFFFF;

/// Server and client upper bound on a serialized manifest (1 MiB, covering over
/// 26,000 items).
const int vaultIntegrityMaxManifestBytes = 1 << 20;

/// Abstraction over the BLAKE2b primitives required by the vault integrity
/// manifest format (#3617, #3703).
///
/// Production code uses [AccountCryptoVaultIntegrityHasher] over libsodium's
/// `crypto_generichash` (`SecureKey`-backed, never copying raw key bytes out of
/// native memory). Unit tests can inject a fast pure-Dart fake hasher to test
/// every verification branch without loading libsodium, or run against real
/// libsodium to pin wire compatibility.
abstract interface class VaultIntegrityHasher {
  /// Returns the 16-byte keyed BLAKE2b-128 fingerprint of the active vault key:
  /// `BLAKE2b-128(key = vaultKey, message = utf8("quark-vault-key-fingerprint-v1"))`.
  Uint8List keyFingerprint();

  /// Returns the 32-byte keyed BLAKE2b-256 MAC of [body] under the derived
  /// `manifestKey`:
  /// `manifestKey = BLAKE2b-256(key = vaultKey, message = utf8("quark-vault-manifest-key-v1"))`,
  /// `mac = BLAKE2b-256(key = manifestKey, message = body)`.
  Uint8List manifestMac(Uint8List body);

  /// Returns an unkeyed 32-byte BLAKE2b-256 hash of [message].
  Uint8List hash256(Uint8List message);
}

/// Production [VaultIntegrityHasher] backed by [AccountCrypto] and libsodium's
/// `crypto_generichash` (`BLAKE2b`) over an open vault [SecureKey].
class AccountCryptoVaultIntegrityHasher implements VaultIntegrityHasher {
  /// Creates a hasher bound to [crypto] and [vaultKey]. Caller keeps ownership
  /// of [vaultKey].
  AccountCryptoVaultIntegrityHasher(this.crypto, this.vaultKey);

  /// The initialized libsodium wrapper.
  final AccountCrypto crypto;

  /// The open 32-byte vault key.
  final SecureKey vaultKey;

  static final Uint8List _manifestKeyDomain = Uint8List.fromList(
    utf8.encode('quark-vault-manifest-key-v1'),
  );

  @override
  Uint8List keyFingerprint() => crypto.vaultKeyFingerprint(vaultKey);

  @override
  Uint8List manifestMac(Uint8List body) {
    final rawManifestKey = crypto.sodium.crypto.genericHash(
      message: _manifestKeyDomain,
      key: vaultKey,
      outLen: 32,
    );
    final manifestKey = crypto.sodium.secureCopy(rawManifestKey);
    rawManifestKey.fillRange(0, rawManifestKey.length, 0);
    try {
      return crypto.sodium.crypto.genericHash(
        message: body,
        key: manifestKey,
        outLen: 32,
      );
    } finally {
      manifestKey.dispose();
    }
  }

  @override
  Uint8List hash256(Uint8List message) =>
      crypto.sodium.crypto.genericHash(message: message, outLen: 32);
}

/// Wire snapshot returned by `GET /api/v1/vault/state` (#3617, #3703).
@immutable
class VaultIntegrityState {
  /// Creates a vault state snapshot.
  const VaultIntegrityState({
    required this.counter,
    required this.manifest,
    required this.items,
  });

  /// The server's plaintext compare-and-swap manifest counter (`0` when no
  /// manifest has been committed yet).
  final int counter;

  /// The opaque binary manifest bytes stored on `vault_keys`, or null when the
  /// vault predates manifests.
  final Uint8List? manifest;

  /// Every encrypted item stored for this account in the same snapshot.
  final List<VaultCiphertext> items;

  /// Decodes the JSON response of `GET /api/v1/vault/state`.
  factory VaultIntegrityState.fromJson(Map<String, dynamic> json) {
    final rawManifest = json['manifest'];
    final Uint8List? manifestBytes;
    if (rawManifest == null) {
      manifestBytes = null;
    } else if (rawManifest is String && rawManifest.isNotEmpty) {
      manifestBytes = base64Decode(rawManifest);
    } else {
      throw const FormatException('invalid vault state manifest');
    }
    final rawItems = json['items'] as List? ?? const [];
    return VaultIntegrityState(
      counter: (json['counter'] as num).toInt(),
      manifest: manifestBytes,
      items: [
        for (final item in rawItems)
          VaultCiphertext.fromJson(item as Map<String, dynamic>),
      ],
    );
  }
}

/// Atomic write payload for `POST /api/v1/vault/commit` (#3617, #3703).
@immutable
class VaultIntegrityCommit {
  /// Creates an atomic vault commit request.
  const VaultIntegrityCommit({
    required this.expectedCounter,
    required this.manifest,
    this.put = const [],
    this.delete = const [],
  });

  /// The manifest counter the server must currently hold for this commit to
  /// succeed (`0` for the first manifest).
  final int expectedCounter;

  /// The newly authenticated manifest bytes for `expectedCounter + 1`.
  final Uint8List manifest;

  /// Encrypted items to insert or update atomically.
  final List<VaultCiphertext> put;

  /// Item IDs to delete atomically.
  final List<int> delete;

  /// Encodes this commit as the JSON body of `POST /api/v1/vault/commit`.
  Map<String, dynamic> toJson() => {
    'expectedCounter': expectedCounter,
    'manifest': base64Encode(manifest),
    if (put.isNotEmpty)
      'put': [
        for (final item in put) {'id': item.id, ...item.toJson()},
      ],
    if (delete.isNotEmpty) 'delete': delete,
  };
}

/// One `(id, itemDigest)` entry inside a parsed [VaultIntegrityManifest].
@immutable
class VaultIntegrityManifestEntry {
  /// Creates a manifest entry.
  const VaultIntegrityManifestEntry({required this.id, required this.digest});

  /// The item ID in `[1, 2^53 - 1]`.
  final int id;

  /// The 32-byte domain-separated BLAKE2b-256 digest of the item's wire fields.
  final Uint8List digest;
}

/// A parsed and MAC-verified vault manifest (#3617, #3703).
@immutable
class VaultIntegrityManifest {
  /// Creates a parsed manifest.
  const VaultIntegrityManifest({
    required this.keyFp,
    required this.counter,
    required this.writtenAtMillis,
    required this.entries,
    required this.rawBytes,
    required this.headHash,
  });

  /// 16-byte vault key fingerprint authenticated inside the manifest.
  final Uint8List keyFp;

  /// Monotonic counter (`>= 1`).
  final int counter;

  /// Writer's UTC epoch milliseconds authenticated inside the manifest, used
  /// for human-readable restore copy only.
  final int writtenAtMillis;

  /// Sorted, unique `(id, itemDigest)` entries.
  final List<VaultIntegrityManifestEntry> entries;

  /// Exact canonical binary bytes (`body || mac`).
  final Uint8List rawBytes;

  /// 32-byte domain-separated hash of [rawBytes].
  final Uint8List headHash;

  /// Timestamp of this manifest in UTC.
  DateTime get writtenAt =>
      DateTime.fromMillisecondsSinceEpoch(writtenAtMillis, isUtc: true);

  /// The corresponding 65-byte head pin for local keystore storage.
  VaultIntegrityPin toPin() => VaultIntegrityPin(
    keyFp: keyFp,
    counter: counter,
    headHash: headHash,
    writtenAtMillis: writtenAtMillis,
  );
}

/// Fixed 65-byte non-secret head pin kept per `(host, username)` in the
/// platform keystore across sign-out and session expiry (#3617, #3703).
///
/// Binary layout (version 1):
/// - byte `0`: version (`1`)
/// - bytes `1..16`: `keyFp` (16 bytes)
/// - bytes `17..24`: `counter` (big-endian unsigned 64-bit)
/// - bytes `25..56`: `headHash` (32 bytes)
/// - bytes `57..64`: `writtenAtMillis` (big-endian unsigned 64-bit)
@immutable
class VaultIntegrityPin {
  /// Creates a vault head pin.
  const VaultIntegrityPin({
    required this.keyFp,
    required this.counter,
    required this.headHash,
    required this.writtenAtMillis,
  });

  /// Current binary format version.
  static const int version = 1;

  /// Exact serialized length in bytes.
  static const int byteLength = 65;

  /// 16-byte vault key fingerprint.
  final Uint8List keyFp;

  /// Highest verified manifest counter (`>= 1`).
  final int counter;

  /// 32-byte head hash of the highest verified manifest.
  final Uint8List headHash;

  /// UTC epoch milliseconds from that verified manifest.
  final int writtenAtMillis;

  /// Timestamp of the pinned manifest in UTC.
  DateTime get writtenAt =>
      DateTime.fromMillisecondsSinceEpoch(writtenAtMillis, isUtc: true);

  /// Encodes this pin into its canonical 65-byte representation.
  Uint8List encode() {
    if (keyFp.length != AccountCrypto.vaultKeyFingerprintBytes) {
      throw ArgumentError.value(keyFp.length, 'keyFp.length', 'must be 16');
    }
    if (headHash.length != VaultIntegrityCodec.digestBytes) {
      throw ArgumentError.value(
        headHash.length,
        'headHash.length',
        'must be 32',
      );
    }
    if (counter < 1 || counter > vaultIntegrityMaxSafeInt) {
      throw RangeError.range(counter, 1, vaultIntegrityMaxSafeInt, 'counter');
    }
    if (writtenAtMillis < 0 || writtenAtMillis > vaultIntegrityMaxSafeInt) {
      throw RangeError.range(
        writtenAtMillis,
        0,
        vaultIntegrityMaxSafeInt,
        'writtenAtMillis',
      );
    }
    final bytes = Uint8List(byteLength);
    final data = ByteData.sublistView(bytes);
    bytes[0] = version;
    bytes.setRange(1, 17, keyFp);
    VaultIntegrityCodec.writeBe64(data, 17, counter);
    bytes.setRange(25, 57, headHash);
    VaultIntegrityCodec.writeBe64(data, 57, writtenAtMillis);
    return bytes;
  }

  /// Decodes a 65-byte pin, or returns null when [bytes] are malformed or use
  /// an unsupported version.
  static VaultIntegrityPin? decode(Uint8List bytes) {
    if (bytes.length != byteLength || bytes[0] != version) return null;
    final data = ByteData.sublistView(bytes);
    final counter = VaultIntegrityCodec.readBe64(data, 17);
    final writtenAtMillis = VaultIntegrityCodec.readBe64(data, 57);
    if (counter == null || counter < 1 || writtenAtMillis == null) {
      return null;
    }
    return VaultIntegrityPin(
      keyFp: Uint8List.fromList(bytes.sublist(1, 17)),
      counter: counter,
      headHash: Uint8List.fromList(bytes.sublist(25, 57)),
      writtenAtMillis: writtenAtMillis,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is VaultIntegrityPin &&
          counter == other.counter &&
          writtenAtMillis == other.writtenAtMillis &&
          VaultIntegrityCodec.constantTimeEquals(keyFp, other.keyFp) &&
          VaultIntegrityCodec.constantTimeEquals(headHash, other.headHash);

  @override
  int get hashCode => Object.hash(
    counter,
    writtenAtMillis,
    Object.hashAll(keyFp),
    Object.hashAll(headHash),
  );
}

/// Outcome of reading an account's stored head pin from local platform storage
/// (#6035).
///
/// Distinguishes [VaultIntegrityPinAbsent] (no pin recorded yet, eligible for
/// Trust On First Use) from [VaultIntegrityPinCorrupt] and
/// [VaultIntegrityPinStorageError] (which must fail closed rather than
/// downgrading to first-sync behavior).
@immutable
sealed class VaultIntegrityPinReadResult {
  /// Creates a head-pin read result.
  const VaultIntegrityPinReadResult();
}

/// No head pin has been recorded for this account on this device yet.
final class VaultIntegrityPinAbsent extends VaultIntegrityPinReadResult {
  /// Creates an absent head-pin result.
  const VaultIntegrityPinAbsent();

  @override
  bool operator ==(Object other) => other is VaultIntegrityPinAbsent;

  @override
  int get hashCode => (VaultIntegrityPinAbsent).hashCode;

  @override
  String toString() => 'VaultIntegrityPinAbsent()';
}

/// A valid 65-byte head pin was read and decoded for this account.
final class VaultIntegrityPinPresent extends VaultIntegrityPinReadResult {
  /// Creates a present head-pin result holding [pin].
  const VaultIntegrityPinPresent(this.pin);

  /// The stored 65-byte vault head pin.
  final VaultIntegrityPin pin;

  @override
  bool operator ==(Object other) =>
      other is VaultIntegrityPinPresent && pin == other.pin;

  @override
  int get hashCode => Object.hash(VaultIntegrityPinPresent, pin);

  @override
  String toString() => 'VaultIntegrityPinPresent(counter: ${pin.counter})';
}

/// A stored head pin exists for this account, or its wrapped keystore entry was
/// tampered with or lost its wrapping key, so its bytes failed validation.
final class VaultIntegrityPinCorrupt extends VaultIntegrityPinReadResult {
  /// Creates a corrupt head-pin result.
  const VaultIntegrityPinCorrupt();

  @override
  bool operator ==(Object other) => other is VaultIntegrityPinCorrupt;

  @override
  int get hashCode => (VaultIntegrityPinCorrupt).hashCode;

  @override
  String toString() => 'VaultIntegrityPinCorrupt()';
}

/// The platform keystore, keychain, or fallback storage could not be read.
final class VaultIntegrityPinStorageError extends VaultIntegrityPinReadResult {
  /// Creates a storage-error head-pin result.
  const VaultIntegrityPinStorageError();

  @override
  bool operator ==(Object other) => other is VaultIntegrityPinStorageError;

  @override
  int get hashCode => (VaultIntegrityPinStorageError).hashCode;

  @override
  String toString() => 'VaultIntegrityPinStorageError()';
}

/// Canonical binary encoder, parser, and MAC verifier for vault manifests
/// (#3617, #3703).
abstract final class VaultIntegrityCodec {
  /// Length in bytes of BLAKE2b-256 digests, MACs, and `headHash`.
  static const int digestBytes = 32;

  /// Length in bytes of one `(be64(id) || itemDigest)` manifest entry.
  static const int entryBytes = 8 + digestBytes;

  /// Fixed header bytes before the item entries:
  /// `"quark-vault-manifest-v1\0"` (24) + `keyFp` (16) + `counter` (8) +
  /// `writtenAtMillis` (8) + `n` (4) = 60.
  static const int headerBytes = 60;

  /// Fixed overhead bytes (`headerBytes + mac`): 92.
  static const int fixedOverheadBytes = headerBytes + digestBytes;

  static const int _twoTo32 = 0x100000000;

  static final Uint8List _manifestPrefix = Uint8List.fromList([
    ...utf8.encode('quark-vault-manifest-v1'),
    0,
  ]);
  static final Uint8List _itemDigestPrefix = Uint8List.fromList([
    ...utf8.encode('quark-vault-item-digest-v1'),
    0,
  ]);
  static final Uint8List _headHashPrefix = Uint8List.fromList([
    ...utf8.encode('quark-vault-head-v1'),
    0,
  ]);

  /// Constant-time byte slice equality check.
  static bool constantTimeEquals(Uint8List a, Uint8List b) {
    if (a.length != b.length) return false;
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a[i] ^ b[i];
    }
    return diff == 0;
  }

  /// Writes an unsigned 64-bit integer in big-endian form safely across Dart VM
  /// and Dart Web (up to [vaultIntegrityMaxSafeInt]).
  static void writeBe64(ByteData data, int offset, int value) {
    if (value < 0 || value > vaultIntegrityMaxSafeInt) {
      throw RangeError.range(value, 0, vaultIntegrityMaxSafeInt, 'value');
    }
    final high = value ~/ _twoTo32;
    final low = value - (high * _twoTo32);
    data.setUint32(offset, high, Endian.big);
    data.setUint32(offset + 4, low, Endian.big);
  }

  /// Reads an unsigned 64-bit big-endian integer safely across Dart VM and Dart
  /// Web, returning null if the value exceeds [vaultIntegrityMaxSafeInt].
  static int? readBe64(ByteData data, int offset) {
    final high = data.getUint32(offset, Endian.big);
    final low = data.getUint32(offset + 4, Endian.big);
    if (high > 0x001FFFFF) return null;
    return high * _twoTo32 + low;
  }

  /// Computes the 32-byte domain-separated digest for one encrypted [item]:
  ///
  /// ```text
  /// BLAKE2b-256(
  ///   utf8("quark-vault-item-digest-v1") || 0x00
  ///   || be64(id)
  ///   || be32(formatVersion)
  ///   || be32(len(nonce)) || nonce
  ///   || be32(len(ciphertext)) || ciphertext
  /// )
  /// ```
  static Uint8List itemDigest(
    VaultIntegrityHasher hasher,
    VaultCiphertext item,
  ) => itemDigestWithHash(hasher.hash256, item);

  /// Computes [itemDigest] using an unkeyed 32-byte BLAKE2b-256 [hash256]
  /// callback (for locked autofill cache pre-verification where no `vaultKey`
  /// is open in memory).
  static Uint8List itemDigestWithHash(
    Uint8List Function(Uint8List message) hash256,
    VaultCiphertext item,
  ) {
    if (item.id < 1 || item.id > vaultIntegrityMaxSafeInt) {
      throw RangeError.range(item.id, 1, vaultIntegrityMaxSafeInt, 'item.id');
    }
    if (item.formatVersion < 1 || item.formatVersion > 0xFFFFFFFF) {
      throw RangeError.range(
        item.formatVersion,
        1,
        0xFFFFFFFF,
        'item.formatVersion',
      );
    }
    final total =
        _itemDigestPrefix.length +
        8 +
        4 +
        4 +
        item.nonce.length +
        4 +
        item.ciphertext.length;
    final buffer = Uint8List(total);
    final data = ByteData.sublistView(buffer);
    var offset = 0;
    buffer.setRange(
      offset,
      offset + _itemDigestPrefix.length,
      _itemDigestPrefix,
    );
    offset += _itemDigestPrefix.length;
    writeBe64(data, offset, item.id);
    offset += 8;
    data.setUint32(offset, item.formatVersion, Endian.big);
    offset += 4;
    data.setUint32(offset, item.nonce.length, Endian.big);
    offset += 4;
    buffer.setRange(offset, offset + item.nonce.length, item.nonce);
    offset += item.nonce.length;
    data.setUint32(offset, item.ciphertext.length, Endian.big);
    offset += 4;
    buffer.setRange(offset, offset + item.ciphertext.length, item.ciphertext);
    return hash256(buffer);
  }

  /// Computes `BLAKE2b-256(utf8("quark-vault-head-v1") || 0x00 || manifest)`.
  static Uint8List headHash(VaultIntegrityHasher hasher, Uint8List manifest) =>
      headHashWithHash(hasher.hash256, manifest);

  /// Computes [headHash] using an unkeyed 32-byte BLAKE2b-256 [hash256]
  /// callback.
  static Uint8List headHashWithHash(
    Uint8List Function(Uint8List message) hash256,
    Uint8List manifest,
  ) {
    final buffer = Uint8List(_headHashPrefix.length + manifest.length);
    buffer.setRange(0, _headHashPrefix.length, _headHashPrefix);
    buffer.setRange(_headHashPrefix.length, buffer.length, manifest);
    return hash256(buffer);
  }

  /// Builds and MACs a canonical binary manifest for [items] at [counter] and
  /// [writtenAtMillis].
  ///
  /// Sorts [items] strictly ascending by `id` and throws [ArgumentError] if any
  /// two items share an `id` or if the resulting manifest exceeds
  /// [vaultIntegrityMaxManifestBytes].
  static VaultIntegrityManifest buildManifest({
    required VaultIntegrityHasher hasher,
    required int counter,
    required int writtenAtMillis,
    required List<VaultCiphertext> items,
  }) {
    if (counter < 1 || counter > vaultIntegrityMaxSafeInt) {
      throw RangeError.range(counter, 1, vaultIntegrityMaxSafeInt, 'counter');
    }
    if (writtenAtMillis < 0 || writtenAtMillis > vaultIntegrityMaxSafeInt) {
      throw RangeError.range(
        writtenAtMillis,
        0,
        vaultIntegrityMaxSafeInt,
        'writtenAtMillis',
      );
    }
    final keyFp = hasher.keyFingerprint();
    if (keyFp.length != AccountCrypto.vaultKeyFingerprintBytes) {
      throw ArgumentError.value(
        keyFp.length,
        'keyFp.length',
        'must be ${AccountCrypto.vaultKeyFingerprintBytes}',
      );
    }
    final sorted = List<VaultCiphertext>.of(items)
      ..sort((a, b) => a.id.compareTo(b.id));
    for (var i = 0; i < sorted.length; i++) {
      if (sorted[i].id < 1 || sorted[i].id > vaultIntegrityMaxSafeInt) {
        throw RangeError.range(
          sorted[i].id,
          1,
          vaultIntegrityMaxSafeInt,
          'items[$i].id',
        );
      }
      if (i > 0 && sorted[i].id == sorted[i - 1].id) {
        throw ArgumentError.value(
          sorted[i].id,
          'items',
          'duplicate item id in manifest',
        );
      }
    }

    final totalBytes = fixedOverheadBytes + sorted.length * entryBytes;
    if (totalBytes > vaultIntegrityMaxManifestBytes) {
      throw ArgumentError.value(
        totalBytes,
        'items',
        'manifest exceeds $vaultIntegrityMaxManifestBytes bytes',
      );
    }

    final bytes = Uint8List(totalBytes);
    final data = ByteData.sublistView(bytes);
    bytes.setRange(0, _manifestPrefix.length, _manifestPrefix);
    bytes.setRange(24, 40, keyFp);
    writeBe64(data, 40, counter);
    writeBe64(data, 48, writtenAtMillis);
    data.setUint32(56, sorted.length, Endian.big);

    final entries = <VaultIntegrityManifestEntry>[];
    var offset = headerBytes;
    for (final item in sorted) {
      final digest = itemDigest(hasher, item);
      writeBe64(data, offset, item.id);
      offset += 8;
      bytes.setRange(offset, offset + digestBytes, digest);
      offset += digestBytes;
      entries.add(VaultIntegrityManifestEntry(id: item.id, digest: digest));
    }

    final body = Uint8List.sublistView(bytes, 0, totalBytes - digestBytes);
    final mac = hasher.manifestMac(body);
    if (mac.length != digestBytes) {
      throw StateError('manifest MAC must be $digestBytes bytes');
    }
    bytes.setRange(totalBytes - digestBytes, totalBytes, mac);

    final head = headHash(hasher, bytes);
    return VaultIntegrityManifest(
      keyFp: Uint8List.fromList(keyFp),
      counter: counter,
      writtenAtMillis: writtenAtMillis,
      entries: List.unmodifiable(entries),
      rawBytes: bytes,
      headHash: head,
    );
  }

  /// Parses [bytes], verifies structural invariants (exact length, header
  /// prefix, `counter >= 1`, strictly ascending unique IDs), verifies the MAC
  /// in constant time under [hasher], and checks `keyFp` against the active
  /// vault key. Returns null on any failure.
  static VaultIntegrityManifest? parseAndVerify({
    required VaultIntegrityHasher hasher,
    required Uint8List bytes,
  }) {
    if (bytes.length < fixedOverheadBytes ||
        bytes.length > vaultIntegrityMaxManifestBytes) {
      return null;
    }
    for (var i = 0; i < _manifestPrefix.length; i++) {
      if (bytes[i] != _manifestPrefix[i]) return null;
    }
    final data = ByteData.sublistView(bytes);
    final count = data.getUint32(56, Endian.big);
    if (bytes.length != fixedOverheadBytes + count * entryBytes) {
      return null;
    }

    final body = Uint8List.sublistView(bytes, 0, bytes.length - digestBytes);
    final providedMac = Uint8List.sublistView(
      bytes,
      bytes.length - digestBytes,
    );
    final expectedMac = hasher.manifestMac(body);
    if (!constantTimeEquals(providedMac, expectedMac)) {
      return null;
    }

    return _parseValidatedStructure(
      bytes: bytes,
      data: data,
      count: count,
      expectedKeyFp: hasher.keyFingerprint(),
      hash256: hasher.hash256,
    );
  }

  /// Verifies every non-keyed manifest, item-digest, and head-pin invariant on
  /// [state] for [VaultAutofillController] while the vault is locked (without
  /// requiring an open `vaultKey` or prompting for biometrics, #5486).
  ///
  /// Native autofill readers verify the keyed BLAKE2b-256 MAC under `vaultKey`
  /// alongside all of these checks before decrypting any credential.
  static bool verifyUnkeyedState({
    required Uint8List Function(Uint8List message) hash256,
    required Uint8List expectedKeyFp,
    required VaultIntegrityState state,
    VaultIntegrityPin? pin,
    VaultIntegrityPinReadResult? pinResult,
  }) {
    assert(
      pin == null || pinResult == null,
      'Pass either pin or pinResult, not both.',
    );
    final effectivePinResult =
        pinResult ??
        (pin == null
            ? const VaultIntegrityPinAbsent()
            : VaultIntegrityPinPresent(pin));
    final VaultIntegrityPin? resolvedPin;
    switch (effectivePinResult) {
      case VaultIntegrityPinCorrupt():
      case VaultIntegrityPinStorageError():
        return false;
      case VaultIntegrityPinAbsent():
        resolvedPin = null;
      case VaultIntegrityPinPresent(pin: final storedPin):
        resolvedPin = storedPin;
    }

    if (expectedKeyFp.length != AccountCrypto.vaultKeyFingerprintBytes) {
      return false;
    }
    if (state.counter < 0 || state.counter > vaultIntegrityMaxSafeInt) {
      return false;
    }
    if (resolvedPin != null &&
        !constantTimeEquals(resolvedPin.keyFp, expectedKeyFp)) {
      return false;
    }

    final rawManifest = state.manifest;
    if (rawManifest == null) {
      return state.counter == 0 && resolvedPin == null;
    }
    if (rawManifest.length < fixedOverheadBytes ||
        rawManifest.length > vaultIntegrityMaxManifestBytes) {
      return false;
    }
    for (var i = 0; i < _manifestPrefix.length; i++) {
      if (rawManifest[i] != _manifestPrefix[i]) return false;
    }
    final data = ByteData.sublistView(rawManifest);
    final count = data.getUint32(56, Endian.big);
    if (rawManifest.length != fixedOverheadBytes + count * entryBytes) {
      return false;
    }

    final parsed = _parseValidatedStructure(
      bytes: rawManifest,
      data: data,
      count: count,
      expectedKeyFp: expectedKeyFp,
      hash256: hash256,
    );
    if (parsed == null || parsed.counter != state.counter) {
      return false;
    }
    if (state.items.length != parsed.entries.length) {
      return false;
    }

    final expectedDigests = <int, Uint8List>{
      for (final entry in parsed.entries) entry.id: entry.digest,
    };
    final seenIds = <int>{};
    for (final item in state.items) {
      if (!seenIds.add(item.id)) return false;
      final expectedDigest = expectedDigests[item.id];
      if (expectedDigest == null) return false;
      if (item.id < 1 ||
          item.id > vaultIntegrityMaxSafeInt ||
          item.formatVersion < 1 ||
          item.formatVersion > 0xFFFFFFFF) {
        return false;
      }
      final actualDigest = itemDigestWithHash(hash256, item);
      if (!constantTimeEquals(actualDigest, expectedDigest)) {
        return false;
      }
    }
    if (seenIds.length != expectedDigests.length) {
      return false;
    }

    if (resolvedPin != null) {
      if (parsed.counter < resolvedPin.counter) return false;
      if (parsed.counter == resolvedPin.counter &&
          !constantTimeEquals(parsed.headHash, resolvedPin.headHash)) {
        return false;
      }
    }
    return true;
  }

  static VaultIntegrityManifest? _parseValidatedStructure({
    required Uint8List bytes,
    required ByteData data,
    required int count,
    required Uint8List expectedKeyFp,
    required Uint8List Function(Uint8List message) hash256,
  }) {
    final keyFp = Uint8List.fromList(bytes.sublist(24, 40));
    if (!constantTimeEquals(keyFp, expectedKeyFp)) {
      return null;
    }

    final counter = readBe64(data, 40);
    final writtenAtMillis = readBe64(data, 48);
    if (counter == null || counter < 1 || writtenAtMillis == null) {
      return null;
    }

    final entries = <VaultIntegrityManifestEntry>[];
    var prevId = 0;
    var offset = headerBytes;
    for (var i = 0; i < count; i++) {
      final id = readBe64(data, offset);
      offset += 8;
      if (id == null || id < 1 || id <= prevId) {
        return null;
      }
      prevId = id;
      final digest = Uint8List.fromList(
        bytes.sublist(offset, offset + digestBytes),
      );
      offset += digestBytes;
      entries.add(VaultIntegrityManifestEntry(id: id, digest: digest));
    }

    return VaultIntegrityManifest(
      keyFp: keyFp,
      counter: counter,
      writtenAtMillis: writtenAtMillis,
      entries: List.unmodifiable(entries),
      rawBytes: Uint8List.fromList(bytes),
      headHash: headHashWithHash(hash256, bytes),
    );
  }
}

/// Which integrity problem was detected when checking a synced vault state
/// (#3617, #3703).
enum VaultIntegrityProblemKind {
  /// The server sent an older manifest (`counter < pin.counter`) or omitted the
  /// manifest on a vault this device previously pinned.
  rollback,

  /// The manifest failed verification, disagreed with the server's counter, or
  /// the served items disagreed with the manifest (dropped, extra/duplicated,
  /// swapped, altered, or individually rolled-back items).
  tampered,

  /// The server sent a different valid manifest at the exact same counter this
  /// device last verified (`counter == pin.counter && headHash != pin.headHash`).
  fork,

  /// The server served a vault encrypted under a different vault key than this
  /// device last trusted (`keyFp != pin.keyFp`).
  replaced,

  /// This device's stored head pin was damaged or lost its wrapping key, so
  /// rollback and vault-replacement checks cannot succeed without explicit user
  /// confirmation (#6035).
  pinCorrupt,

  /// Secure storage on this device failed to read an existing head pin or
  /// failed to persist a new head pin (#6035).
  pinStorageError,
}

/// Outcome of verifying a [VaultIntegrityState] against the active vault key
/// and any local [VaultIntegrityPin] (#3617, #3703).
sealed class VaultIntegrityCheckResult {
  /// Creates a check result.
  const VaultIntegrityCheckResult();
}

/// Every integrity check passed: the manifest MAC, `keyFp`, item digests, and
/// monotonic head pin all agree.
final class VaultIntegrityVerified extends VaultIntegrityCheckResult {
  /// Creates a verified result.
  const VaultIntegrityVerified({
    required this.manifest,
    required this.nextPin,
    required this.isFirstSync,
  });

  /// The verified manifest from the server.
  final VaultIntegrityManifest manifest;

  /// The pin to save in the local keystore.
  final VaultIntegrityPin nextPin;

  /// Whether this device had no prior head pin for this account (new device or
  /// fresh install under Trust On First Use).
  final bool isFirstSync;
}

/// The vault has no manifest yet (`manifest == null && counter == 0`) and this
/// device has no prior pin: the client should build and commit counter `1`.
final class VaultIntegrityNeedsBootstrap extends VaultIntegrityCheckResult {
  /// Creates a bootstrap-needed result.
  const VaultIntegrityNeedsBootstrap();
}

/// An integrity problem was detected. The caller must warn the user in plain
/// words, pause writes and autofill, keep entries viewable and exportable, and
/// never lower or overwrite the local pin without explicit user confirmation.
final class VaultIntegrityAlert extends VaultIntegrityCheckResult {
  /// Creates an integrity alert.
  const VaultIntegrityAlert({
    required this.kind,
    this.manifestStripped = false,
    this.badManifest = false,
    this.missingCount = 0,
    this.alteredItemIds = const {},
    this.unexpectedItemIds = const {},
    this.servedCounter = 0,
    this.pinnedCounter,
    this.servedWrittenAt,
    this.pinnedWrittenAt,
    this.candidatePin,
  });

  /// The classified integrity problem.
  final VaultIntegrityProblemKind kind;

  /// True when the server sent no manifest (`manifest == null`) for an account
  /// this device previously pinned.
  final bool manifestStripped;

  /// True when the manifest itself failed structural, MAC, `keyFp`, or counter
  /// verification.
  final bool badManifest;

  /// Number of entries named in the manifest that were absent from the server's
  /// item list (dropped items).
  final int missingCount;

  /// IDs of items present in both the manifest and the server's item list whose
  /// ciphertext/nonce/version digest disagreed (swapped, altered, or rolled
  /// back).
  final Set<int> alteredItemIds;

  /// IDs of items returned by the server that are not in the manifest (extra or
  /// duplicated items).
  final Set<int> unexpectedItemIds;

  /// Counter reported by the served manifest (or `0` when stripped/unverified).
  final int servedCounter;

  /// Counter previously pinned on this device, when one existed.
  final int? pinnedCounter;

  /// Authenticated timestamp inside the served manifest, when verified.
  final DateTime? servedWrittenAt;

  /// Timestamp recorded in this device's prior pin, when one existed.
  final DateTime? pinnedWrittenAt;

  /// The verified pin that can be adopted if the user explicitly confirms
  /// keeping this version or using this vault; null when the served manifest
  /// was stripped or tampered (in which case confirming commits a clean
  /// manifest over the served items).
  final VaultIntegrityPin? candidatePin;

  /// Every served item ID affected by an integrity mismatch so the list can
  /// mark those rows calmly without hiding them.
  Set<int> get affectedItemIds => {...alteredItemIds, ...unexpectedItemIds};

  /// Total count of changed/swapped/extra items detected.
  int get changedCount => alteredItemIds.length + unexpectedItemIds.length;
}

/// Runs the full vault integrity verification algorithm (#3617, #3703) purely
/// over [state], [hasher] (for the active open vault key), and any local [pin].
///
/// Order of checks:
/// 1. Presence (`manifest == null` -> bootstrap if unpinned, else replaced or
///    rollback with `manifestStripped: true`).
/// 2. Manifest structure, constant-time MAC, `keyFp` match, and plaintext
///    `state.counter == manifest.counter` -> tampering on any failure.
/// 3. Item digest comparison against every served item (catching dropped,
///    unexpected/duplicated, swapped, altered, and rolled-back items) ->
///    tampering on any mismatch.
/// 4. Local pin comparison (`keyFp` mismatch -> replaced; `counter < pin` ->
///    rollback; `counter == pin && headHash != pin` -> fork; otherwise valid).
VaultIntegrityCheckResult verifyVaultIntegrity({
  required VaultIntegrityHasher hasher,
  required VaultIntegrityState state,
  VaultIntegrityPin? pin,
  VaultIntegrityPinReadResult? pinResult,
}) {
  assert(
    pin == null || pinResult == null,
    'Pass either pin or pinResult, not both.',
  );
  final effectivePinResult =
      pinResult ??
      (pin == null
          ? const VaultIntegrityPinAbsent()
          : VaultIntegrityPinPresent(pin));
  final VaultIntegrityProblemKind? pinProblem = switch (effectivePinResult) {
    VaultIntegrityPinAbsent() => null,
    VaultIntegrityPinPresent() => null,
    VaultIntegrityPinCorrupt() => VaultIntegrityProblemKind.pinCorrupt,
    VaultIntegrityPinStorageError() =>
      VaultIntegrityProblemKind.pinStorageError,
  };
  final resolvedPin = switch (effectivePinResult) {
    VaultIntegrityPinPresent(pin: final storedPin) => storedPin,
    _ => null,
  };
  final currentKeyFp = hasher.keyFingerprint();

  // 1. Check manifest presence.
  final rawManifest = state.manifest;
  if (rawManifest == null) {
    if (pinProblem != null) {
      if (state.counter != 0) {
        return VaultIntegrityAlert(
          kind: VaultIntegrityProblemKind.tampered,
          badManifest: true,
          servedCounter: state.counter,
        );
      }
      return VaultIntegrityAlert(
        kind: pinProblem,
        manifestStripped: true,
        servedCounter: 0,
      );
    }
    if (resolvedPin == null) {
      // Pre-manifest vault on an unpinned device. If the server claims a
      // non-zero counter without sending a manifest, treat it as tampering.
      if (state.counter != 0) {
        return VaultIntegrityAlert(
          kind: VaultIntegrityProblemKind.tampered,
          badManifest: true,
          servedCounter: state.counter,
        );
      }
      return const VaultIntegrityNeedsBootstrap();
    }
    if (!VaultIntegrityCodec.constantTimeEquals(
      resolvedPin.keyFp,
      currentKeyFp,
    )) {
      return VaultIntegrityAlert(
        kind: VaultIntegrityProblemKind.replaced,
        manifestStripped: true,
        servedCounter: state.counter,
        pinnedCounter: resolvedPin.counter,
        pinnedWrittenAt: resolvedPin.writtenAt,
      );
    }
    return VaultIntegrityAlert(
      kind: VaultIntegrityProblemKind.rollback,
      manifestStripped: true,
      servedCounter: state.counter,
      pinnedCounter: resolvedPin.counter,
      pinnedWrittenAt: resolvedPin.writtenAt,
    );
  }

  // 2. Parse and verify manifest structure, MAC, keyFp, and plaintext counter.
  final manifest = VaultIntegrityCodec.parseAndVerify(
    hasher: hasher,
    bytes: rawManifest,
  );
  if (manifest == null || manifest.counter != state.counter) {
    return VaultIntegrityAlert(
      kind: VaultIntegrityProblemKind.tampered,
      badManifest: true,
      servedCounter: state.counter,
      pinnedCounter: resolvedPin?.counter,
      pinnedWrittenAt: resolvedPin?.writtenAt,
    );
  }

  // 3. Compare served items against manifest digests.
  final expectedDigests = <int, Uint8List>{
    for (final entry in manifest.entries) entry.id: entry.digest,
  };
  final seenIds = <int>{};
  final alteredIds = <int>{};
  final unexpectedIds = <int>{};

  for (final item in state.items) {
    if (!seenIds.add(item.id)) {
      // Duplicate row for the same ID from the server.
      unexpectedIds.add(item.id);
      continue;
    }
    final expectedDigest = expectedDigests[item.id];
    if (expectedDigest == null) {
      unexpectedIds.add(item.id);
      continue;
    }
    if (item.id < 1 ||
        item.id > vaultIntegrityMaxSafeInt ||
        item.formatVersion < 1 ||
        item.formatVersion > 0xFFFFFFFF) {
      alteredIds.add(item.id);
      continue;
    }
    final actualDigest = VaultIntegrityCodec.itemDigest(hasher, item);
    if (!VaultIntegrityCodec.constantTimeEquals(actualDigest, expectedDigest)) {
      alteredIds.add(item.id);
    }
  }

  var missingCount = 0;
  for (final id in expectedDigests.keys) {
    if (!seenIds.contains(id)) {
      missingCount++;
    }
  }

  if (missingCount > 0 || alteredIds.isNotEmpty || unexpectedIds.isNotEmpty) {
    return VaultIntegrityAlert(
      kind: VaultIntegrityProblemKind.tampered,
      missingCount: missingCount,
      alteredItemIds: Set.unmodifiable(alteredIds),
      unexpectedItemIds: Set.unmodifiable(unexpectedIds),
      servedCounter: manifest.counter,
      pinnedCounter: resolvedPin?.counter,
      servedWrittenAt: manifest.writtenAt,
      pinnedWrittenAt: resolvedPin?.writtenAt,
    );
  }

  // 4. Compare against local head pin.
  final candidatePin = manifest.toPin();
  if (pinProblem != null) {
    return VaultIntegrityAlert(
      kind: pinProblem,
      servedCounter: manifest.counter,
      servedWrittenAt: manifest.writtenAt,
      candidatePin: candidatePin,
    );
  }
  if (resolvedPin == null) {
    return VaultIntegrityVerified(
      manifest: manifest,
      nextPin: candidatePin,
      isFirstSync: true,
    );
  }

  if (!VaultIntegrityCodec.constantTimeEquals(
    resolvedPin.keyFp,
    manifest.keyFp,
  )) {
    return VaultIntegrityAlert(
      kind: VaultIntegrityProblemKind.replaced,
      servedCounter: manifest.counter,
      pinnedCounter: resolvedPin.counter,
      servedWrittenAt: manifest.writtenAt,
      pinnedWrittenAt: resolvedPin.writtenAt,
      candidatePin: candidatePin,
    );
  }

  if (manifest.counter < resolvedPin.counter) {
    return VaultIntegrityAlert(
      kind: VaultIntegrityProblemKind.rollback,
      servedCounter: manifest.counter,
      pinnedCounter: resolvedPin.counter,
      servedWrittenAt: manifest.writtenAt,
      pinnedWrittenAt: resolvedPin.writtenAt,
      candidatePin: candidatePin,
    );
  }

  if (manifest.counter == resolvedPin.counter &&
      !VaultIntegrityCodec.constantTimeEquals(
        manifest.headHash,
        resolvedPin.headHash,
      )) {
    return VaultIntegrityAlert(
      kind: VaultIntegrityProblemKind.fork,
      servedCounter: manifest.counter,
      pinnedCounter: resolvedPin.counter,
      servedWrittenAt: manifest.writtenAt,
      pinnedWrittenAt: resolvedPin.writtenAt,
      candidatePin: candidatePin,
    );
  }

  return VaultIntegrityVerified(
    manifest: manifest,
    nextPin: candidatePin,
    isFirstSync: false,
  );
}
