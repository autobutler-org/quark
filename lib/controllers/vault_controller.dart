// cspell:ignore rewrap
import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:quark/models/account_keys.dart';
import 'package:quark/models/vault_item.dart';
import 'package:quark/models/vault_key.dart';
import 'package:quark/services/account_crypto.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/auth_service.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/services/vault_autofill_app_links.dart';
import 'package:quark/services/vault_autofill_cache.dart';
import 'package:quark/services/vault_biometric_keystore.dart';
import 'package:quark/services/vault_integrity.dart';
import 'package:quark/services/vault_integrity_pin_store.dart';
import 'package:quark/services/vault_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/session_cookie.dart';
import 'package:quark/utils/session_key_cache.dart';
import 'package:quark/utils/vault_export.dart';
import 'package:quark/utils/vault_import.dart';
import 'package:quark/utils/vault_import_summary.dart';
import 'package:quark/utils/vault_password_generator.dart';
import 'package:quark_widgets/quark_widgets.dart'
    show VaultEntryDraft, VaultEntryItem, VaultFolderItem, VaultPasskeyInfo;
import 'package:sodium/sodium_sumo.dart' show SecureKey;

/// Where the vault page stands.
enum VaultStatus {
  /// The first look at the account's vault key has not answered yet.
  loading,

  /// The account has no vault: offer to set one up.
  noVault,

  /// The account has a vault and this app has not opened it.
  locked,

  /// The vault key is open and the items are decrypted in memory.
  unlocked,

  /// The last load failed; [VaultController.error] says why.
  error,
}

/// The signed-in account's vault, decrypted on the client (#3461).
///
/// The Quark stores the vault key only wrapped ([WrappedVaultKey]) and each
/// item only as ciphertext. [setUp] makes a random vault key, wraps it under
/// the `vaultWrapKey` the login password derives over the account's auth
/// salt ([AccountCrypto.deriveAuthKeys]) and stores it, wrapped under the
/// recovery phrase too when the user typed it at setup; otherwise the
/// account's next recovery phrase rotation adds that wrap. [unlock]
/// re-derives that key from the login password: there is no separate vault
/// password. A vault restored onto new hardware has a password wrap whose
/// salt is not this account's auth salt. It opens with the password it was
/// backed up with, and [unlock] then wraps it again under the password the
/// account signs in with now and stores that wrap. A `vault_changed` reload
/// that brings back a matching salt clears that case, because [load]
/// refreshes both. Every item is encrypted and decrypted here
/// ([AccountCrypto.encryptVaultItem]), and search, folder filtering and URL
/// matching run over the decrypted items in memory.
///
/// [lock] disposes the key and drops every decrypted item, as does a sign-out
/// or the vault being deleted from another session (#6119). While signed in,
/// the unwrapped vault key is persisted in the platform's session key cache
/// (`signInStorage` on native, WebCrypto-wrapped IndexedDB on web) so new tabs
/// and restarts stay unlocked without extra password prompts. A
/// `vault_changed` or `resync` event reads the vault again.
///
/// Every collaborator is a parameter with a real default; tests pass fakes.
class VaultController extends ChangeNotifier {
  /// Builds a controller. [session] and [host] are followed so a sign-out or a
  /// switch of Quark locks or switches the vault.
  VaultController({
    Future<AccountCrypto> Function()? loadCrypto,
    Future<WrappedVaultKey?> Function()? fetchKey,
    Future<WrappedVaultKey?> Function({String? sessionToken})?
    fetchKeyForSession,
    Future<void> Function(
      WrappedVaultKey key,
      String authKey, {
      String? recoveryKey,
    })?
    putKey,
    Future<void> Function(
      WrappedVaultKey key,
      String authKey, {
      String? recoveryKey,
      String? sessionToken,
    })?
    putKeyForSession,
    Future<void> Function(String authKey)? deleteVault,
    Future<void> Function(WrappedVaultKey key, String authKey)? replaceVaultKey,
    Future<List<VaultCiphertext>> Function()? listItems,
    Future<VaultCiphertext> Function(VaultCiphertext item)? createItem,
    Future<VaultCiphertext> Function(
      int id,
      VaultCiphertext item, {
      String? ifMatch,
    })?
    updateItem,
    Future<void> Function(int id)? deleteItem,
    Future<VaultIntegrityState?> Function()? fetchState,
    Future<int> Function(VaultIntegrityCommit commit)? commit,
    VaultIntegrityPinStore? integrityPinStore,
    DateTime Function()? now,
    bool useAtomicCommits = true,
    Future<Uint8List> Function()? authSalt,
    VaultBiometricKeystore? biometricKeystore,
    VaultAutofillCacheStore? autofillCacheStore,
    VaultAutofillAppLinksStore? autofillAppLinksStore,
    Future<String?> Function(String key)? readCache,
    Future<void> Function(String key, String value)? writeCache,
    Future<void> Function(String key)? deleteCache,
    String? Function()? activeHost,
    String? Function()? activeUsername,
    bool persist = true,
    String? Function()? accountKey,
    bool Function()? isSignedIn,
    Stream<FileEvent>? events,
    Listenable? session,
    Listenable? host,
    this.kdfParams = KdfParams.standard,
  }) : _loadCrypto = loadCrypto ?? AccountCrypto.load,
       _fetchKey =
           fetchKeyForSession ??
           (fetchKey != null
               ? ({String? sessionToken}) => fetchKey()
               : VaultService.fetchKey),
       _putKey =
           putKeyForSession ??
           (putKey != null
               ? (
                   WrappedVaultKey key,
                   String authKey, {
                   String? recoveryKey,
                   String? sessionToken,
                 }) => putKey(key, authKey, recoveryKey: recoveryKey)
               : VaultService.putKey),
       _deleteVault = deleteVault ?? VaultService.deleteVault,
       _replaceVaultKey = replaceVaultKey ?? AuthService.replaceVaultKeyWrap,
       _listItems = listItems ?? VaultService.listItems,
       _createItem = createItem ?? VaultService.createItem,
       _updateItem = updateItem ?? VaultService.updateItem,
       _deleteItem = deleteItem ?? VaultService.deleteItem,
       _fetchState = fetchState ?? VaultService.fetchState,
       _commit = commit ?? VaultService.commit,
       _integrityPinStore = integrityPinStore ?? vaultIntegrityPinStore,
       _now = now ?? DateTime.now,
       _useAtomicCommits = useAtomicCommits,
       _authSalt = authSalt ?? _accountAuthSalt,
       _biometricKeystore = biometricKeystore ?? vaultBiometricKeystore,
       _autofillCacheStore = autofillCacheStore ?? vaultAutofillCacheStore,
       _autofillAppLinksStore =
           autofillAppLinksStore ?? vaultAutofillAppLinksStore,
       _readCache = readCache ?? readSessionKeyCache,
       _writeCache = writeCache ?? writeSessionKeyCache,
       _deleteCache = deleteCache ?? deleteSessionKeyCache,
       _activeHost = activeHost ?? (() => AppSettings.instance.activeHost),
       _activeUsername =
           activeUsername ?? (() => AppSettings.instance.username),
       _persist = persist,
       _accountKey = accountKey ?? _currentAccountKey,
       _isSignedIn =
           isSignedIn ??
           (session is ValueListenable<String?>
               ? () => session.value != null
               : () => AppSettings.instance.sessionToken != null),
       _eventStream = events,
       _session = session,
       _host = host {
    _session?.addListener(_onSessionChanged);
    _host?.addListener(_onSessionChanged);
  }

  /// The app's controller: the vault stays open for the signed-in session.
  static final VaultController instance = VaultController(
    session: AppSettings.instance.sessionTokenNotifier,
    host: AppSettings.instance.activeHostNotifier,
  );

  final Future<AccountCrypto> Function() _loadCrypto;
  final Future<WrappedVaultKey?> Function({String? sessionToken}) _fetchKey;
  final Future<void> Function(
    WrappedVaultKey key,
    String authKey, {
    String? recoveryKey,
    String? sessionToken,
  })
  _putKey;
  final Future<void> Function(String authKey) _deleteVault;

  /// `PUT /auth/password` with the sign-in auth key as both passwords and a
  /// vault key wrapped again under that password. Not [VaultService.putKey],
  /// which refuses a key that already exists.
  final Future<void> Function(WrappedVaultKey key, String authKey)
  _replaceVaultKey;
  final Future<List<VaultCiphertext>> Function() _listItems;
  final Future<VaultCiphertext> Function(VaultCiphertext item) _createItem;
  final Future<VaultCiphertext> Function(
    int id,
    VaultCiphertext item, {
    String? ifMatch,
  })
  _updateItem;
  final Future<void> Function(int id) _deleteItem;
  final Future<VaultIntegrityState?> Function() _fetchState;
  final Future<int> Function(VaultIntegrityCommit commit) _commit;
  final VaultIntegrityPinStore _integrityPinStore;
  final DateTime Function() _now;
  final bool _useAtomicCommits;
  final Future<Uint8List> Function() _authSalt;
  final VaultBiometricKeystore _biometricKeystore;
  final VaultAutofillCacheStore _autofillCacheStore;
  final VaultAutofillAppLinksStore _autofillAppLinksStore;
  final Future<String?> Function(String key) _readCache;
  final Future<void> Function(String key, String value) _writeCache;
  final Future<void> Function(String key) _deleteCache;
  final String? Function() _activeHost;
  final String? Function() _activeUsername;
  final bool _persist;
  final String? Function() _accountKey;
  final bool Function() _isSignedIn;
  final Stream<FileEvent>? _eventStream;
  final Listenable? _session;
  final Listenable? _host;

  /// The Argon2id cost a new vault key's wrap is derived with.
  final KdfParams kdfParams;

  AccountCrypto? _crypto;
  StreamSubscription<FileEvent>? _events;
  bool _checked = false;
  WrappedVaultKey? _stored;

  /// A copy of the account's auth salt from the last [load] or [setUp].
  Uint8List? _accountSalt;
  SecureKey? _key;
  String? _keyHost;
  String? _keySessionToken;
  bool _keyPendingSignIn = false;
  bool _keyFromCache = false;
  bool _unopenableWithLoginPassword = false;
  List<VaultItem> _items = const [];
  Object? _error;
  bool _busy = false;
  Object? _formError;
  String _query = '';
  int? _folderId;
  String? _lastAccountKey;
  bool _biometricAvailable = false;
  bool _biometricEnabled = false;
  bool _biometricBusy = false;
  bool _biometricOfferDismissed = false;
  Object? _biometricNotice;
  bool _shouldAutoPromptBiometric = false;
  int _autofillRevision = 0;
  VaultIntegrityAlert? _integrityAlert;
  bool _integrityBusy = false;
  int _unopenableCount = 0;
  int _manifestCounter = 0;
  Map<int, VaultCiphertext> _rawItemsById = const {};

  static const int _maxCommitRetries = 3;
  static const int _maxBatchCommitOps = 250;

  /// Monotonic counter incremented when the vault's stored items or biometric
  /// key state changes, so `VaultAutofillController` refreshes or wipes its
  /// ciphertext cache without reacting to UI-only filter edits (#3596).
  int get autofillRevision => _autofillRevision;

  /// Active vault integrity warning (rollback, tampering, same-version fork,
  /// or vault replacement), or null when the vault verified cleanly (#3617,
  /// #3703).
  VaultIntegrityAlert? get integrityAlert => _integrityAlert;

  /// Whether saving changes and native autofill refresh are currently paused
  /// while [integrityAlert] awaits explicit user confirmation (#3617, #3703).
  bool get writesPaused => _integrityAlert != null;

  /// Whether [acceptIntegrityAlert] is currently committing or updating the
  /// device's local head pin.
  bool get isIntegrityBusy => _integrityBusy;

  /// Number of stored vault items that could not be decrypted or use a newer
  /// layout on the last load (#3703).
  int get unopenableCount => _unopenableCount;

  /// Current verified (or observed) manifest counter on the Quark.
  int get manifestCounter => _manifestCounter;

  /// Verifies the keyed BLAKE2b-256 MAC of [manifestBytes] when this controller
  /// currently holds the open vault key in memory (#5486). Returns `true` when
  /// locked (in which case `VaultAutofillController` verifies unkeyed structure,
  /// item digests, and head pin, and native autofill verifies the keyed MAC
  /// under the biometric vault key before decrypting any credential).
  bool verifyManifestMacIfUnlocked(Uint8List manifestBytes) {
    final key = _key;
    final crypto = _crypto;
    if (key == null || crypto == null) return true;
    return VaultIntegrityCodec.parseAndVerify(
          hasher: AccountCryptoVaultIntegrityHasher(crypto, key),
          bytes: manifestBytes,
        ) !=
        null;
  }

  /// Entry IDs flagged by [integrityAlert] as changed, swapped, or unexpected.
  Set<int> get affectedEntryIds => _integrityAlert?.affectedItemIds ?? const {};

  /// Where the vault stands.
  VaultStatus get status {
    if (_error != null) return VaultStatus.error;
    if (!_checked) return VaultStatus.loading;
    if (_stored == null) return VaultStatus.noVault;
    return _key == null ? VaultStatus.locked : VaultStatus.unlocked;
  }

  /// Why the last [load] failed, for `Errors.message`; null otherwise.
  Object? get error => _error;

  /// Whether [setUp] or [unlock] is running.
  bool get isBusy => _busy;

  /// Why the last [setUp] or [unlock] failed, for `Errors.message`.
  Object? get formError => _formError;

  /// Whether this device supports biometric vault unlock for the current
  /// account (#3595). Always false on web and desktop.
  bool get biometricAvailable => _biometricAvailable;

  /// Whether this account currently has a biometric-protected vault key
  /// cached on this device (#3595).
  bool get biometricEnabled => _biometricEnabled;

  /// Whether turning biometric unlock on or off is currently running.
  bool get isBiometricBusy => _biometricBusy;

  /// Whether the locked vault can open with biometrics on this device. A
  /// restored vault still requires its backup and sign-in passwords first.
  bool get canUnlockWithBiometrics =>
      status == VaultStatus.locked &&
      _biometricEnabled &&
      !opensWithBackupPassword;

  /// Whether the unlocked vault should offer to turn on biometric unlock for
  /// this device.
  bool get shouldOfferBiometricUnlock =>
      status == VaultStatus.unlocked &&
      _biometricAvailable &&
      !_biometricEnabled &&
      !_biometricOfferDismissed;

  /// Whether the page should prompt for biometrics automatically once on
  /// entering a locked vault. False after a manual or idle lock, or once an
  /// attempt has started.
  bool get shouldAutoPromptBiometric =>
      canUnlockWithBiometrics && _shouldAutoPromptBiometric;

  /// Calm inline feedback for a failed biometric check or enable attempt,
  /// rendered through `Errors.message`. Null when none.
  Object? get biometricNotice => _biometricNotice;

  /// Whether the stored vault key could not be opened by the current login
  /// password — such as a vault left behind after an account recovery without
  /// a recovery-phrase wrap (JN-VT-021, #3530, #6119).
  bool get unopenableWithLoginPassword =>
      _stored != null &&
      !opensWithBackupPassword &&
      _unopenableWithLoginPassword;

  /// Whether this session lacks a cached vault key for an account whose vault
  /// should open (or be provisioned) with the current login password (#6119).
  bool get needsSessionReauth =>
      (status == VaultStatus.noVault || status == VaultStatus.locked) &&
      !opensWithBackupPassword &&
      !unopenableWithLoginPassword;

  /// Records that the stored vault key could not be opened by the current
  /// login password (#6119).
  void markUnopenableWithLoginPassword() {
    if (_unopenableWithLoginPassword) return;
    _unopenableWithLoginPassword = true;
    notifyListeners();
  }

  /// Records that the stored vault key now carries a recovery-phrase wrap
  /// (#3530).
  void markPhraseWrapped(WrappedVaultKey? updated) {
    if (updated != null) {
      _stored = updated;
      notifyListeners();
    }
  }

  /// Restores any cached session vault key on app startup (#6119).
  Future<void> start() => _restoreFromCache();

  /// Whether the stored vault key has no recovery-phrase wrap (#3530).
  bool get missingPhraseWrap => _stored != null && _stored!.byPhrase == null;

  /// Whether the vault is open and missing a recovery-phrase wrap (#3530),
  /// so the page should offer to add one before a recovery leaves it behind.
  bool get needsRecoveryPhraseWrap =>
      status == VaultStatus.unlocked && missingPhraseWrap;

  /// Whether this vault was restored onto new hardware. False when there is
  /// no stored key, or when its password wrap's salt matches the account's
  /// auth salt: the login password opens it. True when the salts differ, so
  /// it opens with the password it was backed up with.
  bool get opensWithBackupPassword {
    final stored = _stored;
    final salt = _accountSalt;
    if (stored == null || salt == null) return false;
    return !listEquals(stored.byPassword.salt, salt);
  }

  /// The search text the entries are filtered by.
  String get query => _query;

  /// The folder the entries are filtered to, or null for all.
  int? get folderId => _folderId;

  /// Every folder, by name.
  List<VaultItem> get folders => _sorted(VaultItemKind.folder);

  /// Every entry, by name.
  List<VaultItem> get entries => _sorted(VaultItemKind.entry);

  /// Every unlocked entry whose passkey matches [rpId], filtered locally
  /// after decryption so the Quark never sees relying party IDs (#3206).
  List<VaultItem> passkeysForRpId(String rpId) => [
    for (final item in entries)
      if (item.data.passkey?.matchesRpId(rpId) ?? false) item,
  ];

  /// The entries in the chosen [folderId] whose name, URL host, username,
  /// linked Android app, or passkey relying party/user holds [query], ignoring
  /// case.
  List<VaultItem> get visibleEntries {
    final q = _query.trim().toLowerCase();
    return [
      for (final item in entries)
        if ((_folderId == null || item.data.folderId == _folderId) &&
            (q.isEmpty ||
                item.data.name.toLowerCase().contains(q) ||
                item.data.urlHost.contains(q) ||
                item.data.username.toLowerCase().contains(q) ||
                item.data.androidApps.any(
                  (app) =>
                      app.packageName.toLowerCase().contains(q) ||
                      app.label.toLowerCase().contains(q),
                ) ||
                (item.data.passkey != null &&
                    (item.data.passkey!.rpId.toLowerCase().contains(q) ||
                        item.data.passkey!.rpName.toLowerCase().contains(q) ||
                        item.data.passkey!.userName.toLowerCase().contains(q) ||
                        item.data.passkey!.userDisplayName
                            .toLowerCase()
                            .contains(q)))))
          item,
    ];
  }

  /// [visibleEntries] as the list's rows, subtitled by the site's host (or
  /// passkey RP ID) and the username (or passkey user name), whichever the
  /// entry has, joined by a dot (#4234, #3206).
  List<VaultEntryItem> get visibleRows => [
    for (final item in visibleEntries)
      VaultEntryItem(
        id: item.id,
        name: item.data.name,
        subtitle: [
          item.data.urlHost.isNotEmpty
              ? item.data.urlHost
              : (item.data.passkey?.rpId ?? ''),
          item.data.username.isNotEmpty
              ? item.data.username
              : (item.data.passkey?.userName ?? ''),
        ].where((part) => part.isNotEmpty).join(' · '),
        hasPasskey: item.data.hasPasskey,
        flagged: affectedEntryIds.contains(item.id),
      ),
  ];

  /// [folders] as the widgets offer them.
  List<VaultFolderItem> get folderOptions => [
    for (final folder in folders)
      VaultFolderItem(id: folder.id, name: folder.data.name),
  ];

  /// Entry [id]'s fields for the entry widgets; empty when it is gone.
  VaultEntryDraft draftOf(int id) {
    final data = itemById(id)?.data;
    if (data == null) return const VaultEntryDraft();
    final passkey = data.passkey;
    return VaultEntryDraft(
      name: data.name,
      url: data.url,
      username: data.username,
      password: data.password,
      notes: data.notes,
      totpSecret: data.totpSecret,
      folderId: data.folderId,
      passkey: passkey == null
          ? null
          : VaultPasskeyInfo(
              rpId: passkey.rpId,
              rpName: passkey.rpName,
              userName: passkey.userName,
              userDisplayName: passkey.userDisplayName,
              algorithmLabel: passkey.algorithmLabel,
              createdAt: _formatPasskeyDate(passkey.createdAt),
              synced: passkey.backupEligible && passkey.backupState,
            ),
    );
  }

  static String _formatPasskeyDate(String createdAt) {
    final parsed = DateTime.tryParse(createdAt);
    if (parsed == null) return createdAt;
    final utc = parsed.toUtc();
    final m = utc.month.toString().padLeft(2, '0');
    final d = utc.day.toString().padLeft(2, '0');
    return '${utc.year}-$m-$d';
  }

  /// The name of folder [id], or empty for none or a folder since deleted.
  String folderNameOf(int? id) {
    final folder = id == null ? null : itemById(id);
    return folder?.data.kind == VaultItemKind.folder ? folder!.data.name : '';
  }

  /// Saves [draft] as a new entry, or over entry [id], keeping the custom
  /// fields, match mode, passkey, linked Android apps, and any unrecognized
  /// fields from newer clients it already had (#3601). Returns the entry's id.
  Future<int> saveDraft(VaultEntryDraft draft, {int? id}) {
    final existing = id == null ? null : itemById(id)?.data;
    final next = existing != null
        ? existing.copyWith(
            name: draft.name,
            url: draft.url,
            username: draft.username,
            password: draft.password,
            notes: draft.notes,
            totpSecret: draft.totpSecret,
            folderId: draft.folderId,
            clearFolder: draft.folderId == null,
          )
        : VaultItemData(
            kind: VaultItemKind.entry,
            name: draft.name,
            url: draft.url,
            username: draft.username,
            password: draft.password,
            notes: draft.notes,
            totpSecret: draft.totpSecret,
            folderId: draft.folderId,
          );
    return save(next, id: id);
  }

  /// Links native Android [app] (identified by package name AND at least one
  /// valid SHA-256 signing certificate fingerprint) to login entry [id]
  /// (#3601), encrypting and saving the updated entry.
  ///
  /// Throws [ArgumentError] if [app] lacks a package name or a valid SHA-256
  /// signing certificate fingerprint so package-name-only links are never
  /// persisted. Returns `false` if entry [id] does not exist or is a folder.
  Future<bool> linkAndroidApp(int id, VaultAndroidApp app) async {
    _requireKey();
    final pkg = app.packageName.trim();
    final validFingerprints = <String>[
      for (final fp in app.sha256CertFingerprints)
        ?VaultAndroidApp.formatSha256Fingerprint(fp),
    ];
    if (pkg.isEmpty || validFingerprints.isEmpty) {
      throw ArgumentError.value(
        app,
        'app',
        'Android app link requires a packageName and at least one valid '
            'SHA-256 signing certificate fingerprint',
      );
    }
    final existing = itemById(id);
    if (existing == null || existing.data.kind != VaultItemKind.entry) {
      return false;
    }
    final normalizedApp = VaultAndroidApp(
      packageName: pkg,
      sha256CertFingerprints: validFingerprints,
      label: app.label.trim(),
    );
    final updatedApps = <VaultAndroidApp>[];
    var merged = false;
    for (final current in existing.data.androidApps) {
      if (current.packageName == pkg) {
        updatedApps.add(current.mergeWith(normalizedApp));
        merged = true;
      } else {
        updatedApps.add(current);
      }
    }
    if (!merged) {
      updatedApps.add(normalizedApp);
    }
    await save(existing.data.copyWith(androidApps: updatedApps), id: id);
    return true;
  }

  /// Removes the Android app link for [packageName] from login entry [id]
  /// (#3601), encrypting and saving the updated entry and clearing any
  /// matching pending native link. Returns `true` if a link was removed.
  Future<bool> unlinkAndroidApp(int id, String packageName) async {
    _requireKey();
    final pkg = packageName.trim();
    final accountKey = _accountKey();
    final existing = itemById(id);
    if (existing == null || existing.data.kind != VaultItemKind.entry) {
      return false;
    }
    final remaining = [
      for (final app in existing.data.androidApps)
        if (app.packageName != pkg) app,
    ];
    if (remaining.length != existing.data.androidApps.length) {
      await save(existing.data.copyWith(androidApps: remaining), id: id);
    }
    if (accountKey != null && pkg.isNotEmpty) {
      try {
        await _autofillAppLinksStore.removePendingPackage(
          accountKey: accountKey,
          packageName: pkg,
          itemId: id,
        );
      } catch (_) {
        // Best-effort cleanup of local pending queue.
      }
    }
    return remaining.length != existing.data.androidApps.length;
  }

  /// Drains pending Android app links queued by `AutofillUnlockActivity` when
  /// the user confirmed "Use this login for `<App>`?" (#3601), encrypting each
  /// into its vault entry and clearing applied records from the local queue.
  ///
  /// Returns how many entries were updated. Network failures leave pending
  /// links in place for the next unlock or refresh without disturbing unlock.
  Future<int> syncPendingAndroidAppLinks() async {
    final key = _key;
    final accountKey = _accountKey();
    if (key == null || accountKey == null || writesPaused) return 0;
    final List<VaultPendingAndroidAppLink> pending;
    try {
      pending = await _autofillAppLinksStore.listPending(accountKey);
    } catch (_) {
      return 0;
    }
    if (pending.isEmpty) return 0;

    var synced = 0;
    for (final link in pending) {
      if (!identical(key, _key) || _accountKey() != accountKey) break;
      final item = itemById(link.itemId);
      if (item == null || item.data.kind != VaultItemKind.entry) {
        try {
          await _autofillAppLinksStore.removePending(
            accountKey: accountKey,
            itemId: link.itemId,
            packageName: link.app.packageName,
          );
        } catch (_) {
          // Best-effort cleanup of orphaned link.
        }
        continue;
      }

      final alreadyLinked = item.data.androidApps.any(
        (existing) =>
            existing.packageName == link.app.packageName &&
            link.app.sha256CertFingerprints.every(
              (fp) => existing.matches(link.app.packageName, fp),
            ) &&
            (link.app.label.isEmpty || existing.label.isNotEmpty),
      );
      if (alreadyLinked) {
        try {
          await _autofillAppLinksStore.removePending(
            accountKey: accountKey,
            itemId: link.itemId,
            packageName: link.app.packageName,
          );
        } catch (_) {
          // Best-effort cleanup.
        }
        continue;
      }

      try {
        final updated = await linkAndroidApp(link.itemId, link.app);
        if (updated) synced++;
        await _autofillAppLinksStore.removePending(
          accountKey: accountKey,
          itemId: link.itemId,
          packageName: link.app.packageName,
        );
      } catch (e) {
        debugPrint(
          '[vault_controller.dart] pending app link sync deferred: '
          '${e.runtimeType}',
        );
      }
    }
    return synced;
  }

  /// The item with [id], or null.
  VaultItem? itemById(int id) {
    for (final item in _items) {
      if (item.id == id) return item;
    }
    return null;
  }

  /// Reads the account's vault key and, while unlocked, every item again. A
  /// vault deleted from another session clears any cached session or biometric
  /// key (#3595, #6119).
  Future<void> load() async {
    _events ??= (_eventStream ?? EventsService.instance.events).listen(
      _onEvent,
    );
    try {
      if (_key == null && _persist) {
        await _restoreFromCache(notify: false);
      }
      final stored = await _fetchKey();
      // An account with no vault does not need the salt. setUp asks for it,
      // and a salt the Quark will not give must not turn "set up your vault"
      // into a load error.
      final salt = stored == null
          ? null
          : Uint8List.fromList(await _authSalt());
      final accountKey = _accountKey();
      if (accountKey != null) _lastAccountKey = accountKey;
      final available =
          accountKey != null && await _biometricKeystore.isAvailable();
      _stored = stored;
      _accountSalt = salt;
      _biometricAvailable = available;
      _checked = true;
      if (stored == null) {
        _unopenableWithLoginPassword = false;
        _forget();
        await _deleteCachedSessionKey();
        _biometricEnabled = false;
        _shouldAutoPromptBiometric = false;
        if (accountKey != null) {
          await _clearBiometricKey(accountKey);
        }
      } else {
        _biometricEnabled =
            accountKey != null && await _biometricKeystore.hasKey(accountKey);
        if (opensWithBackupPassword) {
          _unopenableWithLoginPassword = false;
          if (_key != null) {
            _forget();
            await _deleteCachedSessionKey();
          }
        } else if (_key != null) {
          final wasFromCache = _keyFromCache;
          final counts = await _fetchItems();
          if (wasFromCache &&
              _error == null &&
              counts.supportedCount > 0 &&
              counts.decryptedCount == 0) {
            // The vault was replaced from another device (#3706, #6119).
            _forget();
            await _deleteCachedSessionKey();
            if (accountKey != null) {
              await _clearBiometricKey(accountKey);
            }
            _biometricEnabled = false;
          } else {
            await _pruneMismatchedBiometricKey(accountKey);
            await syncPendingAndroidAppLinks();
          }
        } else if (canUnlockWithBiometrics) {
          _shouldAutoPromptBiometric = true;
        }
      }
      _error = null;
    } catch (e) {
      _error = e;
    }
    notifyListeners();
  }

  static bool _matchesStandardDerived(
    AuthKeys? derivedKeys,
    Uint8List? targetSalt,
    Uint8List? authSalt,
    KdfParams params,
  ) =>
      derivedKeys != null &&
      targetSalt != null &&
      authSalt != null &&
      listEquals(targetSalt, authSalt) &&
      params.opsLimit == KdfParams.standard.opsLimit &&
      params.memLimit == KdfParams.standard.memLimit;

  /// Unwraps the account's stored vault key during sign-in or session
  /// re-authentication, or provisions and uploads a new one when the account
  /// has none yet, reusing [derivedKeys] so Argon2id runs once (#6119).
  ///
  /// When [phraseKeys] is provided, wraps the vault key under the phrase as
  /// well and returns the resulting [WrappedVaultKey]. When [deferPut] is true
  /// (during recovery-phrase rotation), the caller commits the returned key via
  /// `PUT /auth/recovery-key` in one transaction instead of `PUT /vault/key`.
  Future<WrappedVaultKey?> signedIn({
    required String password,
    AuthKeys? derivedKeys,
    AuthKeys? phraseKeys,
    String? sessionToken,
    Uint8List? authSalt,
    String? username,
    bool deferPut = false,
    bool allowUnrecoverable = true,
  }) async {
    final crypto = await _cryptoLoaded();
    final stored = await _fetchKey(sessionToken: sessionToken);
    final salt = authSalt != null
        ? Uint8List.fromList(authSalt)
        : Uint8List.fromList(await _authSalt());

    if (stored == null) {
      final key = crypto.generateVaultKey();
      final reuseDerived = _matchesStandardDerived(
        derivedKeys,
        salt,
        authSalt,
        kdfParams,
      );
      final pwKeys = reuseDerived
          ? derivedKeys!
          : crypto.deriveAuthKeys(password, salt, kdfParams);
      final WrappedVaultKey wrapped;
      final String authKey;
      try {
        authKey = pwKeys.authKey;
        wrapped = WrappedVaultKey(
          byPassword: crypto.wrapVaultKey(key, pwKeys.vaultWrapKey, salt),
          byPhrase: phraseKeys == null
              ? null
              : crypto.wrapVaultKey(key, phraseKeys.vaultWrapKey, salt),
          kdfParams: phraseKeys == null
              ? kdfParams.split
              : kdfParams.phraseSplit,
        );
      } catch (_) {
        if (!reuseDerived) pwKeys.dispose();
        key.dispose();
        rethrow;
      }
      if (!reuseDerived) pwKeys.dispose();

      if (!deferPut) {
        try {
          await _putKey(
            wrapped,
            authKey,
            recoveryKey: phraseKeys?.authKey,
            sessionToken: sessionToken,
          );
        } on ApiException catch (e) {
          key.dispose();
          if (e.statusCode == 403) {
            throw const MessageException(Errors.incorrectPassword);
          }
          if (e.statusCode == 409) {
            return signedIn(
              password: password,
              derivedKeys: derivedKeys,
              phraseKeys: phraseKeys,
              sessionToken: sessionToken,
              authSalt: salt,
              username: username,
              deferPut: deferPut,
              allowUnrecoverable: allowUnrecoverable,
            );
          }
          rethrow;
        } catch (_) {
          key.dispose();
          rethrow;
        }
      }

      _stored = wrapped;
      _accountSalt = salt;
      _unopenableWithLoginPassword = false;
      _checked = true;
      _error = null;
      _formError = null;
      _biometricNotice = null;
      _shouldAutoPromptBiometric = false;
      _integrityAlert = null;
      _unopenableCount = 0;
      _manifestCounter = 0;
      _rawItemsById = const {};
      _autofillRevision++;
      await _adoptAndPersist(
        key,
        const [],
        username: username,
        sessionToken: sessionToken,
      );
      notifyListeners();
      return phraseKeys == null ? null : wrapped;
    }

    if (!listEquals(stored.byPassword.salt, salt)) {
      // Restored vault: requires its backup password to re-wrap (#3664).
      _forget();
      await _deleteCachedSessionKey();
      _stored = stored;
      _accountSalt = salt;
      _unopenableWithLoginPassword = false;
      _checked = true;
      _error = null;
      notifyListeners();
      return null;
    }

    final reuseOpen = _matchesStandardDerived(
      derivedKeys,
      stored.byPassword.salt,
      authSalt,
      stored.kdfParams,
    );
    final openKeys = reuseOpen
        ? derivedKeys!
        : crypto.deriveAuthKeys(
            password,
            stored.byPassword.salt,
            stored.kdfParams,
          );
    final SecureKey key;
    try {
      key = crypto.unwrapVaultKey(
        stored.byPassword,
        openKeys.vaultWrapKey,
        wrongSecret: Errors.vaultWrongPassword,
      );
    } on MessageException {
      if (!allowUnrecoverable) rethrow;
      _forget();
      await _deleteCachedSessionKey();
      _stored = stored;
      _accountSalt = salt;
      _unopenableWithLoginPassword = true;
      _checked = true;
      _error = null;
      notifyListeners();
      return null;
    } finally {
      if (!reuseOpen) openKeys.dispose();
    }

    WrappedVaultKey current = stored;
    WrappedVaultKey? rewrapped;
    if (phraseKeys != null) {
      final reuseWrap = _matchesStandardDerived(
        derivedKeys,
        salt,
        authSalt,
        kdfParams,
      );
      final wrapKeys = reuseWrap
          ? derivedKeys!
          : crypto.deriveAuthKeys(password, salt, kdfParams);
      try {
        rewrapped = WrappedVaultKey(
          byPassword: crypto.wrapVaultKey(key, wrapKeys.vaultWrapKey, salt),
          byPhrase: crypto.wrapVaultKey(key, phraseKeys.vaultWrapKey, salt),
          kdfParams: kdfParams.phraseSplit,
        );
        current = rewrapped;
      } finally {
        if (!reuseWrap) wrapKeys.dispose();
      }
    }

    _stored = current;
    _accountSalt = salt;
    _unopenableWithLoginPassword = false;
    _checked = true;
    _error = null;
    _formError = null;
    _biometricNotice = null;
    _shouldAutoPromptBiometric = false;
    await _adoptAndPersist(
      key,
      const [],
      username: username,
      sessionToken: sessionToken,
    );
    if (_events != null) {
      try {
        await _fetchItems();
        await _pruneMismatchedBiometricKey(_accountKey());
        await syncPendingAndroidAppLinks();
      } catch (e) {
        _error = e;
      }
    }
    notifyListeners();
    return rewrapped;
  }

  /// Makes the account's vault: a new random key wrapped under [password],
  /// the login password, and opens it.
  ///
  /// The Quark re-confirms [password] before it stores anything (#3461): the
  /// request carries its auth key, from the same [AccountCrypto.deriveAuthKeys]
  /// run that gives the wrap key, so one Argon2id serves both. The auth key is
  /// the only key that goes out. A 403, a password the account doesn't sign
  /// in with, sets [formError] to [Errors.vaultNotLoginPassword], and nothing
  /// is stored; so a vault is never wrapped under a password the next
  /// password change can't open.
  ///
  /// A non-empty [phrase], the account's recovery phrase, adds a phrase wrap
  /// under its `vaultWrapKey` ([AccountCrypto.deriveRecoveryKeys] normalizes
  /// it) and sends its recovery key so the Quark confirms it before anything
  /// is written (#3530). Without one the key has no phrase wrap until the user
  /// adds it or rotates the phrase.
  Future<void> setUp(String password, {String phrase = ''}) =>
      _runForm(() async {
        final crypto = await _cryptoLoaded();
        final salt = await _authSalt();
        _accountSalt = Uint8List.fromList(salt);
        final key = crypto.generateVaultKey();
        try {
          final withPhrase = phrase.trim().isNotEmpty;
          // kdfParams is KdfParams.standard in the app: the cost every auth
          // key is derived at, so this authKey is the account's own.
          final keys = crypto.deriveAuthKeys(password, salt, kdfParams);
          final phraseKeys = withPhrase
              ? crypto.deriveRecoveryKeys(phrase, salt, kdfParams)
              : null;
          final recoveryKey = phraseKeys?.authKey;
          final WrappedVaultKey wrapped;
          try {
            wrapped = WrappedVaultKey(
              byPassword: crypto.wrapVaultKey(key, keys.vaultWrapKey, salt),
              byPhrase: phraseKeys == null
                  ? null
                  : crypto.wrapVaultKey(key, phraseKeys.vaultWrapKey, salt),
              kdfParams: withPhrase ? kdfParams.phraseSplit : kdfParams.split,
            );
          } finally {
            keys.dispose();
            phraseKeys?.dispose();
          }
          await _putKey(wrapped, keys.authKey, recoveryKey: recoveryKey);
          _stored = wrapped;
        } on ApiException catch (e) {
          key.dispose();
          if (e.statusCode == 403) {
            throw const MessageException(Errors.vaultNotLoginPassword);
          }
          // Another session made the vault first; this one unlocks it instead.
          if (e.statusCode != 409) rethrow;
          _stored = await _fetchKey();
          return;
        } catch (_) {
          key.dispose();
          rethrow;
        }
        final accountKey = _accountKey();
        if (accountKey != null) {
          _lastAccountKey = accountKey;
          await _clearBiometricKey(accountKey);
          await _clearIntegrityPin(accountKey);
        }
        _biometricEnabled = false;
        _biometricOfferDismissed = false;
        _biometricNotice = null;
        _shouldAutoPromptBiometric = false;
        _unopenableWithLoginPassword = false;
        _integrityAlert = null;
        _unopenableCount = 0;
        _manifestCounter = 0;
        _rawItemsById = const {};
        _autofillRevision++;
        await _adoptAndPersist(key, const []);
      });

  /// Opens the vault with [password].
  ///
  /// When the stored wrap's salt is the account's auth salt, [password] is
  /// the login password and [loginPassword] is ignored. A wrong one sets
  /// [formError] to a [MessageException] carrying [Errors.vaultWrongPassword].
  ///
  /// When the salts differ, the vault was restored onto new hardware.
  /// [password] is the one it was backed up with, and [loginPassword] is the
  /// one the account signs in with now. The key is wrapped again under that
  /// password and stored. A wrong backup password, or a sign-in password the
  /// Quark refuses, sets [formError] and leaves the vault locked.
  Future<void> unlock(String password, {String loginPassword = ''}) =>
      _runForm(() async {
        final stored = _stored;
        if (stored == null) return;
        final crypto = await _cryptoLoaded();
        final accountSalt = _accountSalt;
        if (accountSalt != null &&
            (!listEquals(stored.byPassword.salt, accountSalt) ||
                (_unopenableWithLoginPassword && loginPassword.isNotEmpty))) {
          await _unlockRestored(
            crypto,
            stored,
            accountSalt,
            password,
            loginPassword,
          );
          return;
        }
        final keys = crypto.deriveAuthKeys(
          password,
          stored.byPassword.salt,
          stored.kdfParams,
        );
        final SecureKey key;
        try {
          key = crypto.unwrapVaultKey(
            stored.byPassword,
            keys.vaultWrapKey,
            wrongSecret: Errors.vaultWrongPassword,
          );
        } finally {
          keys.dispose();
        }
        _unopenableWithLoginPassword = false;
        _shouldAutoPromptBiometric = false;
        _biometricNotice = null;
        _biometricOfferDismissed = false;
        await _finishUnlock(key);
        await _pruneMismatchedBiometricKey(_accountKey());
      });

  /// Opens a locked vault using the biometric-protected cached key (#3595).
  ///
  /// Canceling leaves the vault locked with no error. If biometrics changed or
  /// the vault was replaced from another session, the cached key is deleted
  /// and [formError] explains why the password is needed once.
  Future<bool> unlockWithBiometrics() async {
    _shouldAutoPromptBiometric = false;
    if (_busy || !canUnlockWithBiometrics) {
      notifyListeners();
      return false;
    }
    final accountKey = _accountKey();
    if (accountKey == null) return false;
    _lastAccountKey = accountKey;
    _busy = true;
    _formError = null;
    _biometricNotice = null;
    notifyListeners();
    try {
      final result = await _biometricKeystore.loadKey(
        accountKey: accountKey,
        promptTitle: 'Unlock your vault',
        promptSubtitle: 'Use your face or fingerprint to open your vault.',
        cancelLabel: 'Use password',
      );
      switch (result) {
        case VaultBiometricKeyFailed(reason: final reason):
          switch (reason) {
            case VaultBiometricFailureReason.canceled:
              // Canceling is not an error (#3706).
              break;
            case VaultBiometricFailureReason.invalidated:
              await _clearBiometricKey(accountKey);
              _biometricEnabled = false;
              _formError = const MessageException(Errors.vaultBiometricChanged);
            case VaultBiometricFailureReason.unavailable:
              _biometricEnabled = false;
              _biometricAvailable = false;
              _formError = const MessageException(
                Errors.vaultBiometricUnavailable,
              );
            case VaultBiometricFailureReason.failed:
              _biometricNotice = const MessageException(
                Errors.vaultBiometricFailed,
              );
          }
          return false;
        case VaultBiometricKeyLoaded(
          key: final rawBytes,
          fingerprint: final storedFingerprint,
        ):
          final crypto = await _cryptoLoaded();
          final SecureKey key;
          try {
            key = crypto.importVaultKey(rawBytes);
          } catch (_) {
            await _clearBiometricKey(accountKey);
            _biometricEnabled = false;
            _formError = const MessageException(Errors.vaultBiometricStale);
            return false;
          }
          if (!listEquals(crypto.vaultKeyFingerprint(key), storedFingerprint)) {
            key.dispose();
            await _clearBiometricKey(accountKey);
            _biometricEnabled = false;
            _formError = const MessageException(Errors.vaultBiometricStale);
            return false;
          }
          final counts = await _finishUnlock(key);
          // If the server holds items in our layout and none decrypt under
          // the cached key, the vault was replaced from another session
          // (#3706): wipe the stale cache and ask for the password.
          if (_error == null &&
              counts.supportedCount > 0 &&
              counts.decryptedCount == 0) {
            _forget();
            await _deleteCachedSessionKey();
            await _clearBiometricKey(accountKey);
            _biometricEnabled = false;
            _formError = const MessageException(Errors.vaultBiometricStale);
            return false;
          }
          return true;
      }
    } catch (_) {
      _biometricNotice = const MessageException(Errors.vaultBiometricFailed);
      return false;
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  /// Stores the currently open vault key in the platform keystore behind
  /// biometrics for this account and device (#3595).
  ///
  /// Returns true when enabled, false if canceled or unavailable. Never logs
  /// the key and zeroes the copied key buffer immediately after handing it to
  /// the platform channel.
  Future<bool> enableBiometricUnlock() async {
    final key = _key;
    final accountKey = _accountKey();
    if (_biometricBusy ||
        key == null ||
        !_biometricAvailable ||
        accountKey == null) {
      return false;
    }
    _lastAccountKey = accountKey;
    _biometricBusy = true;
    _biometricNotice = null;
    notifyListeners();
    Uint8List? rawBytes;
    try {
      final crypto = await _cryptoLoaded();
      final fingerprint = crypto.vaultKeyFingerprint(key);
      rawBytes = key.extractBytes();
      final result = await _biometricKeystore.storeKey(
        accountKey: accountKey,
        key: rawBytes,
        fingerprint: fingerprint,
        promptTitle: 'Turn on face or fingerprint unlock',
        promptSubtitle:
            'Confirm your face or fingerprint to unlock your vault on this '
            'device.',
        cancelLabel: 'Cancel',
      );
      switch (result) {
        case VaultBiometricStoreOk():
          _biometricEnabled = true;
          _biometricOfferDismissed = false;
          _autofillRevision++;
          return true;
        case VaultBiometricStoreFailed(reason: final reason):
          switch (reason) {
            case VaultBiometricFailureReason.canceled:
              break;
            case VaultBiometricFailureReason.unavailable:
              _biometricAvailable = false;
              _biometricNotice = const MessageException(
                Errors.vaultBiometricUnavailable,
              );
            case VaultBiometricFailureReason.invalidated:
            case VaultBiometricFailureReason.failed:
              _biometricNotice = const MessageException(
                Errors.vaultBiometricEnableFailed,
              );
          }
          return false;
      }
    } catch (_) {
      _biometricNotice = const MessageException(
        Errors.vaultBiometricEnableFailed,
      );
      return false;
    } finally {
      if (rawBytes != null) {
        rawBytes.fillRange(0, rawBytes.length, 0);
      }
      _biometricBusy = false;
      notifyListeners();
    }
  }

  /// Turns off biometric unlock for this account on this device and deletes
  /// the cached key from the platform keystore (#3595).
  Future<void> disableBiometricUnlock() async {
    if (_biometricBusy) return;
    _biometricBusy = true;
    _biometricNotice = null;
    notifyListeners();
    try {
      final accountKey = _accountKey() ?? _lastAccountKey;
      if (accountKey != null) {
        await _clearBiometricKey(accountKey);
      }
      _biometricEnabled = false;
      _shouldAutoPromptBiometric = false;
      _autofillRevision++;
    } finally {
      _biometricBusy = false;
      notifyListeners();
    }
  }

  /// Hides the opt-in biometric unlock banner until the next unlock or setup.
  void dismissBiometricOffer() {
    if (_biometricOfferDismissed) return;
    _biometricOfferDismissed = true;
    notifyListeners();
  }

  /// Forgets the in-memory vault key and every decrypted item. Keeps any
  /// biometric-protected keystore entry until the user turns biometric unlock
  /// off or signs out (#3706).
  void lock() {
    _shouldAutoPromptBiometric = false;
    _biometricNotice = null;
    _forget();
    notifyListeners();
  }

  /// Deletes the vault, its key and every item, and immediately provisions and
  /// unlocks a fresh vault under [password], the login password (#3615, #6119):
  /// the way out for a vault nothing opens any more, without dropping onto a
  /// second password form.
  Future<void> startOver(String password) async {
    final crypto = await _cryptoLoaded();
    final salt = Uint8List.fromList(await _authSalt());
    final keys = crypto.deriveAuthKeys(password, salt, kdfParams);
    SecureKey? freshKey;
    try {
      try {
        await _deleteVault(keys.authKey);
      } on ApiException catch (e) {
        if (e.statusCode == 403) {
          throw const MessageException(Errors.incorrectPassword);
        }
        rethrow;
      }
      freshKey = crypto.generateVaultKey();
      final freshWrapped = WrappedVaultKey(
        byPassword: crypto.wrapVaultKey(freshKey, keys.vaultWrapKey, salt),
        byPhrase: null,
        kdfParams: kdfParams.split,
      );
      await _putKey(freshWrapped, keys.authKey);
      _stored = freshWrapped;
    } catch (_) {
      freshKey?.dispose();
      rethrow;
    } finally {
      keys.dispose();
    }
    final openedKey = freshKey;
    _forget();
    final accountKey = _accountKey() ?? _lastAccountKey;
    if (accountKey != null) {
      await _clearBiometricKey(accountKey);
      await _clearIntegrityPin(accountKey);
    }
    _biometricEnabled = false;
    _biometricOfferDismissed = false;
    _biometricNotice = null;
    _shouldAutoPromptBiometric = false;
    _unopenableWithLoginPassword = false;
    _integrityAlert = null;
    _integrityBusy = false;
    _unopenableCount = 0;
    _manifestCounter = 0;
    _rawItemsById = const {};
    _accountSalt = salt;
    _checked = true;
    _formError = null;
    _autofillRevision++;
    await _adoptAndPersist(openedKey, const []);
    notifyListeners();
  }

  /// Explicitly accepts the currently shown vault version after the user
  /// confirmed **Keep this version** or **Use this vault** (#3617, #3703).
  ///
  /// When the server sent a valid manifest (a backup restore, a replacement
  /// vault, or a same-counter fork), adopts that manifest's head pin into the
  /// platform keystore. When the manifest was missing (pre-manifest restore)
  /// or failed verification (escape hatch), commits a fresh authenticated
  /// manifest over the currently shown items and pins the new head.
  Future<void> acceptIntegrityAlert() async {
    final alert = _integrityAlert;
    final key = _key;
    final crypto = _crypto;
    if (_integrityBusy || alert == null || key == null || crypto == null) {
      return;
    }
    final accountKey = _accountKey() ?? _lastAccountKey;
    _integrityBusy = true;
    notifyListeners();
    try {
      if (alert.kind == VaultIntegrityProblemKind.pinStorageError) {
        await _fetchItems();
        if (_integrityAlert?.kind ==
            VaultIntegrityProblemKind.pinStorageError) {
          throw const VaultIntegrityPinStorageException(
            'vault head pin storage unavailable',
          );
        }
        return;
      }
      final candidate = alert.candidatePin;
      if (candidate != null) {
        if (accountKey != null) {
          await _integrityPinStore.write(accountKey, candidate);
        }
        if (alert.kind == VaultIntegrityProblemKind.replaced) {
          await _pruneMismatchedBiometricKey(accountKey);
        }
      } else {
        final hasher = AccountCryptoVaultIntegrityHasher(crypto, key);
        final nextCounter = _manifestCounter + 1;
        final manifest = VaultIntegrityCodec.buildManifest(
          hasher: hasher,
          counter: nextCounter,
          writtenAtMillis: _now().toUtc().millisecondsSinceEpoch,
          items: _rawItemsById.values.toList(),
        );
        final committedCounter = await _commit(
          VaultIntegrityCommit(
            expectedCounter: _manifestCounter,
            manifest: manifest.rawBytes,
          ),
        );
        _manifestCounter = committedCounter;
        if (accountKey != null) {
          await _integrityPinStore.write(accountKey, manifest.toPin());
        }
      }
      _integrityAlert = null;
      _autofillRevision++;
    } finally {
      _integrityBusy = false;
      notifyListeners();
    }
  }

  /// Filters the entries to those holding [text].
  void search(String text) {
    _query = text;
    notifyListeners();
  }

  /// Filters the entries to folder [id], or all for null.
  void filterFolder(int? id) {
    _folderId = id;
    notifyListeners();
  }

  /// Encrypts [data] and stores it: as a new item, or over item [id]. When
  /// updating an existing item through atomic commits, detects concurrent edits
  /// via `expectedCounter` compare-and-swap and retries unrelated changes; when
  /// using legacy item routes, sends [ifMatch] (`ETag`, #3206). Returns the
  /// item's id.
  Future<int> save(VaultItemData data, {int? id, String? ifMatch}) async {
    _requireWritable();
    if (!_useAtomicCommits) {
      final sealed = _seal(data);
      final saved = id == null
          ? await _createItem(sealed)
          : await _updateItem(
              id,
              sealed,
              ifMatch: ifMatch ?? itemById(id)?.etag,
            );
      final savedId = id ?? saved.id;
      _items = [
        for (final item in _items)
          if (item.id != savedId) item,
        VaultItem(id: savedId, data: data, etag: saved.etag),
      ];
      _autofillRevision++;
      notifyListeners();
      return savedId;
    }

    final crypto = _crypto!;
    final targetId =
        id ?? _nextRandomItemId(crypto, _rawItemsById.keys.toSet());
    final sealed = _seal(data, id: targetId);
    await _commitMutation(
      puts: [(item: VaultItem(id: targetId, data: data), wire: sealed)],
      deletes: const [],
      conflictIds: id == null ? const {} : {id},
    );
    return targetId;
  }

  /// Makes a folder named [name], trimmed, and returns its id. A blank name
  /// throws a [MessageException] carrying [Errors.nameBlank].
  Future<int> createFolder(String name) {
    final trimmed = name.trim();
    if (trimmed.isEmpty) {
      return Future.error(const MessageException(Errors.nameBlank));
    }
    return save(VaultItemData.folder(trimmed));
  }

  /// Deletes item [id]. Entries filed in a deleted folder read as in none.
  Future<void> delete(int id) async {
    _requireWritable();
    if (!_useAtomicCommits) {
      await _deleteItem(id);
      _items = [
        for (final item in _items)
          if (item.id != id) item,
      ];
      if (_folderId == id) _folderId = null;
      _autofillRevision++;
      notifyListeners();
      return;
    }

    await _commitMutation(puts: const [], deletes: [id], conflictIds: {id});
    if (_folderId == id) {
      _folderId = null;
      notifyListeners();
    }
  }

  /// A new random password, from libsodium's secure random generator.
  String generate([PasswordOptions options = const PasswordOptions()]) {
    final crypto = _crypto;
    if (crypto == null || _key == null) {
      throw const MessageException(Errors.vaultLocked);
    }
    return generatePassword(crypto.randomString, options);
  }

  /// Every entry in the clear, as [format].
  String export(VaultExportFormat format) {
    _requireKey();
    return vaultExport(_items, format);
  }

  /// Imports another password manager's export [text]. An entry whose name
  /// and host, ignoring case, are already in the vault is skipped, and
  /// folders it names are made on demand.
  Future<VaultImportResult> import(String text) async {
    _requireWritable();
    final parsed = parseVaultImport(text);
    String dedupKey(String name, String host) =>
        '${name.toLowerCase()}\u0000${host.toLowerCase()}';
    final seen = {
      for (final item in entries)
        dedupKey(
          item.data.name,
          item.data.urlHost.isNotEmpty
              ? item.data.urlHost
              : (item.data.passkey?.rpId ?? ''),
        ),
    };
    final folderIds = {for (final f in folders) f.data.name: f.id};
    final errors = [...parsed.errors];
    var imported = 0;
    var skipped = 0;

    if (_useAtomicCommits) {
      final crypto = _crypto!;
      final takenIds = _rawItemsById.keys.toSet();
      final pendingBatch = <({VaultItem item, VaultCiphertext wire})>[];
      var batchEntryCount = 0;

      Future<void> flushBatch() async {
        if (pendingBatch.isEmpty) return;
        final toCommit = List<({VaultItem item, VaultCiphertext wire})>.of(
          pendingBatch,
        );
        final count = batchEntryCount;
        pendingBatch.clear();
        batchEntryCount = 0;
        await _commitMutation(
          puts: toCommit,
          deletes: const [],
          conflictIds: const {},
        );
        imported += count;
      }

      for (final e in parsed.entries) {
        final host = VaultItemData.hostOf(e.url);
        final key = dedupKey(
          e.name,
          host.isNotEmpty ? host : (e.passkey?.rpId ?? ''),
        );
        if (!seen.add(key)) {
          skipped++;
          continue;
        }
        try {
          int? folderId;
          if (e.folder.isNotEmpty) {
            folderId = folderIds[e.folder];
            if (folderId == null) {
              if (pendingBatch.length >= _maxBatchCommitOps) {
                await flushBatch();
              }
              final newFolderId = _nextRandomItemId(crypto, takenIds);
              takenIds.add(newFolderId);
              final folderData = VaultItemData.folder(e.folder);
              folderIds[e.folder] = newFolderId;
              folderId = newFolderId;
              pendingBatch.add((
                item: VaultItem(id: newFolderId, data: folderData),
                wire: _seal(folderData, id: newFolderId),
              ));
            }
          }
          if (pendingBatch.length >= _maxBatchCommitOps) {
            await flushBatch();
          }
          final entryId = _nextRandomItemId(crypto, takenIds);
          takenIds.add(entryId);
          final entryData = VaultItemData(
            kind: VaultItemKind.entry,
            name: e.name,
            url: e.url,
            username: e.username,
            password: e.password,
            notes: e.notes,
            totpSecret: e.totpSecret,
            folderId: folderId,
            passkey: e.passkey,
          );
          pendingBatch.add((
            item: VaultItem(id: entryId, data: entryData),
            wire: _seal(entryData, id: entryId),
          ));
          batchEntryCount++;
        } catch (err) {
          debugPrint('[vault_controller.dart] import of an entry failed: $err');
          errors.add('Could not import "${e.name}"');
        }
      }
      if (pendingBatch.isNotEmpty) {
        try {
          await flushBatch();
        } catch (err) {
          debugPrint(
            '[vault_controller.dart] import batch commit failed: $err',
          );
          errors.add('Could not save imported entries');
        }
      }
      return (
        imported: imported,
        skipped: skipped,
        ignored: parsed.ignored,
        errors: errors,
      );
    }

    for (final e in parsed.entries) {
      final host = VaultItemData.hostOf(e.url);
      final key = dedupKey(
        e.name,
        host.isNotEmpty ? host : (e.passkey?.rpId ?? ''),
      );
      if (!seen.add(key)) {
        skipped++;
        continue;
      }
      try {
        final folderId = e.folder.isEmpty
            ? null
            : folderIds[e.folder] ??= await save(
                VaultItemData.folder(e.folder),
              );
        await save(
          VaultItemData(
            kind: VaultItemKind.entry,
            name: e.name,
            url: e.url,
            username: e.username,
            password: e.password,
            notes: e.notes,
            totpSecret: e.totpSecret,
            folderId: folderId,
            passkey: e.passkey,
          ),
        );
        imported++;
      } catch (err) {
        debugPrint('[vault_controller.dart] import of an entry failed: $err');
        errors.add('Could not import "${e.name}"');
      }
    }
    return (
      imported: imported,
      skipped: skipped,
      ignored: parsed.ignored,
      errors: errors,
    );
  }

  @override
  void dispose() {
    _session?.removeListener(_onSessionChanged);
    _host?.removeListener(_onSessionChanged);
    _events?.cancel();
    _forget();
    super.dispose();
  }

  /// [data] encrypted under the open vault key.
  VaultCiphertext _seal(VaultItemData data, {int id = 0}) {
    final key = _requireKey();
    final sealed = _crypto!.encryptVaultItem(
      data.encode(),
      key,
      formatVersion: VaultItemData.formatVersion,
    );
    return VaultCiphertext(
      id: id,
      ciphertext: sealed.ciphertext,
      nonce: sealed.nonce,
    );
  }

  SecureKey _requireKey() =>
      _key ?? (throw const MessageException(Errors.vaultLocked));

  SecureKey _requireWritable() {
    final key = _requireKey();
    if (_integrityAlert != null) {
      throw const MessageException(Errors.vaultWritesPaused);
    }
    return key;
  }

  static int _nextRandomItemId(AccountCrypto crypto, Set<int> taken) {
    while (true) {
      final bytes = crypto.sodium.randombytes.buf(7);
      final high21 = ((bytes[0] & 0x1F) << 16) | (bytes[1] << 8) | bytes[2];
      final low32 =
          (bytes[3] * 0x1000000) +
          (bytes[4] * 0x10000) +
          (bytes[5] * 0x100) +
          bytes[6];
      final id = high21 * 0x100000000 + low32;
      if (id >= 1 && id <= vaultIntegrityMaxSafeInt && !taken.contains(id)) {
        return id;
      }
    }
  }

  Future<void> _commitMutation({
    required List<({VaultItem item, VaultCiphertext wire})> puts,
    required List<int> deletes,
    required Set<int> conflictIds,
  }) async {
    final key = _requireWritable();
    final crypto = _crypto!;
    final hasher = AccountCryptoVaultIntegrityHasher(crypto, key);
    final accountKey = _accountKey() ?? _lastAccountKey;

    // Record digests of any items being modified/deleted before our edit so
    // a 409 retry knows whether another device changed the same item.
    final baselineDigests = <int, Uint8List?>{
      for (final id in conflictIds)
        id: _rawItemsById[id] == null
            ? null
            : VaultIntegrityCodec.itemDigest(hasher, _rawItemsById[id]!),
    };

    for (var attempt = 0; attempt <= _maxCommitRetries; attempt++) {
      final nextRaw = Map<int, VaultCiphertext>.of(_rawItemsById);
      for (final p in puts) {
        nextRaw[p.wire.id] = p.wire;
      }
      for (final id in deletes) {
        nextRaw.remove(id);
      }

      final nextCounter = _manifestCounter + 1;
      final manifest = VaultIntegrityCodec.buildManifest(
        hasher: hasher,
        counter: nextCounter,
        writtenAtMillis: _now().toUtc().millisecondsSinceEpoch,
        items: nextRaw.values.toList(),
      );

      try {
        final committedCounter = await _commit(
          VaultIntegrityCommit(
            expectedCounter: _manifestCounter,
            manifest: manifest.rawBytes,
            put: [for (final p in puts) p.wire],
            delete: deletes,
          ),
        );
        if (!identical(key, _key)) return;
        final putById = {for (final p in puts) p.item.id: p.item};
        final deleteSet = deletes.toSet();
        _items = [
          for (final item in _items)
            if (!deleteSet.contains(item.id) && !putById.containsKey(item.id))
              item,
          for (final p in puts) p.item,
        ];
        _rawItemsById = nextRaw;
        _manifestCounter = committedCounter;
        _integrityAlert = null;
        final nextPin = manifest.toPin();
        if (accountKey != null) {
          try {
            await _integrityPinStore.write(accountKey, nextPin);
          } on VaultIntegrityPinStorageException {
            _integrityAlert = VaultIntegrityAlert(
              kind: VaultIntegrityProblemKind.pinStorageError,
              servedCounter: committedCounter,
              servedWrittenAt: manifest.writtenAt,
              candidatePin: nextPin,
            );
            _autofillRevision++;
            notifyListeners();
            rethrow;
          }
        }
        _autofillRevision++;
        notifyListeners();
        return;
      } on VaultCommitConflictException {
        if (!identical(key, _key)) return;
        if (attempt >= _maxCommitRetries) {
          throw const MessageException(Errors.vaultItemChanged);
        }
        final refreshed = await _fetchState();
        if (!identical(key, _key)) return;
        if (refreshed == null) {
          throw const ApiException(409, 'commit vault changes');
        }
        final pinResult = accountKey == null
            ? const VaultIntegrityPinAbsent()
            : await _integrityPinStore.read(accountKey);
        final check = verifyVaultIntegrity(
          hasher: hasher,
          state: refreshed,
          pinResult: pinResult,
        );
        switch (check) {
          case VaultIntegrityAlert():
            _integrityAlert = check;
            _manifestCounter = refreshed.counter;
            _applyDecryptedItems(crypto, key, refreshed.items);
            notifyListeners();
            throw const MessageException(Errors.vaultWritesPaused);
          case VaultIntegrityNeedsBootstrap():
            _manifestCounter = 0;
            _applyDecryptedItems(crypto, key, refreshed.items);
          case VaultIntegrityVerified(
            manifest: final m,
            nextPin: final nextPin,
          ):
            _integrityAlert = null;
            _manifestCounter = m.counter;
            _applyDecryptedItems(crypto, key, refreshed.items);
            if (accountKey != null) {
              try {
                await _integrityPinStore.write(accountKey, nextPin);
              } on VaultIntegrityPinStorageException {
                _integrityAlert = VaultIntegrityAlert(
                  kind: VaultIntegrityProblemKind.pinStorageError,
                  servedCounter: m.counter,
                  servedWrittenAt: m.writtenAt,
                  candidatePin: nextPin,
                );
                notifyListeners();
                rethrow;
              }
            }
        }

        // Check whether any item we are editing or deleting also changed on
        // the other device; if so, surface the conflict instead of overwriting.
        for (final entry in baselineDigests.entries) {
          final currentRaw = _rawItemsById[entry.key];
          final currentDigest = currentRaw == null
              ? null
              : VaultIntegrityCodec.itemDigest(hasher, currentRaw);
          final same =
              (entry.value == null && currentDigest == null) ||
              (entry.value != null &&
                  currentDigest != null &&
                  VaultIntegrityCodec.constantTimeEquals(
                    entry.value!,
                    currentDigest,
                  ));
          if (!same) {
            notifyListeners();
            throw const MessageException(Errors.vaultItemChanged);
          }
        }
      }
    }
  }

  /// Lists and decrypts every item, verifying the vault manifest and local
  /// head pin when atomic commits are enabled (#3617, #3703). Items that fail
  /// to decrypt or use a newer layout are counted in [unopenableCount] instead
  /// of being silently hidden. Returns how many items used this app's layout
  /// and how many opened.
  Future<({int supportedCount, int decryptedCount})> _fetchItems() async {
    final key = _key;
    final crypto = _crypto!;
    if (!_useAtomicCommits) {
      final stored = await _listItems();
      if (key == null || !identical(key, _key)) {
        return (supportedCount: 0, decryptedCount: 0);
      }
      return _applyDecryptedItems(crypto, key, stored);
    }

    final state = await _fetchState();
    if (key == null || !identical(key, _key)) {
      return (supportedCount: 0, decryptedCount: 0);
    }
    if (state == null) {
      _stored = null;
      _unopenableWithLoginPassword = false;
      _forget();
      await _deleteCachedSessionKey();
      return (supportedCount: 0, decryptedCount: 0);
    }

    final accountKey = _accountKey() ?? _lastAccountKey;
    final hasher = AccountCryptoVaultIntegrityHasher(crypto, key);
    final pinResult = accountKey == null
        ? const VaultIntegrityPinAbsent()
        : await _integrityPinStore.read(accountKey);
    if (!identical(key, _key)) {
      return (supportedCount: 0, decryptedCount: 0);
    }

    final verifiedState = await _verifyAndBootstrapState(
      hasher: hasher,
      state: state,
      pinResult: pinResult,
      accountKey: accountKey,
      key: key,
    );
    if (!identical(key, _key)) {
      return (supportedCount: 0, decryptedCount: 0);
    }
    return _applyDecryptedItems(crypto, key, verifiedState.items);
  }

  Future<VaultIntegrityState> _verifyAndBootstrapState({
    required VaultIntegrityHasher hasher,
    required VaultIntegrityState state,
    required VaultIntegrityPinReadResult pinResult,
    required String? accountKey,
    required SecureKey key,
    bool allowRetry = true,
  }) async {
    final check = verifyVaultIntegrity(
      hasher: hasher,
      state: state,
      pinResult: pinResult,
    );
    switch (check) {
      case VaultIntegrityVerified(manifest: final m, nextPin: final nextPin):
        _manifestCounter = m.counter;
        if (accountKey != null) {
          try {
            await _integrityPinStore.write(accountKey, nextPin);
          } on VaultIntegrityPinStorageException {
            _integrityAlert = VaultIntegrityAlert(
              kind: VaultIntegrityProblemKind.pinStorageError,
              servedCounter: m.counter,
              servedWrittenAt: m.writtenAt,
              candidatePin: nextPin,
            );
            return state;
          }
        }
        _integrityAlert = null;
        return state;
      case VaultIntegrityNeedsBootstrap():
        final manifest = VaultIntegrityCodec.buildManifest(
          hasher: hasher,
          counter: 1,
          writtenAtMillis: _now().toUtc().millisecondsSinceEpoch,
          items: state.items,
        );
        try {
          final committedCounter = await _commit(
            VaultIntegrityCommit(
              expectedCounter: 0,
              manifest: manifest.rawBytes,
            ),
          );
          if (!identical(key, _key)) return state;
          _manifestCounter = committedCounter;
          final nextPin = manifest.toPin();
          if (accountKey != null) {
            try {
              await _integrityPinStore.write(accountKey, nextPin);
            } on VaultIntegrityPinStorageException {
              _integrityAlert = VaultIntegrityAlert(
                kind: VaultIntegrityProblemKind.pinStorageError,
                servedCounter: committedCounter,
                servedWrittenAt: manifest.writtenAt,
                candidatePin: nextPin,
              );
              return state;
            }
          }
          _integrityAlert = null;
          return state;
        } on VaultCommitConflictException {
          if (!allowRetry || !identical(key, _key)) rethrow;
          final refreshed = await _fetchState();
          if (refreshed == null || !identical(key, _key)) return state;
          return _verifyAndBootstrapState(
            hasher: hasher,
            state: refreshed,
            pinResult: pinResult,
            accountKey: accountKey,
            key: key,
            allowRetry: false,
          );
        }
      case VaultIntegrityAlert():
        _integrityAlert = check;
        _manifestCounter = state.counter;
        // Never overwrite or lower the local pin on a failed check.
        return state;
    }
  }

  ({int supportedCount, int decryptedCount}) _applyDecryptedItems(
    AccountCrypto crypto,
    SecureKey key,
    List<VaultCiphertext> stored,
  ) {
    final items = <VaultItem>[];
    final rawById = <int, VaultCiphertext>{};
    var supportedCount = 0;
    var unopenable = 0;
    for (final item in stored) {
      rawById[item.id] = item;
      try {
        if (item.formatVersion != VaultItemData.formatVersion) {
          unopenable++;
          continue;
        }
        supportedCount++;
        final plaintext = crypto.decryptVaultItem(
          item.ciphertext,
          item.nonce,
          key,
          formatVersion: item.formatVersion,
          wrongKey: 'vault item ${item.id} does not open',
        );
        items.add(
          VaultItem(
            id: item.id,
            data: VaultItemData.decode(plaintext),
            etag: item.etag,
          ),
        );
      } catch (e) {
        unopenable++;
        debugPrint(
          '[vault_controller.dart] item ${item.id} could not open: $e',
        );
      }
    }
    _items = items;
    _rawItemsById = rawById;
    _unopenableCount = unopenable;
    _autofillRevision++;
    return (supportedCount: supportedCount, decryptedCount: items.length);
  }

  Future<void> _runForm(Future<void> Function() run) async {
    _busy = true;
    _formError = null;
    notifyListeners();
    try {
      await run();
    } catch (e) {
      _formError = e;
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  String? _currentSessionToken() {
    final listenable = _session;
    if (listenable is ValueListenable<String?>) return listenable.value;
    return AppSettings.instance.sessionToken;
  }

  Future<void> _adoptAndPersist(
    SecureKey key,
    List<VaultItem> items, {
    String? username,
    String? sessionToken,
    bool fromCache = false,
  }) async {
    _key?.dispose();
    _key = key;
    _keyHost = _activeHost();
    final effectiveUsername = username ?? _activeUsername();
    _keyPendingSignIn = sessionToken != null && !_isSignedIn();
    _keySessionToken = sessionToken ?? _currentSessionToken();
    _keyFromCache = fromCache;
    _items = items;
    _error = null;

    final host = _keyHost;
    if (_persist && !fromCache && host != null) {
      Uint8List? rawBytes;
      try {
        rawBytes = key.extractBytes();
        final payload = jsonEncode({
          'key': base64Encode(rawBytes),
          'username': ?effectiveUsername,
        });
        await _writeCache(vaultSessionCacheKey(host), payload);
      } catch (e) {
        debugPrint(
          '[vault_controller.dart] session key cache write failed: $e',
        );
      } finally {
        rawBytes?.fillRange(0, rawBytes.length, 0);
      }
    }
  }

  Future<void> _restoreFromCache({bool notify = true}) async {
    final host = _activeHost();
    if (!_persist || host == null || !_isSignedIn()) return;
    bool moved() => _activeHost() != host || !_isSignedIn();
    final cacheKey = vaultSessionCacheKey(host);
    final raw = await _readCache(cacheKey);
    if (raw == null || moved() || _key != null) return;
    try {
      final decoded = jsonDecode(raw);
      String? encodedKey;
      String? cachedUsername;
      if (decoded is Map) {
        encodedKey = decoded['key'] is String ? decoded['key'] as String : null;
        cachedUsername = decoded['username'] is String
            ? decoded['username'] as String
            : null;
      } else if (decoded is String) {
        encodedKey = decoded;
      }
      if (encodedKey == null || encodedKey.isEmpty) {
        await _deleteCache(cacheKey);
        return;
      }
      final currentUsername = _activeUsername();
      if (cachedUsername != null &&
          currentUsername != null &&
          cachedUsername != currentUsername) {
        await _deleteCache(cacheKey);
        return;
      }
      final crypto = await _cryptoLoaded();
      if (moved() || _key != null) return;
      final rawBytes = base64Decode(encodedKey);
      final SecureKey imported;
      try {
        imported = crypto.importVaultKey(rawBytes);
      } finally {
        rawBytes.fillRange(0, rawBytes.length, 0);
      }
      _key = imported;
      _keyHost = host;
      _keyPendingSignIn = false;
      _keySessionToken = _currentSessionToken();
      _keyFromCache = true;
      if (notify) notifyListeners();
    } catch (e) {
      debugPrint('[vault_controller.dart] cached vault key unreadable: $e');
      await _deleteCache(cacheKey);
    }
  }

  Future<void> _deleteCachedSessionKey({String? host}) async {
    if (!_persist) return;
    final target = host ?? _keyHost ?? _activeHost();
    if (target == null) return;
    try {
      await _deleteCache(vaultSessionCacheKey(target));
    } catch (e) {
      debugPrint('[vault_controller.dart] session key cache delete failed: $e');
    }
  }

  void _forget() {
    _key?.dispose();
    _key = null;
    _keyHost = null;
    _keySessionToken = null;
    _keyPendingSignIn = false;
    _keyFromCache = false;
    _items = const [];
    _rawItemsById = const {};
    _integrityAlert = null;
    _integrityBusy = false;
    _unopenableCount = 0;
    _manifestCounter = 0;
    _query = '';
    _folderId = null;
  }

  List<VaultItem> _sorted(VaultItemKind kind) =>
      [
        for (final item in _items)
          if (item.data.kind == kind) item,
      ]..sort(
        (a, b) =>
            a.data.name.toLowerCase().compareTo(b.data.name.toLowerCase()),
      );

  Future<AccountCrypto> _cryptoLoaded() async =>
      _crypto ??= await _loadCrypto();

  void _onEvent(FileEvent event) {
    if (event.kind == 'vault_changed' || event.kind == 'resync') {
      if (_checked) unawaited(load());
    }
  }

  void _onSessionChanged() {
    final signedIn = _isSignedIn();
    final currentHost = _activeHost();
    final currentToken = _currentSessionToken();
    if (signedIn && _key != null && _keyHost == currentHost) {
      if (_keyPendingSignIn &&
          (currentToken == _keySessionToken ||
              currentToken == cookieSessionMarker)) {
        _keyPendingSignIn = false;
        _keySessionToken = currentToken;
        return;
      }
      if (!_keyPendingSignIn &&
          currentToken != null &&
          currentToken == _keySessionToken) {
        return;
      }
    }

    final previousHost = _keyHost;
    final previousKey = _lastAccountKey;
    final currentKey = _accountKey();
    if (previousKey != null && (!signedIn || currentKey != previousKey)) {
      unawaited(_clearBiometricKey(previousKey));
    }
    if (!signedIn) {
      unawaited(_deleteCachedSessionKey(host: previousHost ?? currentHost));
    }
    _forget();
    _checked = false;
    _stored = null;
    _accountSalt = null;
    _unopenableWithLoginPassword = false;
    _error = null;
    _formError = null;
    _lastAccountKey = null;
    _biometricAvailable = false;
    _biometricEnabled = false;
    _biometricBusy = false;
    _biometricOfferDismissed = false;
    _biometricNotice = null;
    _shouldAutoPromptBiometric = false;
    notifyListeners();
    if (signedIn) {
      unawaited(_restoreFromCache());
    }
  }

  Future<void> _clearBiometricKey(String accountKey) async {
    try {
      await _biometricKeystore.deleteKey(accountKey);
    } catch (_) {
      // Best-effort cleanup; never block locking or session changes.
    }
    try {
      await _autofillCacheStore.delete(accountKey);
    } catch (_) {
      // Best-effort cleanup; never block locking or session changes.
    }
    try {
      await _autofillAppLinksStore.clearPendingForAccount(accountKey);
    } catch (_) {
      // Best-effort cleanup; never block locking or session changes.
    }
  }

  Future<void> _clearIntegrityPin(String accountKey) async {
    try {
      await _integrityPinStore.delete(accountKey);
    } catch (_) {
      // Best-effort cleanup; never block setup or start-over on a keystore
      // error.
    }
  }

  /// Drops a cached biometric key whose recorded fingerprint no longer matches
  /// the open vault key, such as after an empty vault was replaced elsewhere.
  Future<void> _pruneMismatchedBiometricKey(String? accountKey) async {
    final key = _key;
    final crypto = _crypto;
    if (!_biometricEnabled ||
        accountKey == null ||
        key == null ||
        crypto == null) {
      return;
    }
    final storedFp = await _biometricKeystore.readFingerprint(accountKey);
    final currentFp = crypto.vaultKeyFingerprint(key);
    if (storedFp == null || !listEquals(storedFp, currentFp)) {
      await _clearBiometricKey(accountKey);
      _biometricEnabled = false;
    }
  }

  /// Opens a restored vault: [password] over the stored salt, then a new
  /// password wrap under [loginPassword] and [accountSalt].
  Future<void> _unlockRestored(
    AccountCrypto crypto,
    WrappedVaultKey stored,
    Uint8List accountSalt,
    String password,
    String loginPassword,
  ) async {
    final opening = crypto.deriveAuthKeys(
      password,
      stored.byPassword.salt,
      stored.kdfParams,
    );
    final SecureKey key;
    try {
      key = crypto.unwrapVaultKey(
        stored.byPassword,
        opening.vaultWrapKey,
        wrongSecret: Errors.vaultWrongBackupPassword,
      );
    } finally {
      opening.dispose();
    }

    var opened = false;
    try {
      if (loginPassword.isEmpty) {
        throw const MessageException(Errors.vaultRewrapWrongPassword);
      }
      final wrapped = _wrapForLogin(
        crypto,
        key,
        stored,
        accountSalt,
        loginPassword,
      );
      try {
        await _replaceVaultKey(wrapped.wrapped, wrapped.authKey);
      } on ApiException catch (e) {
        if (e.statusCode == 403) {
          throw const MessageException(Errors.vaultRewrapWrongPassword);
        }
        rethrow;
      }
      _stored = wrapped.wrapped;
      _unopenableWithLoginPassword = false;
      _shouldAutoPromptBiometric = false;
      _biometricNotice = null;
      _biometricOfferDismissed = false;
      await _finishUnlock(key);
      await _pruneMismatchedBiometricKey(_accountKey());
      opened = true;
    } finally {
      if (!opened) key.dispose();
    }
  }

  /// [key] wrapped under [loginPassword] over [accountSalt], keeping the
  /// stored phrase wrap. The auth key is the one the account signs in with,
  /// derived at [kdfParams], which is the same run when [next] has that cost.
  ({WrappedVaultKey wrapped, String authKey}) _wrapForLogin(
    AccountCrypto crypto,
    SecureKey key,
    WrappedVaultKey stored,
    Uint8List accountSalt,
    String loginPassword,
  ) {
    final next = stored.kdfParams.atLeast(kdfParams);
    final wrapKeys = crypto.deriveAuthKeys(loginPassword, accountSalt, next);
    try {
      final sameCost =
          next.opsLimit == kdfParams.opsLimit &&
          next.memLimit == kdfParams.memLimit;
      final authKeys = sameCost
          ? wrapKeys
          : crypto.deriveAuthKeys(loginPassword, accountSalt, kdfParams);
      try {
        return (
          wrapped: WrappedVaultKey(
            byPassword: crypto.wrapVaultKey(
              key,
              wrapKeys.vaultWrapKey,
              accountSalt,
            ),
            byPhrase: stored.byPhrase,
            kdfParams: next,
          ),
          authKey: authKeys.authKey,
        );
      } finally {
        if (!identical(authKeys, wrapKeys)) authKeys.dispose();
      }
    } finally {
      wrapKeys.dispose();
    }
  }

  /// Takes ownership of [key], caches it for the session, and reads the items,
  /// as [unlock] does once the key is open. A failed read is [error]; the
  /// vault stays open.
  Future<({int supportedCount, int decryptedCount})> _finishUnlock(
    SecureKey key,
  ) async {
    await _adoptAndPersist(key, const []);
    try {
      final counts = await _fetchItems();
      await syncPendingAndroidAppLinks();
      return counts;
    } catch (e) {
      _error = e;
      return (supportedCount: 0, decryptedCount: 0);
    }
  }

  static String? _currentAccountKey() => vaultBiometricAccountKey(
    host: AppSettings.instance.activeHost,
    username: AppSettings.instance.username,
  );

  /// The signed-in account's auth salt, which the vault key's password wrap
  /// and the re-confirming auth key are derived over. Refused as
  /// `AuthSecret.resolve` refuses a re-confirmation: [Errors.quarkTooOld]
  /// from a Quark without auth keys, [Errors.accountTooOld] for an account
  /// with none yet. That derives only the auth key, and setup needs the wrap
  /// key from the same Argon2id run, so the salt is asked for here.
  static Future<Uint8List> _accountAuthSalt() async {
    final username =
        AppSettings.instance.username ??
        (await AuthService.checkStatus()).username;
    if (username == null) throw const UnauthorizedException();
    final answer = await AuthService.fetchAuthSalt(username);
    if (answer == null || answer.legacyRecovery == null) {
      throw const MessageException(Errors.quarkTooOld);
    }
    if (answer.legacy) throw const MessageException(Errors.accountTooOld);
    return answer.salt;
  }
}
