import 'package:quark/services/vault_integrity.dart';
import 'package:quark/services/vault_integrity_pin_store.dart';

/// In-memory fake [VaultIntegrityPinStore] for controller and page tests.
class FakeVaultIntegrityPinStore implements VaultIntegrityPinStore {
  /// Stored pins keyed by `accountKey`.
  final Map<String, VaultIntegrityPin> pins = {};

  /// Number of [write] calls observed.
  int writeCount = 0;

  /// Number of [delete] calls observed.
  int deleteCount = 0;

  @override
  Future<VaultIntegrityPin?> read(String accountKey) async => pins[accountKey];

  @override
  Future<void> write(String accountKey, VaultIntegrityPin pin) async {
    writeCount++;
    pins[accountKey] = pin;
  }

  @override
  Future<void> delete(String accountKey) async {
    deleteCount++;
    pins.remove(accountKey);
  }

  @override
  Future<void> deleteAll() async {
    pins.clear();
  }
}
