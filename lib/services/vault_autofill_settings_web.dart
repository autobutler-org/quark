import 'package:quark/services/vault_autofill_settings.dart';

/// Web stub for [VaultAutofillSettings] (#3600): browsers do not expose an
/// Android autofill service chooser.
class _WebVaultAutofillSettings implements VaultAutofillSettings {
  const _WebVaultAutofillSettings();

  @override
  Future<bool> isSupported() async => false;

  @override
  Future<bool> isEnabled() async => false;

  @override
  Future<bool> openSettings() async => false;
}

/// The web stub instance.
const VaultAutofillSettings vaultAutofillSettings = _WebVaultAutofillSettings();
