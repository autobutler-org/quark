import 'package:quark/services/vault_autofill_quicktype.dart';

/// Web stub for [VaultAutofillQuickTypeStore] (#3599): browsers have no iOS
/// `ASCredentialIdentityStore`.
class _WebVaultAutofillQuickTypeStore implements VaultAutofillQuickTypeStore {
  const _WebVaultAutofillQuickTypeStore();

  @override
  bool get isSupported => false;

  @override
  Future<bool> isExtensionAvailable() async => false;

  @override
  Future<bool> isProviderEnabled() async => false;

  @override
  Future<bool> replaceIdentities(
    List<VaultAutofillQuickTypeIdentity> identities,
  ) async => false;

  @override
  Future<void> removeAllIdentities() async {}
}

/// The web stub instance.
const VaultAutofillQuickTypeStore vaultAutofillQuickTypeStore =
    _WebVaultAutofillQuickTypeStore();
