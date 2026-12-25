import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/vault_autofill_controller.dart';
import 'package:quark/controllers/vault_controller.dart';
import 'package:quark/models/vault_item.dart';
import 'package:quark/services/account_crypto.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/services/vault_autofill_cache.dart';
import 'package:quark/services/vault_integrity.dart';

import '../support/fake_vault.dart';
import '../support/fake_vault_biometric_keystore.dart';
import '../support/fake_vault_integrity_pin_store.dart';

const _password = 'correct horse battery staple';
const _sessionToken = 'secret-session-bearer-token-999';

const _github = VaultItemData(
  kind: VaultItemKind.entry,
  name: 'GitHub',
  url: 'https://github.com/login',
  username: 'grace-at-github',
  password: 'gh-secret-password',
  notes: 'recovery codes in the drawer',
);

const _bank = VaultItemData(
  kind: VaultItemKind.entry,
  name: 'Example Bank',
  url: 'https://bank.example/signin',
  username: 'grace-bank',
  password: 'bank-secret-password',
);

/// In-memory [VaultAutofillCacheStore] for controller tests.
class _FakeAutofillStore implements VaultAutofillCacheStore {
  final Map<String, String> files = {};
  int writes = 0;
  int clears = 0;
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

  Map<String, dynamic> onlyJson() {
    expect(files, hasLength(1));
    return jsonDecode(files.values.single) as Map<String, dynamic>;
  }
}

void main() {
  late AccountCrypto crypto;
  late FakeVault server;
  late FakeVaultBiometricKeystore keystore;
  late FakeVaultIntegrityPinStore pinStore;
  late _FakeAutofillStore store;
  late StreamController<FileEvent> events;
  late ValueNotifier<String?> session;
  late ValueNotifier<String?> activeHost;
  late VaultAutofillAccount? account;
  late DateTime clock;

  setUpAll(() async => crypto = await AccountCrypto.load());

  setUp(() {
    server = FakeVault()..loginAuthKey = fakeLoginAuthKey(crypto, _password);
    keystore = FakeVaultBiometricKeystore(available: true);
    pinStore = FakeVaultIntegrityPinStore();
    store = _FakeAutofillStore();
    events = StreamController<FileEvent>.broadcast();
    session = ValueNotifier(_sessionToken);
    activeHost = ValueNotifier('https://quark.local');
    account = (host: 'https://quark.local', username: 'grace');
    clock = DateTime.utc(2026, 10, 20, 12);
  });

  tearDown(() => events.close());

  String? currentAccountKey() => account == null
      ? null
      : VaultAutofillCache.accountKey(
          host: account!.host,
          username: account!.username,
        );

  VaultController makeVault() {
    final v = server.controller(
      crypto,
      events: events.stream,
      session: session,
      biometricKeystore: keystore,
      autofillCacheStore: store,
      integrityPinStore: pinStore,
      accountKey: currentAccountKey,
      isSignedIn: () => session.value != null,
    );
    addTearDown(v.dispose);
    return v;
  }

  Future<VaultController> setUpVault({bool enableBiometrics = true}) async {
    final v = makeVault();
    await v.load();
    await v.setUp(_password);
    expect(v.status, VaultStatus.unlocked);
    if (enableBiometrics) {
      expect(await v.enableBiometricUnlock(), isTrue);
    }
    return v;
  }

  VaultAutofillController makeAutofill({
    VaultController? vault,
    Future<VaultIntegrityState?> Function()? fetchState,
    Future<List<VaultCiphertext>> Function()? listItems,
    Future<void> Function()? onFetchKey,
    bool enabled = true,
  }) {
    final c = VaultAutofillController(
      loadCrypto: () async => crypto,
      fetchKey: () async {
        if (onFetchKey != null) await onFetchKey();
        return server.fetchKey();
      },
      fetchState:
          fetchState ??
          (listItems != null
              ? () async => VaultIntegrityState(
                  counter: server.manifestCounter,
                  manifest: server.manifest == null
                      ? null
                      : Uint8List.fromList(server.manifest!),
                  items: await listItems(),
                )
              : server.fetchState),
      account: () async => account,
      biometricKeystore: keystore,
      integrityPinStore: pinStore,
      cacheStore: store,
      now: () => clock,
      enabled: enabled,
    );
    addTearDown(c.dispose);
    c.start(
      events: events.stream,
      session: session,
      host: activeHost,
      vault: vault,
    );
    return c;
  }

  Future<void> settle() => pumpEventQueue();

  String serverItemsJson() => jsonEncode([
    for (final item in server.items.values) {'id': item.id, ...item.toJson()},
  ]);

  test('does not fetch or write when biometric unlock is off', () async {
    var fetchCalls = 0;
    await setUpVault(enableBiometrics: false);
    makeAutofill(onFetchKey: () async => fetchCalls++);
    await settle();

    expect(fetchCalls, 0);
    expect(store.files, isEmpty);
  });

  test('enabling biometric unlock writes exact server ciphertext and '
      'keyFingerprint that opens with the keystore key', () async {
    final vault = await setUpVault(enableBiometrics: false);
    await vault.save(_github);
    final autofill = makeAutofill(vault: vault);
    await settle();
    expect(store.files, isEmpty);

    expect(await vault.enableBiometricUnlock(), isTrue);
    await settle();

    final accountKey = currentAccountKey()!;
    expect(store.files.keys, [accountKey]);
    expect(autofill.lastSyncedAt, clock);

    final json = store.onlyJson();
    expect(json['schema'], VaultAutofillCache.schema);
    expect(json['host'], 'https://quark.local');
    expect(json['username'], 'grace');
    expect(
      json['keyFingerprint'],
      base64Encode(keystore.stored[accountKey]!.fingerprint),
    );
    expect(jsonEncode(json['items']), serverItemsJson());

    // Verify native autofill can open the cached ciphertext with the cached
    // keystore vault key (#5291).
    final snapshot = VaultAutofillCache.decode(store.files.values.single)!;
    final key = crypto.importVaultKey(
      Uint8List.fromList(keystore.stored[accountKey]!.key),
    );
    addTearDown(key.dispose);
    expect(crypto.vaultKeyFingerprint(key), snapshot.keyFingerprint);
    final opened = VaultItemData.decode(
      crypto.decryptVaultItem(
        snapshot.items.single.ciphertext,
        snapshot.items.single.nonce,
        key,
        formatVersion: snapshot.items.single.formatVersion,
        wrongKey: 'bad key',
      ),
    );
    expect(opened.name, _github.name);
    expect(opened.username, _github.username);
    expect(opened.password, _github.password);
  });

  test('writes no plaintext, password, session token, vault key, or wrapped '
      'key to disk', () async {
    final vault = await setUpVault();
    await vault.save(_github);
    makeAutofill(vault: vault);
    await settle();

    final accountKey = currentAccountKey()!;
    final raw = store.files.values.single;
    for (final secret in [
      _password,
      _sessionToken,
      _github.password,
      _github.username,
      _github.notes,
      'github.com',
      'GitHub',
      base64Encode(keystore.stored[accountKey]!.key),
    ]) {
      expect(raw, isNot(contains(secret)));
    }
    // Wrapped key blobs and KDF params stay on the Quark.
    final wrapped = server.key!.toJson();
    for (final value in wrapped.values.whereType<String>()) {
      expect(raw, isNot(contains(value)));
    }
    expect(raw, isNot(contains('kdfParams')));

    final json = store.onlyJson();
    expect(json.keys.toSet(), {
      'schema',
      'host',
      'username',
      'keyFingerprint',
      'syncedAt',
      'counter',
      'manifest',
      'items',
    });
    expect(json['counter'], server.manifestCounter);
    expect(json['manifest'], base64Encode(server.manifest!));
    for (final item in json['items'] as List) {
      expect((item as Map).keys.toSet(), {
        'id',
        'ciphertext',
        'nonce',
        'formatVersion',
      });
    }
  });

  test(
    'unlocking refreshes the cache with items added from another device',
    () async {
      final vault = await setUpVault();
      vault.lock();
      makeAutofill(vault: vault);
      await settle();
      expect(store.onlyJson()['items'], isEmpty);

      final other = server.controller(crypto);
      addTearDown(other.dispose);
      await other.load();
      await other.unlock(_password);
      await other.save(_github);

      await vault.unlock(_password);
      await settle();
      expect(jsonEncode(store.onlyJson()['items']), serverItemsJson());
      expect(server.items, hasLength(1));
    },
  );

  test('vault_changed and resync keep the cache current while locked without '
      'prompting for biometrics', () async {
    final vault = await setUpVault();
    makeAutofill();
    await settle();
    expect(store.onlyJson()['items'], isEmpty);

    final id = await vault.save(_github);
    vault.lock();
    events.add(const FileEvent(kind: 'vault_changed', path: ''));
    await settle();
    expect(jsonEncode(store.onlyJson()['items']), serverItemsJson());
    expect(keystore.loadCalls, 0);

    await vault.unlock(_password);
    await vault.save(_bank, id: id);
    vault.lock();
    events.add(const FileEvent(kind: 'resync', path: ''));
    await settle();
    expect(jsonEncode(store.onlyJson()['items']), serverItemsJson());

    await vault.unlock(_password);
    await vault.delete(id);
    vault.lock();
    events.add(const FileEvent(kind: 'vault_changed', path: ''));
    await settle();
    expect(store.onlyJson()['items'], isEmpty);
    expect(keystore.loadCalls, 0);
  });

  test('local save and delete refresh the cache; UI search does not', () async {
    final vault = await setUpVault();
    makeAutofill(vault: vault);
    await settle();
    final writesAfterStart = store.writes;

    final id = await vault.save(_github);
    await settle();
    expect(store.writes, greaterThan(writesAfterStart));
    expect(jsonEncode(store.onlyJson()['items']), serverItemsJson());

    final writesBeforeSearch = store.writes;
    vault.search('git');
    vault.filterFolder(null);
    await settle();
    expect(store.writes, writesBeforeSearch);

    await vault.delete(id);
    await settle();
    expect(store.onlyJson()['items'], isEmpty);
  });

  test('unrelated events leave the cache untouched', () async {
    await setUpVault();
    makeAutofill();
    await settle();
    final writesBefore = store.writes;

    events.add(const FileEvent(kind: 'file_created', path: '/a'));
    await settle();
    expect(store.writes, writesBefore);
  });

  test(
    'turning biometric unlock off wipes the cache and stops further syncs',
    () async {
      final vault = await setUpVault();
      await vault.save(_github);
      final autofill = makeAutofill(vault: vault);
      await settle();
      expect(store.files, hasLength(1));

      await vault.disableBiometricUnlock();
      await settle();
      expect(store.files, isEmpty);
      expect(autofill.lastSyncedAt, isNull);

      events.add(const FileEvent(kind: 'vault_changed', path: ''));
      await settle();
      expect(store.files, isEmpty);
    },
  );

  test(
    'disabling biometric unlock mid-fetch never writes a stale cache',
    () async {
      final vault = await setUpVault();
      await vault.save(_github);
      final gate = Completer<void>();
      var firstFetch = true;
      makeAutofill(
        vault: vault,
        listItems: () async {
          if (firstFetch) {
            firstFetch = false;
            await gate.future;
          }
          return server.listItems();
        },
      );
      await settle();

      await vault.disableBiometricUnlock();
      gate.complete();
      await settle();

      expect(store.writes, 0);
      expect(store.files, isEmpty);
    },
  );

  test('signing out wipes the cache', () async {
    final vault = await setUpVault();
    await vault.save(_github);
    final autofill = makeAutofill(vault: vault);
    await settle();
    expect(store.files, hasLength(1));

    account = null;
    session.value = null;
    await settle();
    expect(store.files, isEmpty);
    expect(store.clears, greaterThan(0));
    expect(autofill.lastSyncedAt, isNull);
  });

  test(
    'switching account or Quark host removes the previous account cache',
    () async {
      final vault = await setUpVault();
      await vault.save(_github);
      makeAutofill(vault: vault);
      await settle();
      final previousKey = store.files.keys.single;

      // Switch to another account with no biometric key enabled.
      account = (host: 'https://other.local', username: 'ada');
      activeHost.value = 'https://other.local';
      session.value = 'ada-token';
      await settle();
      expect(store.files, isEmpty);
      expect(store.files.containsKey(previousKey), isFalse);
    },
  );

  test(
    'a session change mid-fetch never writes the previous account',
    () async {
      await setUpVault();
      final gate = Completer<void>();
      makeAutofill(
        listItems: () async {
          await gate.future;
          return server.listItems();
        },
      );
      await settle();

      account = null;
      session.value = null;
      gate.complete();
      await settle();
      expect(store.writes, 0);
      expect(store.files, isEmpty);
    },
  );

  test('deleting the vault wipes the cache', () async {
    final vault = await setUpVault();
    await vault.save(_github);
    makeAutofill(vault: vault);
    await settle();
    expect(store.files, hasLength(1));

    await vault.startOver(_password);
    events.add(const FileEvent(kind: 'vault_changed', path: ''));
    await settle();
    expect(store.files, isEmpty);
  });

  test('transient error keeps the last cache; 401 wipes it', () async {
    final vault = await setUpVault();
    await vault.save(_github);
    makeAutofill();
    await settle();
    final snapshotBefore = Map.of(store.files);

    server.failKeyWith = 503;
    events.add(const FileEvent(kind: 'vault_changed', path: ''));
    await settle();
    expect(store.files, snapshotBefore);

    server.failKeyWith = 401;
    events.add(const FileEvent(kind: 'vault_changed', path: ''));
    await settle();
    expect(store.files, isEmpty);
  });

  test(
    'coalesces bursts of vault_changed events and converges on latest state',
    () async {
      final vault = await setUpVault();
      var listCalls = 0;
      final gate = Completer<void>();
      makeAutofill(
        listItems: () async {
          listCalls++;
          if (listCalls == 1) await gate.future;
          return server.listItems();
        },
      );
      await settle();
      expect(listCalls, 1);

      await vault.save(_github);
      await vault.save(_bank);
      for (var i = 0; i < 10; i++) {
        events.add(const FileEvent(kind: 'vault_changed', path: ''));
      }
      // Let all 10 events arrive while the first fetch is still in flight.
      await settle();
      expect(listCalls, 1);

      gate.complete();
      await settle();

      expect(listCalls, 2);
      expect(jsonEncode(store.onlyJson()['items']), serverItemsJson());
      expect(server.items, hasLength(2));
    },
  );

  test(
    'disabled controller (web/desktop) neither fetches nor writes',
    () async {
      var fetched = false;
      await setUpVault();
      makeAutofill(onFetchKey: () async => fetched = true, enabled: false);
      events.add(const FileEvent(kind: 'vault_changed', path: ''));
      await settle();
      expect(fetched, isFalse);
      expect(store.files, isEmpty);
    },
  );

  test('VaultController alone deletes the autofill cache when biometric key '
      'is cleared', () async {
    final vault = await setUpVault();
    final accountKey = currentAccountKey()!;
    await store.write(accountKey, '{"schema":1}');

    await vault.disableBiometricUnlock();
    expect(store.deletedKeys, contains(accountKey));
    expect(store.files, isEmpty);
  });

  test('tracks lastSyncedAt and staleness against staleAfter', () async {
    await setUpVault();
    final autofill = makeAutofill();
    await settle();
    expect(autofill.lastSyncedAt, clock);
    expect(autofill.isStale, isFalse);

    clock = clock.add(const Duration(days: 7, minutes: 1));
    expect(autofill.isStale, isTrue);

    await autofill.clear();
    expect(autofill.lastSyncedAt, isNull);
    expect(autofill.isStale, isFalse);
  });

  group('manifest and head-pin verification (#5486)', () {
    test(
      'writes counter and manifest alongside items and allows valid higher counters while locked',
      () async {
        final vault = await setUpVault();
        await vault.save(_github);
        makeAutofill(vault: vault);
        await settle();

        final snap1 = VaultAutofillCache.decode(store.files.values.single)!;
        expect(snap1.counter, 1);
        expect(snap1.manifest, server.manifest);

        // Lock phone while another trusted device commits counter 2.
        vault.lock();
        final otherDevice = server.controller(
          crypto,
          integrityPinStore: FakeVaultIntegrityPinStore(),
        );
        addTearDown(otherDevice.dispose);
        await otherDevice.load();
        await otherDevice.unlock(_password);
        await otherDevice.save(_bank);
        expect(server.manifestCounter, 2);

        // Phone's local pin is still 1, while server state is valid counter 2.
        events.add(const FileEvent(kind: 'vault_changed', path: ''));
        await settle();

        final snap2 = VaultAutofillCache.decode(store.files.values.single)!;
        expect(snap2.counter, 2);
        expect(snap2.manifest, server.manifest);
        expect(snap2.items, hasLength(2));
      },
    );

    test(
      'wipes cache and refuses to cache rolled-back, downgraded, forked, or tampered states while locked',
      () async {
        final vault = await setUpVault();
        final id1 = await vault.save(_github);
        final backupManifest = Uint8List.fromList(server.manifest!);
        final backupItems = Map<int, VaultCiphertext>.of(server.items);

        final id2 = await vault.save(_bank);
        expect(server.manifestCounter, 2);
        expect(pinStore.pins[currentAccountKey()!]?.counter, 2);

        final autofill = makeAutofill();
        await settle();
        expect(store.files, hasLength(1));

        // 1. Whole-vault rollback while locked (counter 1 < pin 2) -> wipes cache!
        vault.lock();
        final latestManifest = Uint8List.fromList(server.manifest!);
        final latestItems = Map<int, VaultCiphertext>.of(server.items);
        server.items
          ..clear()
          ..addAll(backupItems);
        server.manifest = backupManifest;
        server.manifestCounter = 1;

        events.add(const FileEvent(kind: 'vault_changed', path: ''));
        await settle();
        expect(store.files, isEmpty);
        expect(autofill.lastSyncedAt, isNull);
        // Pin is NOT lowered.
        expect(pinStore.pins[currentAccountKey()!]?.counter, 2);

        // Restore valid counter 2 -> cache repopulates cleanly.
        server.items
          ..clear()
          ..addAll(latestItems);
        server.manifest = latestManifest;
        server.manifestCounter = 2;
        events.add(const FileEvent(kind: 'vault_changed', path: ''));
        await settle();
        expect(store.files, hasLength(1));

        // 2. Downgrade / stripped manifest while pin > 0 -> wipes cache!
        server.manifest = null;
        server.manifestCounter = 0;
        events.add(const FileEvent(kind: 'vault_changed', path: ''));
        await settle();
        expect(store.files, isEmpty);

        // Restore valid counter 2, then tamper with an item ciphertext -> wipes!
        server.manifest = latestManifest;
        server.manifestCounter = 2;
        events.add(const FileEvent(kind: 'vault_changed', path: ''));
        await settle();
        expect(store.files, hasLength(1));

        final orig = server.items[id1]!;
        final badCt = Uint8List.fromList(orig.ciphertext)..[0] ^= 0x01;
        server.items[id1] = VaultCiphertext(
          id: id1,
          ciphertext: badCt,
          nonce: orig.nonce,
        );
        events.add(const FileEvent(kind: 'vault_changed', path: ''));
        await settle();
        expect(store.files, isEmpty);

        // 3. Omitted item (id2 dropped while manifest still names id1 & id2) -> stays wiped!
        server.items
          ..clear()
          ..addAll(latestItems)
          ..remove(id2);
        events.add(const FileEvent(kind: 'vault_changed', path: ''));
        await settle();
        expect(store.files, isEmpty);

        // 4. Forged MAC while VaultController is unlocked -> rejected and wiped!
        server.items
          ..clear()
          ..addAll(latestItems);
        await vault.load();
        await vault.unlock(_password);
        final autofillWithVault = makeAutofill(vault: vault);
        await settle();
        expect(store.files, hasLength(1));

        final badMac = Uint8List.fromList(server.manifest!);
        badMac[badMac.length - 1] ^= 0x01;
        server.manifest = badMac;
        await autofillWithVault.refresh();
        await settle();
        expect(store.files, isEmpty);
      },
    );
  });
}
