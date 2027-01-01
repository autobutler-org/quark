import 'package:quark/services/vault_integrity.dart';
import 'package:quark/services/vault_integrity_pin_store.dart';

/// In-memory fake [VaultIntegrityPinStore] for controller and page tests.
class FakeVaultIntegrityPinStore implements VaultIntegrityPinStore {
  /// Stored pins keyed by `accountKey`.
  final Map<String, VaultIntegrityPin> pins = {};

  /// Account keys whose stored head pin simulates corruption.
  final Set<String> corruptAccounts = {};

  /// Account keys whose head-pin lookup simulates a keystore/storage read error.
  final Set<String> unreadableAccounts = {};

  /// Whether all [read] calls should return [VaultIntegrityPinStorageError].
  bool failReads = false;

  /// Whether [write] should throw [VaultIntegrityPinStorageException].
  bool failWrites = false;

  /// Number of [write] calls observed.
  int writeCount = 0;

  /// Number of [delete] calls observed.
  int deleteCount = 0;

  @override
  Future<VaultIntegrityPinReadResult> read(String accountKey) async {
    if (failReads || unreadableAccounts.contains(accountKey)) {
      return const VaultIntegrityPinStorageError();
    }
    if (corruptAccounts.contains(accountKey)) {
      return const VaultIntegrityPinCorrupt();
    }
    final pin = pins[accountKey];
    return pin == null
        ? const VaultIntegrityPinAbsent()
        : VaultIntegrityPinPresent(pin);
  }

  @override
  Future<void> write(String accountKey, VaultIntegrityPin pin) async {
    writeCount++;
    if (failWrites) {
      throw const VaultIntegrityPinStorageException(
        'simulated vault head pin write failure',
      );
    }
    corruptAccounts.remove(accountKey);
    pins[accountKey] = pin;
  }

  @override
  Future<void> delete(String accountKey) async {
    deleteCount++;
    corruptAccounts.remove(accountKey);
    pins.remove(accountKey);
  }

  @override
  Future<void> deleteAll() async {
    corruptAccounts.clear();
    pins.clear();
  }
}
