import 'package:flutter/foundation.dart';

/// One saved login as `VaultEntryList` shows it: no secret, only what the
/// row needs.
@immutable
class VaultEntryItem {
  /// Creates a row's data.
  const VaultEntryItem({
    required this.id,
    required this.name,
    this.subtitle = '',
    this.hasPasskey = false,
    this.flagged = false,
  });

  /// Identifies the entry in callbacks and keys.
  final int id;

  /// What the row is titled.
  final String name;

  /// The line under the name, such as the site's host. Empty hides it.
  final String subtitle;

  /// Whether this entry holds a WebAuthn passkey (#3206).
  final bool hasPasskey;

  /// Whether an integrity check flagged this entry as changed or unexpected
  /// (#3617, #3703).
  final bool flagged;
}

/// Read-only display details for a WebAuthn passkey attached to a vault entry
/// (#3206). Never holds the credential's private key.
@immutable
class VaultPasskeyInfo {
  /// Creates passkey metadata for display.
  const VaultPasskeyInfo({
    required this.rpId,
    this.rpName = '',
    this.userName = '',
    this.userDisplayName = '',
    required this.algorithmLabel,
    required this.createdAt,
    this.synced = true,
  });

  /// Relying party identifier (for example `example.com`).
  final String rpId;

  /// Human-readable relying party name, when present.
  final String rpName;

  /// User account name associated with the passkey.
  final String userName;

  /// Display name associated with the passkey.
  final String userDisplayName;

  /// Human-readable COSE algorithm name (for example `ES256`).
  final String algorithmLabel;

  /// Formatted creation date or timestamp shown to the user.
  final String createdAt;

  /// Whether the passkey is backed up and synced across devices.
  final bool synced;
}

/// A folder entries can be filed in, as the vault widgets offer it.
@immutable
class VaultFolderItem {
  /// Creates a folder's data.
  const VaultFolderItem({required this.id, required this.name});

  /// Identifies the folder in callbacks and keys.
  final int id;

  /// What the folder is called.
  final String name;
}

/// Every field of a saved login that the vault's entry widgets show or edit.
/// `VaultEntryForm` hands one back on save.
@immutable
class VaultEntryDraft {
  /// Creates a login's fields; each defaults to empty.
  const VaultEntryDraft({
    this.name = '',
    this.url = '',
    this.username = '',
    this.password = '',
    this.notes = '',
    this.totpSecret = '',
    this.folderId,
    this.passkey,
  });

  /// What the entry is called.
  final String name;

  /// The site, as typed.
  final String url;

  /// The username or email.
  final String username;

  /// The password.
  final String password;

  /// Free text.
  final String notes;

  /// The two-factor seed. Its value is never shown, only whether there is one.
  final String totpSecret;

  /// The folder it is filed in, or null for none.
  final int? folderId;

  /// Read-only passkey details when this entry holds a WebAuthn passkey.
  final VaultPasskeyInfo? passkey;
}

/// What an entry row's menu offers, in the order it lists them.
enum VaultEntryAction {
  /// Copies the entry's password.
  copyPassword,

  /// Copies the entry's username.
  copyUsername,

  /// Opens the entry's form.
  edit,

  /// Deletes the entry, once the caller has asked.
  delete,
}
