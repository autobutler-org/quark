import 'package:quark/services/vault_autofill_app_links.dart';

/// Web stub for [VaultAutofillAppLinksStore] (#3601): browsers have no native
/// Android pending app-link queue.
class _WebVaultAutofillAppLinksStore implements VaultAutofillAppLinksStore {
  const _WebVaultAutofillAppLinksStore();

  @override
  Future<List<VaultPendingAndroidAppLink>> listPending(
    String accountKey,
  ) async => const [];

  @override
  Future<void> removePending({
    required String accountKey,
    required int itemId,
    required String packageName,
  }) async {}

  @override
  Future<void> removePendingPackage({
    required String accountKey,
    required String packageName,
    int? itemId,
  }) async {}

  @override
  Future<void> clearPendingForAccount(String accountKey) async {}
}

/// The web stub instance.
const VaultAutofillAppLinksStore vaultAutofillAppLinksStore =
    _WebVaultAutofillAppLinksStore();
