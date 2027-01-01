import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:quark/controllers/vault_autofill_controller.dart';
import 'package:quark/controllers/vault_controller.dart';
import 'package:quark/models/vault_item.dart';
import 'package:quark/models/vault_key.dart';
import 'package:quark/services/account_crypto.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/auth_service.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/services/vault_autofill_cache.dart';
import 'package:quark/services/vault_autofill_save.dart';
import 'package:quark/services/vault_integrity.dart';
import 'package:quark/services/vault_integrity_pin_store.dart';
import 'package:quark/services/vault_service.dart';
import 'package:quark/utils/connection_error.dart';
import 'package:quark/utils/error_text.dart';
import 'package:sodium/sodium_sumo.dart' show SecureKey;

/// Handles "save a new login" requests bridged from Android's
/// `AutofillSaveActivity` into Dart's existing vault crypto, item creation
/// (`POST /api/v1/vault/items`), and shared ciphertext cache (#3602).
///
/// Works in both modes:
/// - **Foreground / live app**: started by `_startServices()` in `lib/main.dart`,
///   reusing `VaultController.instance` when unlocked and refreshing
///   `VaultAutofillController.instance`.
/// - **Headless background engine**: started by `vaultAutofillSaveBackgroundMain`
///   when Quark is closed, using `AccountCrypto`, `VaultService.createItem`,
///   and the context-safe `VaultAutofillCacheStore` without launching any UI.
///
/// Security invariants:
/// - Requires either a freshly unwrapped biometric vault key (verified against
///   the local keystore fingerprint AND existing server items so a replaced
///   vault is never written with a stale key) or a valid Quark password that
///   opens the account's stored wrap.
/// - Sends only XChaCha20-Poly1305 ciphertext, nonce, and `formatVersion: 1`
///   through the existing `POST /api/v1/vault/items` endpoint.
/// - Disposes `SecureKey` and wipes raw key bytes in `finally`.
/// - Never logs passwords, usernames, URLs, or vault keys.
class VaultAutofillSaveController {
  /// Builds a controller. Every collaborator defaults to the real app service
  /// and is injectable for unit tests.
  VaultAutofillSaveController({
    VaultAutofillSaveBridge? bridge,
    Future<AccountCrypto> Function()? loadCrypto,
    Future<VaultAutofillAccount?> Function()? account,
    Future<WrappedVaultKey?> Function()? fetchKey,
    Future<Uint8List> Function()? authSalt,
    Future<VaultCiphertext> Function(VaultCiphertext item)? createItem,
    Future<List<VaultCiphertext>> Function()? listItems,
    Future<VaultIntegrityState?> Function()? fetchState,
    Future<int> Function(VaultIntegrityCommit commit)? commit,
    VaultIntegrityPinStore? integrityPinStore,
    bool? useAtomicCommits,
    VaultAutofillCacheStore? cacheStore,
    Future<Uint8List?> Function(String accountKey)? readKeystoreFingerprint,
    Future<void> Function(String accountKey)? deleteKeystoreKey,
    VaultController? vaultController,
    Future<void> Function()? refreshAutofillCache,
    DateTime Function()? now,
    bool? enabled,
  }) : _bridge = bridge ?? vaultAutofillSaveBridge,
       _loadCrypto = loadCrypto ?? AccountCrypto.load,
       _account = account ?? _signedInAccount,
       _fetchKey = fetchKey ?? VaultService.fetchKey,
       _authSalt = authSalt ?? _accountAuthSalt,
       _createItem = createItem ?? VaultService.createItem,
       _listItems = listItems ?? VaultService.listItems,
       _fetchState = fetchState ?? VaultService.fetchState,
       _commit = commit ?? VaultService.commit,
       _integrityPinStore = integrityPinStore ?? vaultIntegrityPinStore,
       _useAtomicCommits =
           useAtomicCommits ??
           (fetchState != null ||
               commit != null ||
               (createItem == null && listItems == null)),
       _cacheStore =
           cacheStore ??
           createVaultAutofillSaveCacheStore(bridge ?? vaultAutofillSaveBridge),
       _readKeystoreFingerprint =
           readKeystoreFingerprint ??
           (bridge ?? vaultAutofillSaveBridge).readKeystoreFingerprint,
       _deleteKeystoreKey =
           deleteKeystoreKey ??
           (bridge ?? vaultAutofillSaveBridge).deleteKeystoreKey,
       _vaultController = vaultController,
       _refreshAutofillCache = refreshAutofillCache,
       _now = now ?? DateTime.now,
       _enabled =
           enabled ??
           (!kIsWeb && defaultTargetPlatform == TargetPlatform.android);

  /// The live app's save controller, started once at launch in `lib/main.dart`.
  static final VaultAutofillSaveController instance =
      VaultAutofillSaveController();

  final VaultAutofillSaveBridge _bridge;
  final Future<AccountCrypto> Function() _loadCrypto;
  final Future<VaultAutofillAccount?> Function() _account;
  final Future<WrappedVaultKey?> Function() _fetchKey;
  final Future<Uint8List> Function() _authSalt;
  final Future<VaultCiphertext> Function(VaultCiphertext item) _createItem;
  final Future<List<VaultCiphertext>> Function() _listItems;
  final Future<VaultIntegrityState?> Function() _fetchState;
  final Future<int> Function(VaultIntegrityCommit commit) _commit;
  final VaultIntegrityPinStore _integrityPinStore;
  final bool _useAtomicCommits;
  final VaultAutofillCacheStore _cacheStore;
  final Future<Uint8List?> Function(String accountKey) _readKeystoreFingerprint;
  final Future<void> Function(String accountKey) _deleteKeystoreKey;
  final DateTime Function() _now;
  final bool _enabled;

  VaultController? _vaultController;
  Future<void> Function()? _refreshAutofillCache;
  bool _started = false;

  /// Registers this controller on the `org.autobutler/vault_autofill_save`
  /// channel and tells Android the live app is ready to receive save requests.
  void start({VaultController? vault, VaultAutofillController? autofill}) {
    if (!_enabled || _started) return;
    _started = true;
    _vaultController = vault ?? _vaultController;
    if (autofill != null) {
      _refreshAutofillCache = autofill.refresh;
    }
    _bridge.registerHandler(onSave: handleSave, onCheckStatus: checkStatus);
    unawaited(_bridge.markReady());
  }

  /// Starts a headless save controller for `vaultAutofillSaveBackgroundMain`
  /// when Quark is closed (#3602).
  static VaultAutofillSaveController startHeadless() {
    final controller = VaultAutofillSaveController();
    controller.start();
    return controller;
  }

  /// Unregisters the channel handler.
  void dispose() {
    if (!_started) return;
    _started = false;
    _bridge.unregisterHandler();
  }

  /// Lightweight signed-in and vault-existence check for
  /// `AutofillSaveActivity` when the foreground app is already alive.
  Future<VaultAutofillAccountStatus> checkStatus() async {
    try {
      final signedIn = await _account();
      if (signedIn == null) return VaultAutofillAccountStatus.signedOut;
      final liveVault = _vaultController;
      if (liveVault != null) {
        if (liveVault.status == VaultStatus.noVault) {
          return VaultAutofillAccountStatus.noVault;
        }
        if (liveVault.status == VaultStatus.locked ||
            liveVault.status == VaultStatus.unlocked) {
          return VaultAutofillAccountStatus.ready;
        }
      }
      final key = await _fetchKey();
      return key == null
          ? VaultAutofillAccountStatus.noVault
          : VaultAutofillAccountStatus.ready;
    } on UnauthorizedException {
      return VaultAutofillAccountStatus.signedOut;
    } on ApiException catch (e) {
      if (e.statusCode == 401) return VaultAutofillAccountStatus.signedOut;
      return VaultAutofillAccountStatus.ready;
    } catch (_) {
      return VaultAutofillAccountStatus.ready;
    }
  }

  /// Verifies the user's unlock proof, encrypts the new login as Plaintext
  /// Layout 1 via `AccountCrypto`, uploads it via `POST /api/v1/vault/items`,
  /// and refreshes the shared autofill ciphertext cache.
  Future<VaultAutofillSaveResult> handleSave(
    VaultAutofillSaveRequest request,
  ) async {
    try {
      final signedIn = await _account();
      if (signedIn == null) {
        return const VaultAutofillSaveFailure(
          VaultAutofillSaveErrorCode.signedOut,
          Errors.vaultAutofillSaveSignedOut,
        );
      }
      final activeAccountKey = VaultAutofillCache.accountKey(
        host: signedIn.host,
        username: signedIn.username,
      );
      if (activeAccountKey == null) {
        return const VaultAutofillSaveFailure(
          VaultAutofillSaveErrorCode.signedOut,
          Errors.vaultAutofillSaveSignedOut,
        );
      }

      final storedKey = await _fetchKey();
      if (storedKey == null) {
        return const VaultAutofillSaveFailure(
          VaultAutofillSaveErrorCode.noVault,
          Errors.vaultAutofillSaveNoVault,
        );
      }

      final crypto = await _loadCrypto();
      SecureKey? vaultKey;
      List<VaultCiphertext>? existingItems;
      VaultIntegrityState? prefetchedState;
      try {
        switch (request.authMode) {
          case VaultAutofillSaveAuthMode.biometric:
            final rawKey = request.vaultKey;
            if (request.accountKey != activeAccountKey ||
                rawKey == null ||
                rawKey.length != 32) {
              return const VaultAutofillSaveFailure(
                VaultAutofillSaveErrorCode.biometricStale,
                Errors.vaultBiometricStale,
              );
            }
            try {
              vaultKey = crypto.importVaultKey(rawKey);
            } catch (_) {
              await _clearStaleBiometric(activeAccountKey);
              return const VaultAutofillSaveFailure(
                VaultAutofillSaveErrorCode.biometricStale,
                Errors.vaultBiometricStale,
              );
            }
            final fingerprint = crypto.vaultKeyFingerprint(vaultKey);
            final storedFp = await _readKeystoreFingerprint(activeAccountKey);
            if (storedFp == null || !listEquals(fingerprint, storedFp)) {
              await _clearStaleBiometric(activeAccountKey);
              return const VaultAutofillSaveFailure(
                VaultAutofillSaveErrorCode.biometricStale,
                Errors.vaultBiometricStale,
              );
            }

            // Guard against encrypting a new item under a stale cached key
            // after the vault was replaced on another device (#3706).
            if (_useAtomicCommits) {
              prefetchedState = await _fetchState();
              if (prefetchedState == null) {
                return const VaultAutofillSaveFailure(
                  VaultAutofillSaveErrorCode.noVault,
                  Errors.vaultAutofillSaveNoVault,
                );
              }
              existingItems = prefetchedState.items;
            } else {
              existingItems = await _listItems();
            }
            if (_isKeyStaleForItems(existingItems, vaultKey, crypto)) {
              await _clearStaleBiometric(activeAccountKey);
              return const VaultAutofillSaveFailure(
                VaultAutofillSaveErrorCode.biometricStale,
                Errors.vaultBiometricStale,
              );
            }

          case VaultAutofillSaveAuthMode.password:
            final accountPassword = request.accountPassword ?? '';
            if (accountPassword.isEmpty) {
              return const VaultAutofillSaveFailure(
                VaultAutofillSaveErrorCode.wrongPassword,
                Errors.vaultWrongPassword,
              );
            }
            final salt = await _authSalt();
            if (!listEquals(storedKey.byPassword.salt, salt)) {
              return const VaultAutofillSaveFailure(
                VaultAutofillSaveErrorCode.restoredVault,
                Errors.vaultAutofillSaveRestoredVault,
              );
            }
            final derived = crypto.deriveAuthKeys(
              accountPassword,
              storedKey.byPassword.salt,
              storedKey.kdfParams,
            );
            try {
              vaultKey = crypto.unwrapVaultKey(
                storedKey.byPassword,
                derived.vaultWrapKey,
                wrongSecret: Errors.vaultWrongPassword,
              );
            } on MessageException {
              return const VaultAutofillSaveFailure(
                VaultAutofillSaveErrorCode.wrongPassword,
                Errors.vaultWrongPassword,
              );
            } finally {
              derived.dispose();
            }
        }

        final itemData = request.toVaultItemData();
        final int savedId;
        VaultCiphertext? createdItem;
        VaultIntegrityState? committedState;

        final liveVault = _vaultController;
        if (liveVault != null && liveVault.writesPaused) {
          return const VaultAutofillSaveFailure(
            VaultAutofillSaveErrorCode.failed,
            Errors.vaultWritesPaused,
          );
        }
        if (liveVault != null && liveVault.status == VaultStatus.unlocked) {
          savedId = await liveVault.save(itemData);
        } else if (_useAtomicCommits) {
          final committed = await _commitAtomicSave(
            accountKey: activeAccountKey,
            itemData: itemData,
            vaultKey: vaultKey,
            crypto: crypto,
            initialState: prefetchedState,
          );
          savedId = committed.id;
          committedState = committed.state;
        } else {
          final sealed = crypto.encryptVaultItem(
            itemData.encode(),
            vaultKey,
            formatVersion: VaultItemData.formatVersion,
          );
          final created = await _createItem(
            VaultCiphertext(ciphertext: sealed.ciphertext, nonce: sealed.nonce),
          );
          createdItem = created;
          savedId = created.id;
        }

        await _updateSharedCache(
          account: signedIn,
          accountKey: activeAccountKey,
          vaultKey: vaultKey,
          crypto: crypto,
          previousItems: existingItems,
          createdItem: createdItem,
          committedState: committedState,
        );

        return VaultAutofillSaveSuccess(savedId);
      } finally {
        vaultKey?.dispose();
      }
    } on UnauthorizedException {
      return const VaultAutofillSaveFailure(
        VaultAutofillSaveErrorCode.signedOut,
        Errors.vaultAutofillSaveSessionExpired,
      );
    } on ApiException catch (e) {
      if (e.statusCode == 401) {
        return const VaultAutofillSaveFailure(
          VaultAutofillSaveErrorCode.signedOut,
          Errors.vaultAutofillSaveSessionExpired,
        );
      }
      return VaultAutofillSaveFailure(
        VaultAutofillSaveErrorCode.failed,
        Errors.vault(e, 'save the login'),
      );
    } catch (e) {
      if (isQuarkUnreachableError(e)) {
        return const VaultAutofillSaveFailure(
          VaultAutofillSaveErrorCode.offline,
          Errors.vaultAutofillSaveOffline,
        );
      }
      debugPrint(
        '[vault_autofill_save_controller.dart] save failed: ${e.runtimeType}',
      );
      return VaultAutofillSaveFailure(
        VaultAutofillSaveErrorCode.failed,
        Errors.vault(e, 'save the login'),
      );
    } finally {
      request.wipe();
    }
  }

  /// Returns true when the server holds at least one version-1 item and none
  /// of them decrypt under [vaultKey], indicating the vault was replaced on
  /// another device.
  static bool _isKeyStaleForItems(
    List<VaultCiphertext> items,
    SecureKey vaultKey,
    AccountCrypto crypto,
  ) {
    var supportedCount = 0;
    for (final item in items) {
      if (item.formatVersion != VaultItemData.formatVersion) continue;
      supportedCount++;
      try {
        crypto.decryptVaultItem(
          item.ciphertext,
          item.nonce,
          vaultKey,
          formatVersion: item.formatVersion,
          wrongKey: 'stale',
        );
        return false;
      } catch (_) {
        // Keep checking other items in case one item was corrupted.
      }
    }
    return supportedCount > 0;
  }

  Future<void> _clearStaleBiometric(String accountKey) async {
    try {
      await _deleteKeystoreKey(accountKey);
    } catch (_) {
      // Best-effort cleanup.
    }
    try {
      await _cacheStore.delete(accountKey);
    } catch (_) {
      // Best-effort cleanup.
    }
  }

  static const int _maxCommitRetries = 3;

  Future<({int id, VaultIntegrityState state})> _commitAtomicSave({
    required String accountKey,
    required VaultItemData itemData,
    required SecureKey vaultKey,
    required AccountCrypto crypto,
    VaultIntegrityState? initialState,
  }) async {
    final hasher = AccountCryptoVaultIntegrityHasher(crypto, vaultKey);
    final sealed = crypto.encryptVaultItem(
      itemData.encode(),
      vaultKey,
      formatVersion: VaultItemData.formatVersion,
    );

    for (var attempt = 0; attempt <= _maxCommitRetries; attempt++) {
      final currentState = (attempt == 0 && initialState != null)
          ? initialState
          : await _fetchState();
      if (currentState == null) {
        throw const ApiException(409, 'save the login');
      }
      final pinResult = await _integrityPinStore.read(accountKey);
      final check = verifyVaultIntegrity(
        hasher: hasher,
        state: currentState,
        pinResult: pinResult,
      );
      final int expectedCounter;
      switch (check) {
        case VaultIntegrityAlert():
          // Never sign or commit over a rolled-back, forked, replaced, or
          // tampered vault (#5486).
          try {
            await _cacheStore.delete(accountKey);
          } catch (_) {
            // Best-effort cache wipe.
          }
          throw const MessageException(Errors.vaultWritesPaused);
        case VaultIntegrityNeedsBootstrap():
          expectedCounter = 0;
        case VaultIntegrityVerified(manifest: final m, nextPin: final nextPin):
          expectedCounter = m.counter;
          await _integrityPinStore.write(accountKey, nextPin);
      }

      final takenIds = {for (final item in currentState.items) item.id};
      final newId = _nextRandomItemId(crypto, takenIds);
      final newItem = VaultCiphertext(
        id: newId,
        ciphertext: sealed.ciphertext,
        nonce: sealed.nonce,
      );
      final nextItems = [...currentState.items, newItem];
      final manifest = VaultIntegrityCodec.buildManifest(
        hasher: hasher,
        counter: expectedCounter + 1,
        writtenAtMillis: _now().toUtc().millisecondsSinceEpoch,
        items: nextItems,
      );
      try {
        final committedCounter = await _commit(
          VaultIntegrityCommit(
            expectedCounter: expectedCounter,
            manifest: manifest.rawBytes,
            put: [newItem],
          ),
        );
        await _integrityPinStore.write(accountKey, manifest.toPin());
        return (
          id: newId,
          state: VaultIntegrityState(
            counter: committedCounter,
            manifest: manifest.rawBytes,
            items: nextItems,
          ),
        );
      } on VaultCommitConflictException {
        if (attempt >= _maxCommitRetries) {
          throw const MessageException(Errors.vaultItemChanged);
        }
      }
    }
    throw const MessageException(Errors.vaultItemChanged);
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

  /// Refreshes the shared autofill ciphertext cache when biometric unlock is
  /// enabled for [accountKey] so the newly saved login is immediately
  /// available offline for autofill.
  Future<void> _updateSharedCache({
    required VaultAutofillAccount account,
    required String accountKey,
    required SecureKey vaultKey,
    required AccountCrypto crypto,
    required List<VaultCiphertext>? previousItems,
    required VaultCiphertext? createdItem,
    VaultIntegrityState? committedState,
  }) async {
    final liveRefresh = _refreshAutofillCache;
    if (liveRefresh != null) {
      try {
        await liveRefresh();
        return;
      } catch (_) {
        // Fall through to direct cache update if the live refresh failed.
      }
    }

    try {
      final storedFp = await _readKeystoreFingerprint(accountKey);
      if (storedFp == null) return;
      final currentFp = crypto.vaultKeyFingerprint(vaultKey);
      if (!listEquals(storedFp, currentFp)) return;

      if (committedState != null) {
        final payload = VaultAutofillCache.encode(
          host: account.host,
          username: account.username,
          keyFingerprint: currentFp,
          counter: committedState.counter,
          manifest: committedState.manifest,
          items: committedState.items,
          syncedAt: _now().toUtc(),
        );
        await _cacheStore.write(accountKey, payload);
        return;
      }

      List<VaultCiphertext> items;
      try {
        items = await _listItems();
      } catch (_) {
        if (createdItem == null) return;
        final existingRaw = await _cacheStore.read(accountKey);
        final decoded = existingRaw == null
            ? null
            : VaultAutofillCache.decode(existingRaw);
        final base = decoded?.items ?? previousItems ?? const [];
        items = [
          for (final item in base)
            if (item.id != createdItem.id) item,
          createdItem,
        ];
      }

      final payload = VaultAutofillCache.encode(
        host: account.host,
        username: account.username,
        keyFingerprint: currentFp,
        items: items,
        syncedAt: _now().toUtc(),
      );
      await _cacheStore.write(accountKey, payload);
    } catch (e) {
      debugPrint(
        '[vault_autofill_save_controller.dart] cache refresh skipped: '
        '${e.runtimeType}',
      );
    }
  }

  static Future<VaultAutofillAccount?> _signedInAccount() async {
    final settings = AppSettings.instance;
    final host = settings.activeHost;
    if (host == null || settings.sessionToken == null) return null;
    final username =
        settings.username ?? (await AuthService.checkStatus()).username;
    return username == null ? null : (host: host, username: username);
  }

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
