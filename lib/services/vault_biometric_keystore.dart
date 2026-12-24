import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:quark/services/vault_biometric_keystore_io.dart'
    if (dart.library.js_interop) 'package:quark/services/vault_biometric_keystore_web.dart'
    as platform;

/// Why a biometric vault keystore operation did not succeed (#3595).
enum VaultBiometricFailureReason {
  /// The user dismissed or canceled the biometric prompt.
  canceled,

  /// The device's biometric enrollment changed or was removed, so the cached
  /// key was invalidated and deleted; the user must unlock with their password.
  invalidated,

  /// Biometric unlock is not available on this device or no key is stored.
  unavailable,

  /// The biometric check or keystore operation failed for another reason.
  failed,
}

/// Outcome of loading a cached vault key behind biometrics (#3595).
sealed class VaultBiometricLoadResult {
  /// Creates a load result.
  const VaultBiometricLoadResult();
}

/// The platform keystore released the 32-byte vault key and its 16-byte
/// fingerprint after a biometric check.
final class VaultBiometricKeyLoaded extends VaultBiometricLoadResult {
  /// Creates a loaded key result. Callers should copy [key] into a `SecureKey`
  /// and zero [key] promptly.
  const VaultBiometricKeyLoaded({required this.key, required this.fingerprint});

  /// The 32-byte unwrapped vault key.
  final Uint8List key;

  /// The 16-byte keyed BLAKE2b fingerprint recorded beside the cached key.
  final Uint8List fingerprint;
}

/// Loading the cached vault key did not produce a key.
final class VaultBiometricKeyFailed extends VaultBiometricLoadResult {
  /// Creates a failed load result with [reason].
  const VaultBiometricKeyFailed(this.reason);

  /// Why loading failed.
  final VaultBiometricFailureReason reason;
}

/// Outcome of storing a vault key in the platform biometric keystore (#3595).
sealed class VaultBiometricStoreResult {
  /// Creates a store result.
  const VaultBiometricStoreResult();
}

/// The vault key was sealed in the platform biometric keystore.
final class VaultBiometricStoreOk extends VaultBiometricStoreResult {
  /// Creates a successful store result.
  const VaultBiometricStoreOk();
}

/// Storing the vault key failed or was canceled.
final class VaultBiometricStoreFailed extends VaultBiometricStoreResult {
  /// Creates a failed store result with [reason].
  const VaultBiometricStoreFailed(this.reason);

  /// Why storing failed.
  final VaultBiometricFailureReason reason;
}

/// Platform-split interface for caching the unwrapped vault key behind
/// biometrics on iOS and Android (#3595).
///
/// On iOS this stores a Keychain generic-password item with
/// `kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly` and `.biometryCurrentSet`.
/// On Android this wraps the vault key under an `AndroidKeyStore` AES-256-GCM
/// key bound to `BIOMETRIC_STRONG` and invalidated on biometric enrollment,
/// storing the wrapped file in `noBackupFilesDir`. On web and desktop, the
/// implementation reports biometrics as unavailable.
///
/// Neither the vault key nor its plaintext bytes are ever logged.
abstract interface class VaultBiometricKeystore {
  /// Whether this device has hardware-backed biometrics enrolled and ready.
  Future<bool> isAvailable();

  /// Whether a biometric-protected vault key is stored for [accountKey],
  /// without prompting the user for biometrics.
  Future<bool> hasKey(String accountKey);

  /// Reads the 16-byte non-secret fingerprint stored beside [accountKey]'s
  /// cached key without prompting for biometrics, or null when absent.
  Future<Uint8List?> readFingerprint(String accountKey);

  /// Stores [key] (32 bytes) and [fingerprint] (16 bytes) for [accountKey]
  /// behind a per-use biometric check.
  Future<VaultBiometricStoreResult> storeKey({
    required String accountKey,
    required Uint8List key,
    required Uint8List fingerprint,
    required String promptTitle,
    required String promptSubtitle,
    required String cancelLabel,
  });

  /// Prompts for biometrics and loads the cached 32-byte vault key and
  /// 16-byte fingerprint for [accountKey].
  Future<VaultBiometricLoadResult> loadKey({
    required String accountKey,
    required String promptTitle,
    required String promptSubtitle,
    required String cancelLabel,
  });

  /// Deletes the cached key for [accountKey], if any.
  Future<void> deleteKey(String accountKey);

  /// Deletes every cached vault key on this device.
  Future<void> deleteAllKeys();
}

/// The platform keystore implementation for the current target.
VaultBiometricKeystore get vaultBiometricKeystore =>
    platform.vaultBiometricKeystore;

/// Deterministic opaque account identifier used as the Keychain account name
/// and Android wrapped-key filename (#3706):
/// `acct_<hex(sha256(normalizedHost + "\0" + username))>`.
///
/// Returns null when either [host] or [username] is missing or blank.
String? vaultBiometricAccountKey({
  required String? host,
  required String? username,
}) {
  if (host == null || username == null) return null;
  final trimmedHost = host.trim().toLowerCase();
  final normalizedHost = trimmedHost.replaceAll(RegExp(r'/+$'), '');
  final effectiveHost = normalizedHost.isEmpty ? trimmedHost : normalizedHost;
  if (effectiveHost.isEmpty || username.isEmpty) return null;
  final digest = sha256.convert(utf8.encode('$effectiveHost\u0000$username'));
  return 'acct_$digest';
}

/// Best-effort deletion of the cached biometric vault key for ([host],
/// [username]), used when signing out, deleting an account, or removing a
/// saved Quark (#3595).
Future<void> forgetVaultBiometricKey({
  required String? host,
  required String? username,
  VaultBiometricKeystore? keystore,
}) async {
  final accountKey = vaultBiometricAccountKey(host: host, username: username);
  if (accountKey == null) return;
  try {
    await (keystore ?? vaultBiometricKeystore).deleteKey(accountKey);
  } catch (_) {
    // Best-effort: never block sign-out or host removal on a keystore failure.
  }
}
