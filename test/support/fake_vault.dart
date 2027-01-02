// cspell:ignore rewrap
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:quark/controllers/vault_controller.dart';
import 'package:quark/models/account_keys.dart';
import 'package:quark/models/vault_item.dart';
import 'package:quark/models/vault_key.dart';
import 'package:quark/services/account_crypto.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/services/vault_autofill_app_links.dart';
import 'package:quark/services/vault_autofill_cache.dart';
import 'package:quark/services/vault_biometric_keystore.dart';
import 'package:quark/services/vault_integrity.dart';
import 'package:quark/services/vault_integrity_pin_store.dart';
import 'package:quark/services/vault_service.dart';
import 'package:quark/utils/error_text.dart';

import 'fake_vault_integrity_pin_store.dart';

/// Argon2id's floor, so a vault test spends its time on logic.
const cheapKdf = KdfParams(opsLimit: 1, memLimit: 8192);

/// The auth salt a [FakeVault]'s controllers wrap under.
final Uint8List fakeVaultSalt = Uint8List.fromList(List.generate(16, (i) => i));

/// The auth key the app sends for [password] over [fakeVaultSalt] at
/// [params], as the Quark stores it for the account.
String fakeLoginAuthKey(
  AccountCrypto crypto,
  String password, {
  KdfParams params = cheapKdf,
}) {
  final keys = crypto.deriveAuthKeys(password, fakeVaultSalt, params);
  keys.dispose();
  return keys.authKey;
}

/// The Quark's vault routes (#3459), in memory: it stores what it is sent and
/// knows nothing else.
class FakeVault {
  /// The stored wrapped key; null for an account with no vault.
  WrappedVaultKey? key;

  /// The stored items by id.
  final items = <int, VaultCiphertext>{};

  /// The stored opaque manifest bytes, or null before the first commit.
  Uint8List? manifest;

  /// The stored compare-and-swap manifest counter.
  int manifestCounter = 0;

  int _nextId = 1;
  int _nextRevision = 1;

  /// Every `If-Match` header sent to [updateItem], in call order.
  final receivedIfMatch = <String?>[];

  /// Every body a controller sent, as JSON, to check none is plaintext.
  final sent = <String>[];

  /// Makes `GET /vault/key` fail with this status when set.
  int? failKeyWith;

  /// `GET /vault/key`.
  Future<WrappedVaultKey?> fetchKey() async {
    if (failKeyWith case final status?) throw ApiException(status);
    return key;
  }

  /// The auth key of the account's login password, which `PUT /vault/key`
  /// re-confirms (#3461). Null takes any.
  String? loginAuthKey;

  /// The recovery key expected when `PUT /vault/key` carries a `recoveryKey`
  /// (#3530). Null takes any.
  String? expectedRecoveryKey;

  /// `PUT /vault/key`: the body as the Quark gets it, the wraps beside the
  /// re-confirming `password`. A wrong one is a 403 and nothing is stored;
  /// a wrong `recoveryKey` throws [MessageException] with
  /// [Errors.wrongRecoveryPhrase].
  Future<void> putKey(
    WrappedVaultKey k,
    String authKey, {
    String? recoveryKey,
  }) async {
    sent.add(
      jsonEncode({
        ...k.toJson(),
        'password': authKey,
        'recoveryKey': ?recoveryKey,
      }),
    );
    if (loginAuthKey != null && authKey != loginAuthKey) {
      throw const ApiException(403);
    }
    if (expectedRecoveryKey != null &&
        recoveryKey != null &&
        recoveryKey != expectedRecoveryKey) {
      throw const MessageException(Errors.wrongRecoveryPhrase);
    }
    if (key != null) throw const ApiException(409);
    key = k;
  }

  /// `PUT /auth/password` for a vault wrapped again under the sign-in
  /// password: the body is the wrap plus `password` and `newAuthKey`, never
  /// the vault key itself. A [loginAuthKey] that does not match is a 403 and
  /// the stored key is left as it was.
  Future<void> rewrapKey(WrappedVaultKey k, String authKey) async {
    sent.add(
      jsonEncode({
        'password': authKey,
        'newAuthKey': authKey,
        'vaultKey': k.toJson(),
      }),
    );
    if (loginAuthKey != null && authKey != loginAuthKey) {
      throw const ApiException(403);
    }
    key = k;
  }

  /// `DELETE /vault`, which re-confirms [loginAuthKey] as `PUT /vault/key`
  /// does (#3615). A wrong one is a 403 and nothing is deleted.
  Future<void> deleteVault(String authKey) async {
    if (loginAuthKey != null && authKey != loginAuthKey) {
      throw const ApiException(403);
    }
    key = null;
    items.clear();
    manifest = null;
    manifestCounter = 0;
  }

  /// `GET /vault/state`.
  Future<VaultIntegrityState?> fetchState() async {
    if (key == null) return null;
    return VaultIntegrityState(
      counter: manifestCounter,
      manifest: manifest == null ? null : Uint8List.fromList(manifest!),
      items: await listItems(),
    );
  }

  /// `POST /vault/commit`.
  Future<int> commit(VaultIntegrityCommit req) async {
    sent.add(jsonEncode(req.toJson()));
    if (key == null) throw const ApiException(409);
    if (req.expectedCounter != manifestCounter) {
      throw VaultCommitConflictException(serverCounter: manifestCounter);
    }
    for (final item in req.put) {
      items[item.id] = VaultCiphertext(
        id: item.id,
        ciphertext: Uint8List.fromList(item.ciphertext),
        nonce: Uint8List.fromList(item.nonce),
        formatVersion: item.formatVersion,
        etag: '"v${_nextRevision++}"',
      );
    }
    for (final id in req.delete) {
      items.remove(id);
    }
    manifest = Uint8List.fromList(req.manifest);
    manifestCounter = req.expectedCounter + 1;
    return manifestCounter;
  }

  /// `GET /vault/items`.
  Future<List<VaultCiphertext>> listItems() async => [
    for (final item in items.values)
      VaultCiphertext(
        id: item.id,
        ciphertext: item.ciphertext,
        nonce: item.nonce,
        formatVersion: item.formatVersion,
      ),
  ];

  /// `POST /vault/items`.
  Future<VaultCiphertext> createItem(VaultCiphertext item) async {
    sent.add(jsonEncode(item.toJson()));
    final stored = VaultCiphertext(
      id: _nextId++,
      ciphertext: item.ciphertext,
      nonce: item.nonce,
      formatVersion: item.formatVersion,
      etag: '"v${_nextRevision++}"',
    );
    items[stored.id] = stored;
    return stored;
  }

  /// `PUT /vault/items/:id`.
  Future<VaultCiphertext> updateItem(
    int id,
    VaultCiphertext item, {
    String? ifMatch,
  }) async {
    sent.add(jsonEncode(item.toJson()));
    receivedIfMatch.add(ifMatch);
    final existing = items[id];
    if (existing == null) throw const ApiException(404);
    if (ifMatch != null &&
        ifMatch.isNotEmpty &&
        ifMatch != '*' &&
        ifMatch != existing.etag) {
      throw const ApiException(412);
    }
    final stored = VaultCiphertext(
      id: id,
      ciphertext: item.ciphertext,
      nonce: item.nonce,
      formatVersion: item.formatVersion,
      etag: '"v${_nextRevision++}"',
    );
    items[id] = stored;
    return stored;
  }

  /// `DELETE /vault/items/:id`.
  Future<void> deleteItem(int id) async => items.remove(id);

  /// A controller over this vault, on real libsodium ([crypto]) at
  /// [cheapKdf]. The caller disposes it.
  VaultController controller(
    AccountCrypto crypto, {
    Stream<FileEvent> events = const Stream.empty(),
    Listenable? session,
    Listenable? host,
    KdfParams kdfParams = cheapKdf,
    Future<Uint8List> Function()? authSalt,
    VaultBiometricKeystore? biometricKeystore,
    VaultAutofillCacheStore? autofillCacheStore,
    VaultAutofillAppLinksStore? autofillAppLinksStore,
    VaultIntegrityPinStore? integrityPinStore,
    Future<String?> Function(String key)? readCache,
    Future<void> Function(String key, String value)? writeCache,
    Future<void> Function(String key)? deleteCache,
    String? Function()? activeHost,
    String? Function()? activeUsername,
    bool persist = false,
    DateTime Function()? now,
    bool useAtomicCommits = true,
    String? Function()? accountKey,
    bool Function()? isSignedIn,
  }) => VaultController(
    loadCrypto: () async => crypto,
    fetchKey: fetchKey,
    putKey: putKey,
    deleteVault: deleteVault,
    replaceVaultKey: rewrapKey,
    listItems: listItems,
    createItem: createItem,
    updateItem: updateItem,
    deleteItem: deleteItem,
    fetchState: fetchState,
    commit: commit,
    integrityPinStore: integrityPinStore ?? FakeVaultIntegrityPinStore(),
    now: now,
    useAtomicCommits: useAtomicCommits,
    authSalt: authSalt ?? () async => fakeVaultSalt,
    biometricKeystore: biometricKeystore,
    autofillCacheStore: autofillCacheStore,
    autofillAppLinksStore: autofillAppLinksStore,
    readCache: readCache,
    writeCache: writeCache,
    deleteCache: deleteCache,
    activeHost: activeHost ?? () => 'https://quark.local',
    activeUsername: activeUsername ?? () => 'ada',
    persist: persist,
    accountKey:
        accountKey ??
        () => vaultBiometricAccountKey(
          host: 'https://quark.local',
          username: 'ada',
        ),
    isSignedIn: isSignedIn,
    events: events,
    session: session,
    host: host,
    kdfParams: kdfParams,
  );
}

/// In-memory [VaultAutofillCacheStore] recording writes, clears, and deletions.
class MemoryVaultAutofillCacheStore implements VaultAutofillCacheStore {
  /// Stored encrypted cache payloads keyed by account key.
  final Map<String, String> files = {};

  /// Number of calls to [write].
  int writes = 0;

  /// Number of calls to [clear].
  int clears = 0;

  /// Account keys passed to [delete], in order.
  final List<String> deletedKeys = [];

  @override
  Future<void> write(String accountKey, String contents) async {
    writes++;
    files
      ..clear()
      ..[accountKey] = contents;
  }

  @override
  Future<String?> read(String accountKey) async => files[accountKey];

  @override
  Future<void> delete(String accountKey) async {
    deletedKeys.add(accountKey);
    files.remove(accountKey);
  }

  @override
  Future<void> clear() async {
    clears++;
    files.clear();
  }

  /// Decodes the sole stored cache file as JSON.
  Map<String, dynamic> onlyJson() {
    if (files.length != 1) {
      throw StateError('expected 1 cached file, found ${files.length}');
    }
    return jsonDecode(files.values.single) as Map<String, dynamic>;
  }
}
