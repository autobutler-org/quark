import 'dart:convert';
import 'dart:typed_data';

import 'package:quark/models/vault_item.dart';
import 'package:quark/services/account_crypto.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/vault_autofill_cache_io.dart'
    if (dart.library.js_interop) 'package:quark/services/vault_autofill_cache_web.dart'
    as platform;
import 'package:quark/services/vault_biometric_keystore.dart';
import 'package:quark/services/vault_integrity.dart';

/// A decoded snapshot of the shared native autofill vault cache (#3596, #5486).
///
/// Contains only connection labels (`host`, `username`), the non-secret
/// 16-byte `keyFingerprint` stored beside the biometric vault key (#3595),
/// the sync timestamp, the authenticated vault manifest and monotonic counter
/// (#3617), and the server's ciphertext items. Never holds plaintext entries,
/// passwords, session tokens, or vault keys.
class VaultAutofillSnapshot {
  /// Creates a decoded autofill cache snapshot.
  const VaultAutofillSnapshot({
    required this.schema,
    required this.host,
    required this.username,
    required this.keyFingerprint,
    required this.syncedAt,
    required this.items,
    this.counter = 0,
    this.manifest,
  });

  /// Cache wire format version.
  final int schema;

  /// Normalized Quark address for the cached account.
  final String host;

  /// Signed-in account username for the cached account.
  final String username;

  /// 16-byte keyed BLAKE2b fingerprint of the vault key in the platform
  /// keystore (#3595, #3706).
  final Uint8List keyFingerprint;

  /// UTC timestamp when the server item list was last fetched.
  final DateTime syncedAt;

  /// Compare-and-swap vault manifest counter from `GET /api/v1/vault/state`
  /// (`0` for legacy pre-manifest vaults, #5486).
  final int counter;

  /// Opaque MACed binary vault manifest from `GET /api/v1/vault/state`, or
  /// null for legacy pre-manifest vaults (#5486).
  final Uint8List? manifest;

  /// Encrypted vault items verbatim as returned by `GET /api/v1/vault/state`.
  final List<VaultCiphertext> items;

  /// Whether this snapshot is older than [VaultAutofillCache.staleAfter] at
  /// [now] (#3706).
  bool isStaleAt(DateTime now) =>
      now.toUtc().difference(syncedAt.toUtc()) > VaultAutofillCache.staleAfter;
}

/// Shared encrypted vault ciphertext cache format and naming for native
/// autofill on iOS and Android (#3596, #3706).
///
/// The cache stores only what `GET /api/v1/vault/items` returns — each item's
/// `id`, `ciphertext`, `nonce`, and `formatVersion` in base64 — alongside the
/// Quark address, username, sync time, and the 16-byte `keyFingerprint` from
/// the platform keystore added in #5291. No plaintext secrets, passwords,
/// session tokens, wrapped keys, or KDF parameters are ever written.
abstract final class VaultAutofillCache {
  /// The iOS App Group identifier shared between the app and its Credential
  /// Provider extension (#3706).
  static const String appGroup = 'group.org.autobutler.quark';

  /// Directory name holding per-account cache files inside the iOS App Group
  /// container (`Library/Application Support/vault-autofill/`) and Android's
  /// `noBackupFilesDir` (`vault-autofill/`).
  static const String directoryName = 'vault-autofill';

  /// Cache JSON schema version checked by native readers.
  static const int schema = 1;

  /// Age threshold after which native autofill notes when the cache was last
  /// refreshed (#3706).
  static const Duration staleAfter = Duration(days: 7);

  static final RegExp _accountKeyPattern = RegExp(r'^acct_[0-9a-f]{64}$');

  /// Deterministic opaque account identifier matching the platform biometric
  /// keystore (#3595, #3706):
  /// `acct_<hex(sha256(normalizedHost + "\0" + username))>`.
  ///
  /// Returns null when [host] or [username] is missing or blank.
  static String? accountKey({
    required String? host,
    required String? username,
  }) => vaultBiometricAccountKey(host: host, username: username);

  /// Whether [accountKey] has the expected opaque `acct_<64 lowercase hex>`
  /// format, rejecting path separators or arbitrary strings.
  static bool isValidAccountKey(String accountKey) =>
      _accountKeyPattern.hasMatch(accountKey);

  /// File name for [accountKey] inside [directoryName].
  static String fileName(String accountKey) {
    if (!isValidAccountKey(accountKey)) {
      throw ArgumentError.value(
        accountKey,
        'accountKey',
        'invalid autofill account key',
      );
    }
    return '$accountKey.json';
  }

  /// Normalizes [host] into the canonical Quark address stored in the cache:
  /// scheme-prefixed via [normalizeHostAddress] and without trailing slashes.
  static String normalizeHost(String host) {
    final normalized = normalizeHostAddress(host);
    final stripped = normalized.replaceAll(RegExp(r'/+$'), '');
    return stripped.isEmpty ? normalized : stripped;
  }

  /// Encodes the cache payload for ([host], [username]) holding [items]
  /// encrypted under the vault key identified by [keyFingerprint] at
  /// [syncedAt], together with [counter] and [manifest] (#5486).
  static String encode({
    required String host,
    required String username,
    required Uint8List keyFingerprint,
    required List<VaultCiphertext> items,
    required DateTime syncedAt,
    int counter = 0,
    Uint8List? manifest,
  }) {
    final cleanHost = normalizeHost(host);
    if (cleanHost.isEmpty) {
      throw ArgumentError.value(host, 'host', 'host must not be empty');
    }
    if (username.isEmpty) {
      throw ArgumentError.value(
        username,
        'username',
        'username must not be empty',
      );
    }
    if (keyFingerprint.length != AccountCrypto.vaultKeyFingerprintBytes) {
      throw ArgumentError.value(
        keyFingerprint.length,
        'keyFingerprint.length',
        'keyFingerprint must be ${AccountCrypto.vaultKeyFingerprintBytes} '
            'bytes',
      );
    }
    if (counter < 0 || counter > vaultIntegrityMaxSafeInt) {
      throw RangeError.range(counter, 0, vaultIntegrityMaxSafeInt, 'counter');
    }
    if (manifest != null &&
        (manifest.isEmpty ||
            manifest.length > vaultIntegrityMaxManifestBytes)) {
      throw ArgumentError.value(
        manifest.length,
        'manifest.length',
        'manifest must be 1..$vaultIntegrityMaxManifestBytes bytes',
      );
    }
    return jsonEncode({
      'schema': schema,
      'host': cleanHost,
      'username': username,
      'keyFingerprint': base64Encode(keyFingerprint),
      'syncedAt': syncedAt.toUtc().toIso8601String(),
      'counter': counter,
      'manifest': manifest == null ? null : base64Encode(manifest),
      'items': [
        for (final item in items) {'id': item.id, ...item.toJson()},
      ],
    });
  }

  /// Parses an encoded cache file back into a [VaultAutofillSnapshot], or
  /// returns null when [raw] is malformed or uses an unsupported schema.
  ///
  /// Older pre-#5486 cache files that omit `counter` and `manifest` decode
  /// with `counter: 0` and `manifest: null`.
  static VaultAutofillSnapshot? decode(String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return null;
      if (decoded['schema'] != schema) return null;
      final host = decoded['host'];
      final username = decoded['username'];
      final fpRaw = decoded['keyFingerprint'];
      final syncedAtRaw = decoded['syncedAt'];
      final itemsRaw = decoded['items'];
      if (host is! String ||
          host.isEmpty ||
          username is! String ||
          username.isEmpty ||
          fpRaw is! String ||
          syncedAtRaw is! String ||
          itemsRaw is! List) {
        return null;
      }
      final int counter;
      if (!decoded.containsKey('counter')) {
        counter = 0;
      } else {
        final counterRaw = decoded['counter'];
        if (counterRaw is! num || !counterRaw.isFinite) return null;
        final asInt = counterRaw.toInt();
        if (counterRaw != asInt ||
            asInt < 0 ||
            asInt > vaultIntegrityMaxSafeInt) {
          return null;
        }
        counter = asInt;
      }
      final Uint8List? manifest;
      if (!decoded.containsKey('manifest') || decoded['manifest'] == null) {
        manifest = null;
      } else {
        final manifestRaw = decoded['manifest'];
        if (manifestRaw is! String || manifestRaw.isEmpty) return null;
        final bytes = base64Decode(manifestRaw);
        if (bytes.isEmpty || bytes.length > vaultIntegrityMaxManifestBytes) {
          return null;
        }
        manifest = bytes;
      }
      final fingerprint = base64Decode(fpRaw);
      if (fingerprint.length != AccountCrypto.vaultKeyFingerprintBytes) {
        return null;
      }
      final syncedAt = DateTime.tryParse(syncedAtRaw)?.toUtc();
      if (syncedAt == null) return null;
      final items = <VaultCiphertext>[];
      for (final entry in itemsRaw) {
        if (entry is! Map<String, dynamic>) return null;
        items.add(VaultCiphertext.fromJson(entry));
      }
      return VaultAutofillSnapshot(
        schema: schema,
        host: host,
        username: username,
        keyFingerprint: fingerprint,
        syncedAt: syncedAt,
        counter: counter,
        manifest: manifest,
        items: items,
      );
    } catch (_) {
      return null;
    }
  }
}

/// Platform-split storage for the shared native autofill ciphertext cache
/// (#3596).
///
/// On iOS this writes into the `group.org.autobutler.quark` App Group
/// container (excluded from backup); on Android into `noBackupFilesDir`. On
/// web and desktop, every operation is a no-op.
abstract interface class VaultAutofillCacheStore {
  /// Atomically writes [contents] to [accountKey]'s cache file and removes
  /// any other account's cache file so only the active account is cached.
  Future<void> write(String accountKey, String contents);

  /// Reads [accountKey]'s raw cache JSON, or null when absent or unsupported.
  Future<String?> read(String accountKey);

  /// Deletes [accountKey]'s cache file, if present.
  Future<void> delete(String accountKey);

  /// Deletes every cached autofill file on this device.
  Future<void> clear();
}

/// The platform cache store for the current target.
VaultAutofillCacheStore get vaultAutofillCacheStore =>
    platform.vaultAutofillCacheStore;

/// Best-effort deletion of the autofill ciphertext cache for ([host],
/// [username]), used on sign-out, account deletion, and host removal (#3596).
Future<void> forgetVaultAutofillCache({
  required String? host,
  required String? username,
  VaultAutofillCacheStore? store,
}) async {
  final accountKey = VaultAutofillCache.accountKey(
    host: host,
    username: username,
  );
  if (accountKey == null) return;
  try {
    await (store ?? vaultAutofillCacheStore).delete(accountKey);
  } catch (_) {
    // Best-effort: never block sign-out or host removal on a storage error.
  }
}
