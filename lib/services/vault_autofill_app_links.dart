import 'package:flutter/foundation.dart' show immutable;
import 'package:quark/models/vault_item.dart';
import 'package:quark/services/vault_autofill_app_links_io.dart'
    if (dart.library.js_interop) 'package:quark/services/vault_autofill_app_links_web.dart'
    as platform;

/// A pending Android app link recorded locally by `AutofillUnlockActivity`
/// when the user confirms "Use this login for `<App>`?" (#3601).
///
/// Contains zero secrets — only the account key, server vault item ID, and
/// verified `(packageName, sha256CertFingerprints, label)`. `VaultController`
/// drains pending links into the encrypted vault item (`PUT /api/v0/vault/items/:id`)
/// the next time the vault is unlocked in the app.
@immutable
class VaultPendingAndroidAppLink {
  /// Builds a pending Android app link.
  const VaultPendingAndroidAppLink({
    required this.accountKey,
    required this.itemId,
    required this.app,
  });

  /// Opaque account key matching `VaultAutofillCache.accountKey`.
  final String accountKey;

  /// Server ID of the vault login entry to link.
  final int itemId;

  /// Verified Android package name, signing certificate digest(s), and label.
  final VaultAndroidApp app;

  /// Parses a method-channel map produced by `VaultAutofillAppLinksChannel`.
  /// Returns null when malformed or lacking a valid SHA-256 fingerprint.
  static VaultPendingAndroidAppLink? fromChannelMap(Map<Object?, Object?> raw) {
    final accountKey = raw['accountKey'];
    final itemId = raw['itemId'];
    final packageName = raw['packageName'];
    final fingerprintsRaw = raw['sha256CertFingerprints'];
    if (accountKey is! String ||
        accountKey.isEmpty ||
        itemId is! int ||
        itemId <= 0 ||
        packageName is! String ||
        packageName.trim().isEmpty ||
        fingerprintsRaw is! List) {
      return null;
    }
    final fingerprints = <String>[];
    for (final fp in fingerprintsRaw) {
      if (fp is! String) continue;
      final formatted = VaultAndroidApp.formatSha256Fingerprint(fp);
      if (formatted != null) {
        fingerprints.add(formatted);
      }
    }
    // Never accept a pending link without a valid signing certificate digest.
    if (fingerprints.isEmpty) return null;
    final label = raw['label'];
    return VaultPendingAndroidAppLink(
      accountKey: accountKey,
      itemId: itemId,
      app: VaultAndroidApp(
        packageName: packageName.trim(),
        sha256CertFingerprints: fingerprints,
        label: label is String ? label.trim() : '',
      ),
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is VaultPendingAndroidAppLink &&
          accountKey == other.accountKey &&
          itemId == other.itemId &&
          app == other.app;

  @override
  int get hashCode => Object.hash(accountKey, itemId, app);
}

/// Platform-split bridge to Android's local pending app-link queue (#3601).
///
/// On Android, reads and clears links that `AutofillUnlockActivity` saved when
/// the user confirmed linking a vault entry to a native app. On iOS, web, and
/// desktop, every operation is a no-op.
abstract interface class VaultAutofillAppLinksStore {
  /// Returns every pending Android app link queued for [accountKey].
  Future<List<VaultPendingAndroidAppLink>> listPending(String accountKey);

  /// Removes a single pending link once it has been saved into the encrypted
  /// vault (or its entry was deleted).
  Future<void> removePending({
    required String accountKey,
    required int itemId,
    required String packageName,
  });

  /// Removes any pending link for [packageName] on [itemId] (or all entries for
  /// [accountKey] when [itemId] is null) so unlinking an app cannot be undone
  /// by an unsynced pending record.
  Future<void> removePendingPackage({
    required String accountKey,
    required String packageName,
    int? itemId,
  });

  /// Clears every pending link belonging to [accountKey], called on sign-out,
  /// account switch, vault reset, or disabling biometric unlock.
  Future<void> clearPendingForAccount(String accountKey);
}

/// The platform pending Android app-links store for the current target.
VaultAutofillAppLinksStore get vaultAutofillAppLinksStore =>
    platform.vaultAutofillAppLinksStore;
