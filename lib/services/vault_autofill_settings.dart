import 'package:quark/services/vault_autofill_settings_io.dart'
    if (dart.library.js_interop) 'package:quark/services/vault_autofill_settings_web.dart'
    as platform;

/// Platform-split interface for Android's password autofill service chooser
/// (#3600).
///
/// On Android API 26+, queries `AutofillManager.isAutofillSupported` and
/// `AutofillManager.hasEnabledAutofillServices` and opens
/// `Settings.ACTION_REQUEST_SET_AUTOFILL_SERVICE` for `org.autobutler.quark`.
/// On API 24–25, iOS, web, and desktop, every method returns `false`.
abstract interface class VaultAutofillSettings {
  /// Whether this device supports selecting Quark as an Android autofill
  /// service (Android API 26+ with autofill support).
  Future<bool> isSupported();

  /// Whether Quark is currently the active Android autofill service on this
  /// device (`AutofillManager.hasEnabledAutofillServices`).
  Future<bool> isEnabled();

  /// Opens the system screen that lets the user choose Quark as their autofill
  /// service (`Settings.ACTION_REQUEST_SET_AUTOFILL_SERVICE`). Returns `true`
  /// when the settings screen was launched.
  Future<bool> openSettings();
}

/// The platform autofill settings bridge for the current target.
VaultAutofillSettings get vaultAutofillSettings =>
    platform.vaultAutofillSettings;
