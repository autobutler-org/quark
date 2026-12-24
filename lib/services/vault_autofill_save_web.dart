import 'dart:typed_data';

import 'package:quark/services/vault_autofill_cache.dart';
import 'package:quark/services/vault_autofill_cache_web.dart';
import 'package:quark/services/vault_autofill_save.dart';

/// Web stub for [VaultAutofillSaveBridge] (#3602): browsers have no Android
/// `AutofillService` save bridge.
class _WebVaultAutofillSaveBridge implements VaultAutofillSaveBridge {
  const _WebVaultAutofillSaveBridge();

  @override
  void registerHandler({
    required Future<VaultAutofillSaveResult> Function(
      VaultAutofillSaveRequest request,
    )
    onSave,
    required Future<VaultAutofillAccountStatus> Function() onCheckStatus,
  }) {}

  @override
  Future<void> markReady() async {}

  @override
  Future<String?> cacheDirectory({bool create = false}) async => null;

  @override
  Future<Uint8List?> readKeystoreFingerprint(String accountKey) async => null;

  @override
  Future<void> deleteKeystoreKey(String accountKey) async {}

  @override
  void unregisterHandler() {}
}

/// The web stub instance.
const VaultAutofillSaveBridge vaultAutofillSaveBridge =
    _WebVaultAutofillSaveBridge();

/// Web stub cache store.
VaultAutofillCacheStore createVaultAutofillSaveCacheStore(
  VaultAutofillSaveBridge bridge,
) => const WebVaultAutofillCacheStore();
