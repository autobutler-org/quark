import 'package:quark/services/vault_biometric_keystore.dart';
import 'package:quark/services/vault_integrity.dart';
import 'package:quark/services/vault_integrity_pin_store_io.dart'
    if (dart.library.js_interop) 'package:quark/services/vault_integrity_pin_store_web.dart'
    as platform;

export 'package:quark/utils/error_text.dart'
    show VaultIntegrityPinStorageException;

/// Platform-split storage for each account's 65-byte non-secret vault head pin
/// (#3617, #3703, #6035).
///
/// Keyed by `acct_<hex(sha256(normalizedHost + "\0" + username))>`, identical
/// to [VaultBiometricKeystore]. Unlike the cached biometric vault key, a head
/// pin **must survive sign-out and `401 Unauthorized` session expiry** so a
/// malicious Quark cannot erase rollback memory by revoking the device's
/// session token.
///
/// Pins are deleted only when removing the Quark host (`AppSettings.removeHost`),
/// deleting the account or resetting the Quark (`AuthService`), uninstalling
/// the app, or explicitly starting over on this device.
abstract interface class VaultIntegrityPinStore {
  /// Reads the stored head pin for [accountKey], distinguishing an absent pin
  /// from corrupt data or platform storage errors (#6035).
  Future<VaultIntegrityPinReadResult> read(String accountKey);

  /// Persists [pin] for [accountKey] without prompting for biometrics.
  ///
  /// Throws [VaultIntegrityPinStorageException] if secure storage fails to
  /// persist the pin (#6035).
  Future<void> write(String accountKey, VaultIntegrityPin pin);

  /// Deletes the stored head pin for [accountKey], if present.
  Future<void> delete(String accountKey);

  /// Deletes every stored head pin on this device.
  Future<void> deleteAll();
}

/// The platform vault head-pin store for the current target.
VaultIntegrityPinStore get vaultIntegrityPinStore =>
    platform.vaultIntegrityPinStore;

/// Best-effort deletion of the vault head pin for ([host], [username]), used
/// when removing a saved Quark host or deleting the account — never on
/// sign-out or `401 Unauthorized` (#3617, #3703).
Future<void> forgetVaultIntegrityPin({
  required String? host,
  required String? username,
  VaultIntegrityPinStore? store,
}) async {
  final accountKey = vaultBiometricAccountKey(host: host, username: username);
  if (accountKey == null) return;
  try {
    await (store ?? vaultIntegrityPinStore).delete(accountKey);
  } catch (_) {
    // Best-effort: never block host removal or account deletion on a keystore
    // error.
  }
}
