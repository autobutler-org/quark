import 'dart:typed_data';

import 'package:quark/services/vault_biometric_keystore.dart';

/// In-memory [VaultBiometricKeystore] fake for controller and page tests
/// (#3595).
class FakeVaultBiometricKeystore implements VaultBiometricKeystore {
  /// Creates a fake keystore.
  FakeVaultBiometricKeystore({this.available = true});

  /// Whether [isAvailable] reports biometrics as ready.
  bool available;

  /// Stored keys and fingerprints by account key.
  final Map<String, ({Uint8List key, Uint8List fingerprint})> stored = {};

  /// When set, the next [storeKey] fails with this reason.
  VaultBiometricFailureReason? failStoreWith;

  /// When set, the next [loadKey] fails with this reason.
  VaultBiometricFailureReason? failLoadWith;

  /// How many times [loadKey] was called.
  int loadCalls = 0;

  /// Every account key passed to [deleteKey].
  final List<String> deletedKeys = [];

  @override
  Future<bool> isAvailable() async => available;

  @override
  Future<bool> hasKey(String accountKey) async =>
      stored.containsKey(accountKey);

  @override
  Future<Uint8List?> readFingerprint(String accountKey) async {
    final entry = stored[accountKey];
    return entry == null ? null : Uint8List.fromList(entry.fingerprint);
  }

  @override
  Future<VaultBiometricStoreResult> storeKey({
    required String accountKey,
    required Uint8List key,
    required Uint8List fingerprint,
    required String promptTitle,
    required String promptSubtitle,
    required String cancelLabel,
  }) async {
    if (!available) {
      return const VaultBiometricStoreFailed(
        VaultBiometricFailureReason.unavailable,
      );
    }
    if (failStoreWith case final reason?) {
      return VaultBiometricStoreFailed(reason);
    }
    stored[accountKey] = (
      key: Uint8List.fromList(key),
      fingerprint: Uint8List.fromList(fingerprint),
    );
    return const VaultBiometricStoreOk();
  }

  @override
  Future<VaultBiometricLoadResult> loadKey({
    required String accountKey,
    required String promptTitle,
    required String promptSubtitle,
    required String cancelLabel,
  }) async {
    loadCalls++;
    if (failLoadWith case final reason?) {
      if (reason == VaultBiometricFailureReason.invalidated) {
        stored.remove(accountKey);
      }
      return VaultBiometricKeyFailed(reason);
    }
    final entry = stored[accountKey];
    if (entry == null) {
      return const VaultBiometricKeyFailed(
        VaultBiometricFailureReason.unavailable,
      );
    }
    return VaultBiometricKeyLoaded(
      key: Uint8List.fromList(entry.key),
      fingerprint: Uint8List.fromList(entry.fingerprint),
    );
  }

  @override
  Future<void> deleteKey(String accountKey) async {
    deletedKeys.add(accountKey);
    stored.remove(accountKey);
  }

  @override
  Future<void> deleteAllKeys() async {
    stored.clear();
  }
}
