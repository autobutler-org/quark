import 'package:quark/services/vault_autofill_cache.dart';

/// Web stub for [VaultAutofillCacheStore] (#3596): browsers have no native
/// autofill container to share with, so every operation is a no-op and no
/// `dart:io` library is imported.
class WebVaultAutofillCacheStore implements VaultAutofillCacheStore {
  /// Creates the web stub.
  const WebVaultAutofillCacheStore();

  @override
  Future<void> write(String accountKey, String contents) async {}

  @override
  Future<String?> read(String accountKey) async => null;

  @override
  Future<void> delete(String accountKey) async {}

  @override
  Future<void> clear() async {}
}

/// The web stub instance.
const VaultAutofillCacheStore vaultAutofillCacheStore =
    WebVaultAutofillCacheStore();
