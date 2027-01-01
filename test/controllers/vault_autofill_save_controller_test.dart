import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:quark/controllers/vault_autofill_controller.dart';
import 'package:quark/controllers/vault_autofill_save_controller.dart';
import 'package:quark/controllers/vault_controller.dart';
import 'package:quark/models/vault_item.dart';
import 'package:quark/services/account_crypto.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/services/vault_autofill_cache.dart';
import 'package:quark/services/vault_autofill_save.dart';
import 'package:quark/utils/error_text.dart';

import '../support/fake_vault.dart';
import '../support/fake_vault_biometric_keystore.dart';
import '../support/fake_vault_integrity_pin_store.dart';

const _accountPassword = 'correct horse battery staple';
const _sampleDigestColon =
    '14:6D:E9:83:C5:73:06:50:D8:EE:B9:95:2F:34:FC:64:'
    '16:A0:83:42:E6:1D:BE:A8:8A:04:96:B2:3F:CF:44:E5';

class _FakeSaveBridge implements VaultAutofillSaveBridge {
  Future<VaultAutofillSaveResult> Function(VaultAutofillSaveRequest)? onSave;
  Future<VaultAutofillAccountStatus> Function()? onCheckStatus;
  bool markedReady = false;
  final Map<String, Uint8List> fingerprints = {};
  final List<String> deletedKeys = [];

  @override
  void registerHandler({
    required Future<VaultAutofillSaveResult> Function(
      VaultAutofillSaveRequest request,
    )
    onSave,
    required Future<VaultAutofillAccountStatus> Function() onCheckStatus,
  }) {
    this.onSave = onSave;
    this.onCheckStatus = onCheckStatus;
  }

  @override
  Future<void> markReady() async => markedReady = true;

  @override
  Future<String?> cacheDirectory({bool create = false}) async => null;

  @override
  Future<Uint8List?> readKeystoreFingerprint(String accountKey) async =>
      fingerprints[accountKey];

  @override
  Future<void> deleteKeystoreKey(String accountKey) async {
    deletedKeys.add(accountKey);
    fingerprints.remove(accountKey);
  }

  @override
  void unregisterHandler() {
    onSave = null;
    onCheckStatus = null;
  }
}

void main() {
  late AccountCrypto crypto;
  late FakeVault server;
  late FakeVaultBiometricKeystore keystore;
  late _FakeSaveBridge bridge;
  late MemoryVaultAutofillCacheStore cacheStore;
  late StreamController<FileEvent> events;
  late ValueNotifier<String?> session;
  late VaultAutofillAccount? account;
  late DateTime clock;

  setUpAll(() async => crypto = await AccountCrypto.load());

  setUp(() {
    server = FakeVault()
      ..loginAuthKey = fakeLoginAuthKey(crypto, _accountPassword);
    keystore = FakeVaultBiometricKeystore(available: true);
    bridge = _FakeSaveBridge();
    cacheStore = MemoryVaultAutofillCacheStore();
    events = StreamController<FileEvent>.broadcast();
    session = ValueNotifier('session-token');
    account = (host: 'https://quark.local', username: 'grace');
    clock = DateTime.utc(2026, 12, 24, 10, 0);
  });

  tearDown(() => events.close());

  String currentAccountKey() => VaultAutofillCache.accountKey(
    host: account!.host,
    username: account!.username,
  )!;

  Future<VaultController> setUpVault({bool enableBiometrics = true}) async {
    final v = server.controller(
      crypto,
      events: events.stream,
      session: session,
      biometricKeystore: keystore,
      autofillCacheStore: cacheStore,
      accountKey: () => account == null ? null : currentAccountKey(),
      isSignedIn: () => session.value != null,
    );
    addTearDown(v.dispose);
    await v.load();
    await v.setUp(_accountPassword);
    expect(v.status, VaultStatus.unlocked);
    if (enableBiometrics) {
      expect(await v.enableBiometricUnlock(), isTrue);
      final acctKey = currentAccountKey();
      bridge.fingerprints[acctKey] = Uint8List.fromList(
        keystore.stored[acctKey]!.fingerprint,
      );
    }
    return v;
  }

  VaultAutofillSaveController makeSaveController({
    VaultController? vaultController,
    Future<void> Function()? refreshAutofillCache,
    Future<List<VaultCiphertext>> Function()? listItems,
    Future<VaultCiphertext> Function(VaultCiphertext)? createItem,
    Future<Uint8List> Function()? authSalt,
  }) {
    final controller = VaultAutofillSaveController(
      bridge: bridge,
      loadCrypto: () async => crypto,
      account: () async => account,
      fetchKey: server.fetchKey,
      authSalt: authSalt ?? () async => fakeVaultSalt,
      createItem: createItem ?? server.createItem,
      listItems: listItems ?? server.listItems,
      cacheStore: cacheStore,
      readKeystoreFingerprint: bridge.readKeystoreFingerprint,
      deleteKeystoreKey: bridge.deleteKeystoreKey,
      vaultController: vaultController,
      refreshAutofillCache: refreshAutofillCache,
      now: () => clock,
      enabled: true,
    );
    addTearDown(controller.dispose);
    return controller;
  }

  group('biometric save path (#3602)', () {
    test(
      'encrypts as Plaintext Layout 1, uploads only ciphertext/nonce/formatVersion, '
      'opens in VaultController, updates shared cache, and wipes key bytes',
      () async {
        final setup = await setUpVault();
        final acctKey = currentAccountKey();
        final storedKey = keystore.stored[acctKey]!;
        setup.lock();

        final saveController = makeSaveController();
        final rawKeyCopy = Uint8List.fromList(storedKey.key);

        final result = await saveController.handleSave(
          VaultAutofillSaveRequest(
            name: 'bank.example',
            url: 'https://bank.example',
            username: 'grace@bank.example',
            password: 'super-secret-bank-pw',
            authMode: VaultAutofillSaveAuthMode.biometric,
            accountKey: acctKey,
            vaultKey: rawKeyCopy,
          ),
        );

        expect(result, isA<VaultAutofillSaveSuccess>());
        final itemId = (result as VaultAutofillSaveSuccess).itemId;
        expect(itemId, greaterThan(0));

        // Raw key buffer was wiped in finally.
        expect(rawKeyCopy.every((b) => b == 0), isTrue);

        // Server received ONLY ciphertext, 24-byte nonce, and formatVersion 1.
        final storedCipher = server.items[itemId]!;
        expect(storedCipher.formatVersion, 1);
        expect(storedCipher.nonce, hasLength(24));
        final lastSent = server.sent.last;
        expect(lastSent, isNot(contains('super-secret-bank-pw')));
        expect(lastSent, isNot(contains('grace@bank.example')));
        expect(lastSent, isNot(contains('bank.example')));
        final sentJson = jsonDecode(lastSent) as Map<String, dynamic>;
        expect(sentJson.keys.toSet(), {'ciphertext', 'nonce', 'formatVersion'});

        // App's VaultController opens and shows the exact saved login.
        final reader = server.controller(crypto);
        addTearDown(reader.dispose);
        await reader.load();
        await reader.unlock(_accountPassword);
        final opened = reader.itemById(itemId)!;
        expect(opened.data.kind, VaultItemKind.entry);
        expect(opened.data.name, 'bank.example');
        expect(opened.data.url, 'https://bank.example');
        expect(opened.data.username, 'grace@bank.example');
        expect(opened.data.password, 'super-secret-bank-pw');

        // Shared autofill ciphertext cache was updated with the new item.
        final rawCache = cacheStore.files[acctKey];
        expect(rawCache, isNotNull);
        expect(rawCache, isNot(contains('super-secret-bank-pw')));
        final snapshot = VaultAutofillCache.decode(rawCache!)!;
        expect(snapshot.items.map((i) => i.id), [itemId]);
        expect(snapshot.items.single.ciphertext, storedCipher.ciphertext);
        expect(snapshot.items.single.nonce, storedCipher.nonce);
      },
    );

    test(
      'saves a native Android app login with verified androidApps metadata',
      () async {
        final setup = await setUpVault();
        final acctKey = currentAccountKey();
        final rawKeyCopy = Uint8List.fromList(keystore.stored[acctKey]!.key);
        setup.lock();

        final saveController = makeSaveController();
        final result = await saveController.handleSave(
          VaultAutofillSaveRequest(
            name: 'Example Bank',
            url: '',
            username: 'grace',
            password: 'app-password-123',
            androidApp: const VaultAndroidApp(
              packageName: 'com.example.bank',
              sha256CertFingerprints: [_sampleDigestColon],
              label: 'Example Bank',
            ),
            authMode: VaultAutofillSaveAuthMode.biometric,
            accountKey: acctKey,
            vaultKey: rawKeyCopy,
          ),
        );

        expect(result, isA<VaultAutofillSaveSuccess>());
        final itemId = (result as VaultAutofillSaveSuccess).itemId;

        final reader = server.controller(crypto);
        addTearDown(reader.dispose);
        await reader.load();
        await reader.unlock(_accountPassword);
        final opened = reader.itemById(itemId)!;
        expect(opened.data.name, 'Example Bank');
        expect(opened.data.url, isEmpty);
        expect(opened.data.username, 'grace');
        expect(opened.data.password, 'app-password-123');
        expect(opened.data.androidApps, hasLength(1));
        expect(opened.data.androidApps.single.packageName, 'com.example.bank');
        expect(opened.data.androidApps.single.sha256CertFingerprints, [
          _sampleDigestColon,
        ]);
      },
    );

    test(
      'rejects a stale biometric key when the vault was replaced on another device and uploads nothing',
      () async {
        final setup = await setUpVault();
        final acctKey = currentAccountKey();
        final staleKeyBytes = Uint8List.fromList(keystore.stored[acctKey]!.key);
        final staleFingerprint = Uint8List.fromList(
          keystore.stored[acctKey]!.fingerprint,
        );

        // Simulate vault replaced on another device with a new key and 1 item.
        await setup.startOver(_accountPassword);
        await setup.setUp(_accountPassword);
        await setup.save(
          const VaultItemData(
            kind: VaultItemKind.entry,
            name: 'Existing',
            url: 'https://existing.example',
            username: 'grace',
            password: 'existing-password',
          ),
        );
        // Phone's keystore still holds the old key & fingerprint.
        bridge.fingerprints[acctKey] = staleFingerprint;
        final itemCountBefore = server.items.length;

        final saveController = makeSaveController();
        final result = await saveController.handleSave(
          VaultAutofillSaveRequest(
            name: 'new.example',
            url: 'https://new.example',
            username: 'grace',
            password: 'should-not-upload',
            authMode: VaultAutofillSaveAuthMode.biometric,
            accountKey: acctKey,
            vaultKey: staleKeyBytes,
          ),
        );

        expect(result, isA<VaultAutofillSaveFailure>());
        final failure = result as VaultAutofillSaveFailure;
        expect(failure.code, VaultAutofillSaveErrorCode.biometricStale);
        expect(failure.message, Errors.vaultBiometricStale);
        expect(server.items, hasLength(itemCountBefore));
        expect(bridge.deletedKeys, contains(acctKey));
        expect(cacheStore.deletedKeys, contains(acctKey));
      },
    );

    test(
      'rejects biometric save when accountKey does not match the active signed-in account',
      () async {
        await setUpVault();
        final saveController = makeSaveController();
        final result = await saveController.handleSave(
          VaultAutofillSaveRequest(
            name: 'example.com',
            url: 'https://example.com',
            username: 'grace',
            password: 'secret',
            authMode: VaultAutofillSaveAuthMode.biometric,
            accountKey: 'acct_${'f' * 64}',
            vaultKey: Uint8List(32),
          ),
        );

        expect(result, isA<VaultAutofillSaveFailure>());
        expect(
          (result as VaultAutofillSaveFailure).code,
          VaultAutofillSaveErrorCode.biometricStale,
        );
        expect(server.items, isEmpty);
      },
    );
  });

  group('password unlock save path (#3602)', () {
    test(
      'unlocks with Quark password, uploads encrypted item, and leaves live VaultController locked',
      () async {
        final liveVault = await setUpVault(enableBiometrics: false);
        liveVault.lock();
        expect(liveVault.status, VaultStatus.locked);

        final saveController = makeSaveController(vaultController: liveVault);
        final result = await saveController.handleSave(
          VaultAutofillSaveRequest(
            name: 'github.com',
            url: 'https://github.com',
            username: 'grace',
            password: 'gh-new-password',
            authMode: VaultAutofillSaveAuthMode.password,
            accountPassword: _accountPassword,
          ),
        );

        expect(result, isA<VaultAutofillSaveSuccess>());
        final itemId = (result as VaultAutofillSaveSuccess).itemId;
        // Vault page stays locked; no cache written because biometrics are off.
        expect(liveVault.status, VaultStatus.locked);
        expect(cacheStore.files, isEmpty);

        // Unlocking VaultController reads the newly saved entry.
        await liveVault.unlock(_accountPassword);
        final opened = liveVault.itemById(itemId)!;
        expect(opened.data.name, 'github.com');
        expect(opened.data.username, 'grace');
        expect(opened.data.password, 'gh-new-password');
      },
    );

    test(
      'wrong password stores nothing and returns wrongPassword error',
      () async {
        await setUpVault(enableBiometrics: false);
        final saveController = makeSaveController();

        final result = await saveController.handleSave(
          VaultAutofillSaveRequest(
            name: 'github.com',
            url: 'https://github.com',
            username: 'grace',
            password: 'gh-new-password',
            authMode: VaultAutofillSaveAuthMode.password,
            accountPassword: 'totally-wrong-password',
          ),
        );

        expect(result, isA<VaultAutofillSaveFailure>());
        final failure = result as VaultAutofillSaveFailure;
        expect(failure.code, VaultAutofillSaveErrorCode.wrongPassword);
        expect(failure.message, Errors.vaultWrongPassword);
        expect(server.items, isEmpty);
      },
    );

    test(
      'restored vault with mismatched salt refuses password save with clear message',
      () async {
        await setUpVault(enableBiometrics: false);
        final differentSalt = Uint8List.fromList(List.generate(16, (i) => 99));
        final saveController = makeSaveController(
          authSalt: () async => differentSalt,
        );

        final result = await saveController.handleSave(
          VaultAutofillSaveRequest(
            name: 'github.com',
            url: 'https://github.com',
            username: 'grace',
            password: 'gh-new-password',
            authMode: VaultAutofillSaveAuthMode.password,
            accountPassword: _accountPassword,
          ),
        );

        expect(result, isA<VaultAutofillSaveFailure>());
        final failure = result as VaultAutofillSaveFailure;
        expect(failure.code, VaultAutofillSaveErrorCode.restoredVault);
        expect(failure.message, Errors.vaultAutofillSaveRestoredVault);
        expect(server.items, isEmpty);
      },
    );
  });

  group('live app integration, locked/signed-out states, and error handling', () {
    test(
      'when live VaultController is unlocked, saves through it and refreshes VaultAutofillController',
      () async {
        final liveVault = await setUpVault();
        final autofill = VaultAutofillController(
          fetchKey: server.fetchKey,
          listItems: server.listItems,
          account: () async => account,
          biometricKeystore: keystore,
          integrityPinStore: FakeVaultIntegrityPinStore(),
          cacheStore: cacheStore,
          now: () => clock,
          enabled: true,
        );
        addTearDown(autofill.dispose);
        autofill.start(
          events: events.stream,
          session: session,
          vault: liveVault,
        );
        await pumpEventQueue();

        final saveController = makeSaveController(
          vaultController: liveVault,
          refreshAutofillCache: autofill.refresh,
        );
        final acctKey = currentAccountKey();
        final rawKeyCopy = Uint8List.fromList(keystore.stored[acctKey]!.key);

        final result = await saveController.handleSave(
          VaultAutofillSaveRequest(
            name: 'shop.example',
            url: 'https://shop.example',
            username: 'grace@shop.example',
            password: 'shop-password',
            authMode: VaultAutofillSaveAuthMode.biometric,
            accountKey: acctKey,
            vaultKey: rawKeyCopy,
          ),
        );

        expect(result, isA<VaultAutofillSaveSuccess>());
        final itemId = (result as VaultAutofillSaveSuccess).itemId;
        expect(liveVault.itemById(itemId)?.data.name, 'shop.example');
        final snapshot = VaultAutofillCache.decode(cacheStore.files[acctKey]!)!;
        expect(snapshot.items.map((i) => i.id), [itemId]);
      },
    );

    test(
      'falls back to appending the created ciphertext when follow-up listItems fails transiently',
      () async {
        final setup = await setUpVault();
        final acctKey = currentAccountKey();
        final rawKeyCopy = Uint8List.fromList(keystore.stored[acctKey]!.key);
        setup.lock();

        var listCalls = 0;
        final saveController = makeSaveController(
          listItems: () async {
            listCalls++;
            if (listCalls == 1) return server.listItems();
            throw http.ClientException('transient drop');
          },
        );

        final result = await saveController.handleSave(
          VaultAutofillSaveRequest(
            name: 'example.com',
            url: 'https://example.com',
            username: 'grace',
            password: 'pw',
            authMode: VaultAutofillSaveAuthMode.biometric,
            accountKey: acctKey,
            vaultKey: rawKeyCopy,
          ),
        );

        expect(result, isA<VaultAutofillSaveSuccess>());
        final itemId = (result as VaultAutofillSaveSuccess).itemId;
        final snapshot = VaultAutofillCache.decode(cacheStore.files[acctKey]!)!;
        expect(snapshot.items.map((i) => i.id), [itemId]);
      },
    );

    test(
      'signed-out, 401 expired, no-vault, offline, and 413 errors return clear messages and store nothing',
      () async {
        // 1. Signed out
        account = null;
        final saveController = makeSaveController();
        expect(
          await saveController.checkStatus(),
          VaultAutofillAccountStatus.signedOut,
        );
        final signedOut = await saveController.handleSave(
          VaultAutofillSaveRequest(
            name: 'example.com',
            url: 'https://example.com',
            username: 'grace',
            password: 'pw',
            authMode: VaultAutofillSaveAuthMode.password,
            accountPassword: _accountPassword,
          ),
        );
        expect(
          (signedOut as VaultAutofillSaveFailure).code,
          VaultAutofillSaveErrorCode.signedOut,
        );
        expect(signedOut.message, Errors.vaultAutofillSaveSignedOut);

        // 2. Signed in but no vault set up
        account = (host: 'https://quark.local', username: 'grace');
        expect(
          await saveController.checkStatus(),
          VaultAutofillAccountStatus.noVault,
        );
        final noVault = await saveController.handleSave(
          VaultAutofillSaveRequest(
            name: 'example.com',
            url: 'https://example.com',
            username: 'grace',
            password: 'pw',
            authMode: VaultAutofillSaveAuthMode.password,
            accountPassword: _accountPassword,
          ),
        );
        expect(
          (noVault as VaultAutofillSaveFailure).code,
          VaultAutofillSaveErrorCode.noVault,
        );
        expect(noVault.message, Errors.vaultAutofillSaveNoVault);

        // 3. Vault set up -> checkStatus reports ready
        await setUpVault(enableBiometrics: false);
        expect(
          await saveController.checkStatus(),
          VaultAutofillAccountStatus.ready,
        );

        // 4. 401 session expired
        server.failKeyWith = 401;
        expect(
          await saveController.checkStatus(),
          VaultAutofillAccountStatus.signedOut,
        );
        final expired = await saveController.handleSave(
          VaultAutofillSaveRequest(
            name: 'example.com',
            url: 'https://example.com',
            username: 'grace',
            password: 'pw',
            authMode: VaultAutofillSaveAuthMode.password,
            accountPassword: _accountPassword,
          ),
        );
        expect(
          (expired as VaultAutofillSaveFailure).code,
          VaultAutofillSaveErrorCode.signedOut,
        );
        expect(expired.message, Errors.vaultAutofillSaveSessionExpired);
        server.failKeyWith = null;

        // 5. Offline / unreachable Quark
        final offlineController = makeSaveController(
          createItem: (_) => throw http.ClientException('Connection refused'),
        );
        final offline = await offlineController.handleSave(
          VaultAutofillSaveRequest(
            name: 'example.com',
            url: 'https://example.com',
            username: 'grace',
            password: 'pw',
            authMode: VaultAutofillSaveAuthMode.password,
            accountPassword: _accountPassword,
          ),
        );
        expect(
          (offline as VaultAutofillSaveFailure).code,
          VaultAutofillSaveErrorCode.offline,
        );
        expect(offline.message, Errors.vaultAutofillSaveOffline);

        // 6. 413 item too large
        final tooLargeController = makeSaveController(
          createItem: (_) => throw const ApiException(413),
        );
        final tooLarge = await tooLargeController.handleSave(
          VaultAutofillSaveRequest(
            name: 'example.com',
            url: 'https://example.com',
            username: 'grace',
            password: 'pw',
            authMode: VaultAutofillSaveAuthMode.password,
            accountPassword: _accountPassword,
          ),
        );
        expect(
          (tooLarge as VaultAutofillSaveFailure).code,
          VaultAutofillSaveErrorCode.failed,
        );
        expect(tooLarge.message, Errors.vaultItemTooLarge);
        expect(server.items, isEmpty);
      },
    );

    test('start registers handlers and announces ready on Android', () async {
      await setUpVault(enableBiometrics: false);
      final saveController = makeSaveController();
      saveController.start();
      await pumpEventQueue();

      expect(bridge.markedReady, isTrue);
      expect(bridge.onSave, isNotNull);
      expect(bridge.onCheckStatus, isNotNull);
      expect(await bridge.onCheckStatus!(), VaultAutofillAccountStatus.ready);
    });

    test(
      'headless atomic commit mode updates manifest, head pin, and cache and refuses rolled-back vaults (#5486)',
      () async {
        final pinStore = FakeVaultIntegrityPinStore();
        final v = server.controller(
          crypto,
          events: events.stream,
          session: session,
          biometricKeystore: keystore,
          autofillCacheStore: cacheStore,
          integrityPinStore: pinStore,
          accountKey: () => account == null ? null : currentAccountKey(),
          isSignedIn: () => session.value != null,
        );
        addTearDown(v.dispose);
        await v.load();
        await v.setUp(_accountPassword);
        expect(await v.enableBiometricUnlock(), isTrue);
        final acctKey = currentAccountKey();
        bridge.fingerprints[acctKey] = Uint8List.fromList(
          keystore.stored[acctKey]!.fingerprint,
        );
        await v.save(
          const VaultItemData(
            kind: VaultItemKind.entry,
            name: 'First',
            url: 'https://first.example',
            username: 'grace',
            password: 'pw1',
          ),
        );
        expect(server.manifestCounter, 1);
        final backupManifest = Uint8List.fromList(server.manifest!);
        final backupItems = Map<int, VaultCiphertext>.of(server.items);
        v.lock();

        final atomicSave = VaultAutofillSaveController(
          bridge: bridge,
          loadCrypto: () async => crypto,
          account: () async => account,
          fetchKey: server.fetchKey,
          authSalt: () async => fakeVaultSalt,
          fetchState: server.fetchState,
          commit: server.commit,
          integrityPinStore: pinStore,
          cacheStore: cacheStore,
          readKeystoreFingerprint: bridge.readKeystoreFingerprint,
          deleteKeystoreKey: bridge.deleteKeystoreKey,
          now: () => clock,
          enabled: true,
        );
        addTearDown(atomicSave.dispose);

        final saved = await atomicSave.handleSave(
          VaultAutofillSaveRequest(
            name: 'second.example',
            url: 'https://second.example',
            username: 'grace',
            password: 'pw2',
            authMode: VaultAutofillSaveAuthMode.biometric,
            accountKey: acctKey,
            vaultKey: Uint8List.fromList(keystore.stored[acctKey]!.key),
          ),
        );
        expect(saved, isA<VaultAutofillSaveSuccess>());
        expect(server.manifestCounter, 2);
        expect(pinStore.pins[acctKey]?.counter, 2);

        final cached = VaultAutofillCache.decode(cacheStore.files[acctKey]!)!;
        expect(cached.counter, 2);
        expect(cached.manifest, server.manifest);
        expect(cached.items, hasLength(2));

        // Now roll the server back to counter 1 -> headless save refuses to sign
        // over the rolled-back state and wipes the autofill cache!
        server.items
          ..clear()
          ..addAll(backupItems);
        server.manifest = backupManifest;
        server.manifestCounter = 1;

        final refused = await atomicSave.handleSave(
          VaultAutofillSaveRequest(
            name: 'third.example',
            url: 'https://third.example',
            username: 'grace',
            password: 'pw3',
            authMode: VaultAutofillSaveAuthMode.biometric,
            accountKey: acctKey,
            vaultKey: Uint8List.fromList(keystore.stored[acctKey]!.key),
          ),
        );
        expect(refused, isA<VaultAutofillSaveFailure>());
        expect(
          (refused as VaultAutofillSaveFailure).message,
          Errors.vaultWritesPaused,
        );
        expect(server.manifestCounter, 1);
        expect(pinStore.pins[acctKey]?.counter, 2);
        expect(cacheStore.files, isEmpty);

        // Restore valid counter 2, then simulate corrupt pin and pin write failure.
        server.items
          ..clear()
          ..addEntries(cached.items.map((item) => MapEntry(item.id, item)));
        server.manifest = cached.manifest;
        server.manifestCounter = 2;
        pinStore.corruptAccounts.add(acctKey);
        final refusedCorrupt = await atomicSave.handleSave(
          VaultAutofillSaveRequest(
            name: 'fourth.example',
            url: 'https://fourth.example',
            username: 'grace',
            password: 'pw4',
            authMode: VaultAutofillSaveAuthMode.biometric,
            accountKey: acctKey,
            vaultKey: Uint8List.fromList(keystore.stored[acctKey]!.key),
          ),
        );
        expect(refusedCorrupt, isA<VaultAutofillSaveFailure>());
        expect(
          (refusedCorrupt as VaultAutofillSaveFailure).message,
          Errors.vaultWritesPaused,
        );
        expect(server.manifestCounter, 2);

        pinStore.corruptAccounts.clear();
        pinStore.failWrites = true;
        final refusedWrite = await atomicSave.handleSave(
          VaultAutofillSaveRequest(
            name: 'fifth.example',
            url: 'https://fifth.example',
            username: 'grace',
            password: 'pw5',
            authMode: VaultAutofillSaveAuthMode.biometric,
            accountKey: acctKey,
            vaultKey: Uint8List.fromList(keystore.stored[acctKey]!.key),
          ),
        );
        expect(refusedWrite, isA<VaultAutofillSaveFailure>());
        expect(
          (refusedWrite as VaultAutofillSaveFailure).message,
          Errors.vaultIntegrityPinStorageFailed,
        );
      },
    );
  });
}
