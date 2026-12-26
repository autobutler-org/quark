import 'dart:typed_data';

import 'package:flutter/foundation.dart' show immutable;
import 'package:quark/models/vault_item.dart';
import 'package:quark/services/account_crypto.dart';
import 'package:quark/services/vault_autofill_cache.dart';
import 'package:quark/services/vault_autofill_save_io.dart'
    if (dart.library.js_interop) 'package:quark/services/vault_autofill_save_web.dart'
    as platform;

/// How the user unlocked the vault before saving a new login from Android
/// autofill (#3602).
enum VaultAutofillSaveAuthMode {
  /// Strong hardware-backed biometric unlock via Android Keystore
  /// `CryptoObject`.
  biometric,

  /// Quark login password verified against the account's stored vault wrap.
  password,
}

/// Machine-readable error codes returned to `AutofillSaveActivity` (#3602).
enum VaultAutofillSaveErrorCode {
  /// Signed out or session expired.
  signedOut('signed_out'),

  /// The signed-in account has not set up a vault yet.
  noVault('no_vault'),

  /// The entered Quark password did not open the vault.
  wrongPassword('wrong_password'),

  /// The cached biometric key no longer matches the account's current vault.
  biometricStale('biometric_stale'),

  /// The vault was restored onto new hardware and must be unlocked in Quark
  /// first so it can be re-wrapped under the current sign-in password.
  restoredVault('restored_vault'),

  /// The Quark server could not be reached over the network.
  offline('offline'),

  /// Any other save failure.
  failed('failed');

  const VaultAutofillSaveErrorCode(this.wireCode);

  /// Stable string sent over the `org.autobutler/vault_autofill_save` channel.
  final String wireCode;
}

/// Lightweight vault status reported to `AutofillSaveActivity` when Quark's
/// foreground engine is already running (#3602).
enum VaultAutofillAccountStatus {
  /// Signed in and has a vault (ready to unlock and save).
  ready('ready'),

  /// Signed out or no active Quark host configured.
  signedOut('signed_out'),

  /// Signed in, but the account has not set up a vault yet.
  noVault('no_vault');

  const VaultAutofillAccountStatus(this.wireValue);

  /// Wire string sent back to `VaultAutofillSaveBridge.kt`.
  final String wireValue;
}

/// One confirmed save request bridged from Android's `AutofillSaveActivity`
/// into Dart's vault service (#3602).
///
/// Always call [wipe] in a `finally` block once the request has been processed
/// so any unwrapped biometric vault key bytes are zeroed promptly. [toString]
/// redacts all sensitive fields.
class VaultAutofillSaveRequest {
  /// Builds a save request.
  VaultAutofillSaveRequest({
    required this.name,
    required this.url,
    required this.username,
    required this.password,
    required this.authMode,
    this.androidApp,
    this.accountKey,
    this.vaultKey,
    this.accountPassword,
  });

  /// Display name for the new vault entry (verified domain or native app name).
  final String name;

  /// Website URL (`https://<domain>`) for browser saves, or empty for native
  /// app saves linked via [androidApp].
  final String url;

  /// Submitted username or email (may be empty for password-only forms).
  final String username;

  /// Submitted password to encrypt inside the new vault entry.
  final String password;

  /// Verified native Android app association (package name + SHA-256 signing
  /// certificate fingerprint + label) for native app saves (#3601, #3602).
  final VaultAndroidApp? androidApp;

  /// Which unlock proof accompanied this save.
  final VaultAutofillSaveAuthMode authMode;

  /// Opaque `acct_<64 hex>` identifier for [VaultAutofillSaveAuthMode.biometric].
  final String? accountKey;

  /// Unwrapped 32-byte vault key for [VaultAutofillSaveAuthMode.biometric].
  final Uint8List? vaultKey;

  /// Quark login password for [VaultAutofillSaveAuthMode.password].
  final String? accountPassword;

  /// Parses a method-channel argument map produced by
  /// `VaultAutofillSaveBridge.kt`, returning null when malformed or missing
  /// required authentication material.
  static VaultAutofillSaveRequest? fromChannelMap(Map<Object?, Object?> raw) {
    final name = (raw['name'] as String?)?.trim() ?? '';
    final url = (raw['url'] as String?)?.trim() ?? '';
    final username = (raw['username'] as String?)?.trim() ?? '';
    final password = raw['password'];
    final authModeRaw = raw['authMode'];
    if (name.isEmpty ||
        password is! String ||
        password.trim().isEmpty ||
        authModeRaw is! String) {
      return null;
    }

    VaultAndroidApp? androidApp;
    final rawApp = raw['androidApp'];
    if (rawApp != null) {
      if (rawApp is! Map) return null;
      final pkg = (rawApp['packageName'] as String?)?.trim() ?? '';
      final rawFps = rawApp['sha256CertFingerprints'];
      final label = (rawApp['label'] as String?)?.trim() ?? '';
      if (pkg.isEmpty || rawFps is! List) return null;
      final fps = <String>[];
      for (final entry in rawFps) {
        if (entry is! String) continue;
        final formatted = VaultAndroidApp.formatSha256Fingerprint(entry);
        if (formatted != null) fps.add(formatted);
      }
      // Never accept an Android app link without a verified SHA-256 digest.
      if (fps.isEmpty) return null;
      androidApp = VaultAndroidApp(
        packageName: pkg,
        sha256CertFingerprints: fps,
        label: label,
      );
    }

    switch (authModeRaw) {
      case 'biometric':
        final accountKey = raw['accountKey'];
        final vaultKey = raw['vaultKey'];
        if (accountKey is! String ||
            !VaultAutofillCache.isValidAccountKey(accountKey) ||
            vaultKey is! Uint8List ||
            vaultKey.length != 32) {
          if (vaultKey is Uint8List) {
            vaultKey.fillRange(0, vaultKey.length, 0);
          }
          return null;
        }
        return VaultAutofillSaveRequest(
          name: name,
          url: url,
          username: username,
          password: password,
          androidApp: androidApp,
          authMode: VaultAutofillSaveAuthMode.biometric,
          accountKey: accountKey,
          vaultKey: vaultKey,
        );
      case 'password':
        final accountPassword = raw['accountPassword'];
        if (accountPassword is! String || accountPassword.isEmpty) {
          return null;
        }
        return VaultAutofillSaveRequest(
          name: name,
          url: url,
          username: username,
          password: password,
          androidApp: androidApp,
          authMode: VaultAutofillSaveAuthMode.password,
          accountPassword: accountPassword,
        );
      default:
        return null;
    }
  }

  /// Builds the Plaintext Layout 1 [VaultItemData] matching `VaultItemData.toJson`
  /// so the app's vault page and browser extension open it identically.
  VaultItemData toVaultItemData() => VaultItemData(
    kind: VaultItemKind.entry,
    name: name,
    url: url,
    username: username,
    password: password,
    androidApps: androidApp == null ? const [] : [androidApp!],
  );

  /// Overwrites any raw vault key bytes held by this request with zero.
  void wipe() {
    final key = vaultKey;
    if (key != null) {
      key.fillRange(0, key.length, 0);
    }
  }

  @override
  String toString() =>
      'VaultAutofillSaveRequest(authMode=${authMode.name}, '
      'hasAndroidApp=${androidApp != null}, redacted)';
}

/// Outcome returned from Dart back to `AutofillSaveActivity` (#3602).
@immutable
sealed class VaultAutofillSaveResult {
  /// Creates a save outcome.
  const VaultAutofillSaveResult();

  /// Encodes this result for the `org.autobutler/vault_autofill_save` channel.
  Map<String, Object?> toChannelMap();
}

/// The new login was encrypted and uploaded via `POST /api/v1/vault/items`.
@immutable
final class VaultAutofillSaveSuccess extends VaultAutofillSaveResult {
  /// Creates a success result with the created server [itemId].
  const VaultAutofillSaveSuccess(this.itemId);

  /// Server-assigned ID of the new vault item.
  final int itemId;

  @override
  Map<String, Object?> toChannelMap() => {'ok': true, 'itemId': itemId};
}

/// The save did not complete; [message] is plain-language copy from `Errors`.
@immutable
final class VaultAutofillSaveFailure extends VaultAutofillSaveResult {
  /// Creates a failure result with [code] and user-facing [message].
  const VaultAutofillSaveFailure(this.code, this.message);

  /// Machine-readable reason code.
  final VaultAutofillSaveErrorCode code;

  /// Plain-language copy safe to show in `AutofillSaveActivity`.
  final String message;

  @override
  Map<String, Object?> toChannelMap() => {
    'ok': false,
    'code': code.wireCode,
    'message': message,
  };
}

/// Platform-split bridge for Android autofill "save a new login" (#3602).
///
/// On Android, connects to `VaultAutofillSaveBridge.kt` over
/// `org.autobutler/vault_autofill_save`. Off Android, every method is a no-op.
abstract interface class VaultAutofillSaveBridge {
  /// Registers handlers for incoming `saveLogin` and `checkStatus` calls from
  /// Android's `AutofillSaveActivity`.
  void registerHandler({
    required Future<VaultAutofillSaveResult> Function(
      VaultAutofillSaveRequest request,
    )
    onSave,
    required Future<VaultAutofillAccountStatus> Function() onCheckStatus,
  });

  /// Announces to Android that this Dart engine is ready to receive bridged
  /// save requests.
  Future<void> markReady();

  /// Resolves the shared autofill ciphertext cache directory via the save
  /// channel (works in headless background engines with no `Activity`).
  Future<String?> cacheDirectory({bool create = false});

  /// Reads the 16-byte non-secret biometric key fingerprint for [accountKey]
  /// without prompting for biometrics (works in headless background engines).
  Future<Uint8List?> readKeystoreFingerprint(String accountKey);

  /// Deletes a stale wrapped biometric key and its cache snapshot for
  /// [accountKey] (works in headless background engines).
  Future<void> deleteKeystoreKey(String accountKey);

  /// Removes any registered method-call handler.
  void unregisterHandler();

  /// Expected byte length of a biometric vault key fingerprint.
  static const int fingerprintBytes = AccountCrypto.vaultKeyFingerprintBytes;
}

/// The platform autofill save bridge for the current target.
VaultAutofillSaveBridge get vaultAutofillSaveBridge =>
    platform.vaultAutofillSaveBridge;

/// Builds a [VaultAutofillCacheStore] backed by [bridge]'s context-safe
/// directory lookup so headless Android save runs can update the shared cache
/// without an `Activity` (#3602).
VaultAutofillCacheStore createVaultAutofillSaveCacheStore(
  VaultAutofillSaveBridge bridge,
) => platform.createVaultAutofillSaveCacheStore(bridge);
