import 'package:flutter/foundation.dart' show immutable;
import 'package:quark/models/vault_item.dart';
import 'package:quark/services/vault_autofill_cache.dart';
import 'package:quark/services/vault_autofill_quicktype_io.dart'
    if (dart.library.js_interop) 'package:quark/services/vault_autofill_quicktype_web.dart'
    as platform;
import 'package:shared_preferences/shared_preferences.dart';

/// SharedPreferences key for the per-device QuickType opt-in (#3599).
/// Absent means off.
const String vaultAutofillQuickTypePrefKey = 'vault_autofill_quicktype_enabled';

/// One password-free login identity published to iOS's
/// `ASCredentialIdentityStore` for QuickType suggestions (#3599).
///
/// Holds only the normalized site [domain] (never a full URL, path, query, or
/// user credentials), the [username], and the opaque [recordIdentifier] formatted as
/// `<accountKey>:<itemId>` so `ios/CredentialProvider/` can look up the item
/// after biometric unlock. Never holds a password, note, TOTP seed, custom
/// field, or passkey secret.
@immutable
class VaultAutofillQuickTypeIdentity {
  /// Builds an identity from password-free metadata.
  const VaultAutofillQuickTypeIdentity({
    required this.domain,
    required this.username,
    required this.recordIdentifier,
  });

  /// Lowercased host/domain of the login's site (for example `example.com`).
  final String domain;

  /// Username or email shown in the QuickType suggestion bar.
  final String username;

  /// Opaque identifier `<accountKey>:<itemId>` matching
  /// `CredentialIdentityRecord` in `ios/CredentialProvider/`.
  final String recordIdentifier;

  /// Formats `<accountKey>:<itemId>`, or returns null if [accountKey] is
  /// malformed or [itemId] is not positive.
  static String? formatRecordIdentifier({
    required String accountKey,
    required int itemId,
  }) {
    if (!VaultAutofillCache.isValidAccountKey(accountKey) || itemId <= 0) {
      return null;
    }
    return '$accountKey:$itemId';
  }

  /// Extracts password-free QuickType identities from unlocked vault [items]
  /// for [accountKey].
  ///
  /// Only login entries (`VaultItemKind.entry`) with a positive item ID, a
  /// non-empty normalized URL host, a non-blank username, and a match mode
  /// other than [VaultMatchMode.never] are included. Sorted deterministically
  /// by item ID so unchanged vaults do not churn the OS store.
  static List<VaultAutofillQuickTypeIdentity> fromVaultEntries({
    required String accountKey,
    required Iterable<VaultItem> items,
  }) {
    if (!VaultAutofillCache.isValidAccountKey(accountKey)) {
      return const [];
    }
    final sorted = [
      for (final item in items)
        if (item.id > 0 &&
            item.data.kind == VaultItemKind.entry &&
            item.data.matchMode != VaultMatchMode.never &&
            item.data.urlHost.isNotEmpty &&
            item.data.username.trim().isNotEmpty)
          item,
    ]..sort((a, b) => a.id.compareTo(b.id));

    return [
      for (final item in sorted)
        VaultAutofillQuickTypeIdentity(
          domain: item.data.urlHost,
          username: item.data.username,
          recordIdentifier: '$accountKey:${item.id}',
        ),
    ];
  }

  /// Wire payload sent over the platform channel: strictly `domain`,
  /// `username`, and `recordIdentifier`, never any secret field.
  Map<String, String> toChannelMap() => {
    'domain': domain,
    'username': username,
    'recordIdentifier': recordIdentifier,
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is VaultAutofillQuickTypeIdentity &&
          domain == other.domain &&
          username == other.username &&
          recordIdentifier == other.recordIdentifier;

  @override
  int get hashCode => Object.hash(domain, username, recordIdentifier);

  /// Omits [domain] and [username] so accidental debug prints never leak
  /// sites or usernames into logs.
  @override
  String toString() => 'VaultAutofillQuickTypeIdentity($recordIdentifier)';
}

/// Platform-split bridge to iOS's `ASCredentialIdentityStore` (#3599).
///
/// On iOS, calls `ios/Runner/VaultAutofillQuickTypeChannel.swift` over the
/// `org.autobutler/vault_autofill_quicktype` MethodChannel. On Android, web,
/// and desktop, [isSupported] is `false` and every operation is a no-op.
abstract interface class VaultAutofillQuickTypeStore {
  /// Whether this device can host an iOS `ASCredentialIdentityStore`.
  bool get isSupported;

  /// Whether the native QuickType channel is registered and
  /// `PlugIns/CredentialProvider.appex` is bundled in this build (#6029).
  Future<bool> isExtensionAvailable();

  /// Whether Quark is currently enabled as an AutoFill provider in iOS
  /// Settings (`ASCredentialIdentityStore.shared.getState`).
  Future<bool> isProviderEnabled();

  /// Replaces every Quark identity in `ASCredentialIdentityStore` with
  /// [identities] when Quark is the enabled AutoFill provider.
  ///
  /// Returns `true` when the store accepted the replacement, or `false` when
  /// Quark is not enabled as an AutoFill provider (or on unsupported
  /// platforms). Throws when the OS store fails.
  Future<bool> replaceIdentities(
    List<VaultAutofillQuickTypeIdentity> identities,
  );

  /// Removes every Quark identity from `ASCredentialIdentityStore`, regardless
  /// of provider state. Throws when the OS store fails.
  Future<void> removeAllIdentities();
}

/// The platform QuickType identity store for the current target.
VaultAutofillQuickTypeStore get vaultAutofillQuickTypeStore =>
    platform.vaultAutofillQuickTypeStore;

/// Best-effort cleanup of iOS QuickType identities and the local opt-in
/// preference on sign-out, account deletion, or host removal (#3599), even if
/// `VaultAutofillQuickTypeController` has not started yet.
Future<void> forgetVaultAutofillQuickType({
  VaultAutofillQuickTypeStore? store,
  Future<void> Function()? clearOptIn,
}) async {
  final target = store ?? vaultAutofillQuickTypeStore;
  if (!target.isSupported) return;
  try {
    await target.removeAllIdentities();
  } catch (_) {
    // Best-effort: never block sign-out or host removal on a store error.
  }
  try {
    if (clearOptIn != null) {
      await clearOptIn();
    } else {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(vaultAutofillQuickTypePrefKey);
    }
  } catch (_) {
    // Best-effort cleanup.
  }
}
