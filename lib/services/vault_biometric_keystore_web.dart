import 'dart:typed_data';

import 'package:quark/services/vault_biometric_keystore.dart';

/// Web stub for [VaultBiometricKeystore] (#3595): biometric vault unlock is
/// unavailable in the browser, leaving web vault behavior unchanged.
class WebVaultBiometricKeystore implements VaultBiometricKeystore {
  /// Creates the web stub.
  const WebVaultBiometricKeystore();

  @override
  Future<bool> isAvailable() async => false;

  @override
  Future<bool> hasKey(String accountKey) async => false;

  @override
  Future<Uint8List?> readFingerprint(String accountKey) async => null;

  @override
  Future<VaultBiometricStoreResult> storeKey({
    required String accountKey,
    required Uint8List key,
    required Uint8List fingerprint,
    required String promptTitle,
    required String promptSubtitle,
    required String cancelLabel,
  }) async =>
      const VaultBiometricStoreFailed(VaultBiometricFailureReason.unavailable);

  @override
  Future<VaultBiometricLoadResult> loadKey({
    required String accountKey,
    required String promptTitle,
    required String promptSubtitle,
    required String cancelLabel,
  }) async =>
      const VaultBiometricKeyFailed(VaultBiometricFailureReason.unavailable);

  @override
  Future<void> deleteKey(String accountKey) async {}

  @override
  Future<void> deleteAllKeys() async {}
}

/// The web stub instance.
const VaultBiometricKeystore vaultBiometricKeystore =
    WebVaultBiometricKeystore();
