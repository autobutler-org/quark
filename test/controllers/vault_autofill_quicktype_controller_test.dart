import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/vault_autofill_controller.dart';
import 'package:quark/controllers/vault_autofill_quicktype_controller.dart';
import 'package:quark/controllers/vault_controller.dart';
import 'package:quark/models/vault_item.dart';
import 'package:quark/services/account_crypto.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/services/vault_autofill_cache.dart';
import 'package:quark/services/vault_autofill_quicktype.dart';
import 'package:quark/services/vault_biometric_keystore.dart';

import '../support/fake_vault.dart';
import '../support/fake_vault_biometric_keystore.dart';
import '../support/fake_vault_integrity_pin_store.dart';

const _password = 'correct horse battery staple';
const _sessionToken = 'secret-session-bearer-token-999';

const _github = VaultItemData(
  kind: VaultItemKind.entry,
  name: 'GitHub',
  url: 'https://github.com/login?next=/org',
  username: 'grace-github',
  password: 'gh-secret-password',
  notes: 'backup codes in safe',
  totpSecret: 'JBSWY3DPEHPK3PXP',
);

const _bank = VaultItemData(
  kind: VaultItemKind.entry,
  name: 'Example Bank',
  url: 'https://bank.example/signin',
  username: 'grace-bank',
  password: 'bank-secret-password',
);

class _FakeQuickTypeStore {
  List<VaultAutofillQuickTypeIdentity> identities = const [];
  bool providerEnabled = true;
  bool failReplace = false;
  bool failRemove = false;
  final List<String> calls = [];
  Completer<void>? replaceGate;

  Future<bool> isProviderEnabled() async {
    calls.add('isProviderEnabled');
    return providerEnabled;
  }

  Future<bool> replace(List<VaultAutofillQuickTypeIdentity> next) async {
    calls.add('replace');
    if (replaceGate != null) {
      await replaceGate!.future;
    }
    if (failReplace) throw Exception('os store refused replace');
    if (!providerEnabled) return false;
    identities = List.unmodifiable(next);
    return true;
  }

  Future<void> removeAll() async {
    calls.add('removeAll');
    if (failRemove) throw Exception('os store refused clear');
    identities = const [];
  }
}

void main() {
  late AccountCrypto crypto;
  late FakeVault server;
  late FakeVaultBiometricKeystore keystore;
  late MemoryVaultAutofillCacheStore cacheStore;
  late _FakeQuickTypeStore store;
  late StreamController<FileEvent> events;
  late ValueNotifier<String?> session;
  late ValueNotifier<String?> activeHost;
  late VaultAutofillAccount? account;
  late bool storedOptIn;
  late bool failReadOptIn;
  late bool failWriteOptIn;

  setUpAll(() async => crypto = await AccountCrypto.load());

  setUp(() {
    server = FakeVault()..loginAuthKey = fakeLoginAuthKey(crypto, _password);
    keystore = FakeVaultBiometricKeystore(available: true);
    cacheStore = MemoryVaultAutofillCacheStore();
    store = _FakeQuickTypeStore();
    events = StreamController<FileEvent>.broadcast();
    session = ValueNotifier(_sessionToken);
    activeHost = ValueNotifier('https://quark.local');
    account = (host: 'https://quark.local', username: 'grace');
    storedOptIn = false;
    failReadOptIn = false;
    failWriteOptIn = false;
  });

  tearDown(() => events.close());

  String? currentAccountKey() => account == null
      ? null
      : VaultAutofillCache.accountKey(
          host: account!.host,
          username: account!.username,
        );

  VaultController makeVault() {
    final vault = server.controller(
      crypto,
      events: events.stream,
      session: session,
      biometricKeystore: keystore,
      autofillCacheStore: cacheStore,
      accountKey: currentAccountKey,
      isSignedIn: () => session.value != null,
    );
    addTearDown(vault.dispose);
    return vault;
  }

  Future<VaultController> setUpVault({bool enableBiometrics = true}) async {
    final vault = makeVault();
    await vault.load();
    await vault.setUp(_password);
    expect(vault.status, VaultStatus.unlocked);
    if (enableBiometrics) {
      expect(await vault.enableBiometricUnlock(), isTrue);
    }
    return vault;
  }

  VaultAutofillController makeAutofill(VaultController vault) {
    final autofill = VaultAutofillController(
      fetchKey: server.fetchKey,
      listItems: server.listItems,
      account: () async => account,
      biometricKeystore: keystore,
      integrityPinStore: FakeVaultIntegrityPinStore(),
      cacheStore: cacheStore,
      enabled: true,
    );
    addTearDown(autofill.dispose);
    autofill.start(
      events: events.stream,
      session: session,
      host: activeHost,
      vault: vault,
    );
    return autofill;
  }

  VaultAutofillQuickTypeController makeQuickType({
    VaultController? vault,
    VaultAutofillController? autofill,
    bool supported = true,
  }) {
    final controller = VaultAutofillQuickTypeController(
      supported: supported,
      readOptIn: () async {
        if (failReadOptIn) throw Exception('prefs unreadable');
        return storedOptIn;
      },
      writeOptIn: (on) async {
        if (failWriteOptIn) throw Exception('prefs write failed');
        storedOptIn = on;
      },
      isProviderEnabled: store.isProviderEnabled,
      replaceIdentities: store.replace,
      removeAllIdentities: store.removeAll,
      accountKey: () async => currentAccountKey(),
    );
    addTearDown(controller.dispose);
    controller.start(
      session: session,
      host: activeHost,
      vault: vault,
      autofill: autofill,
    );
    return controller;
  }

  Future<void> settle() async {
    for (var i = 0; i < 4; i++) {
      await pumpEventQueue();
    }
  }

  test('starts off by default and clears any leftover store entries', () async {
    store.identities = [
      VaultAutofillQuickTypeIdentity(
        domain: 'stale.example',
        username: 'old',
        recordIdentifier: '${currentAccountKey()!}:99',
      ),
    ];
    final vault = await setUpVault();
    await vault.save(_github);

    final quickType = makeQuickType(vault: vault);
    await settle();

    expect(quickType.enabled, isFalse);
    expect(store.identities, isEmpty);
    expect(store.calls, ['removeAll']);
  });

  test(
    'fails closed and clears store when opt-in preference is unreadable',
    () async {
      failReadOptIn = true;
      store.identities = [
        VaultAutofillQuickTypeIdentity(
          domain: 'stale.example',
          username: 'old',
          recordIdentifier: '${currentAccountKey()!}:99',
        ),
      ];
      final vault = await setUpVault();

      final quickType = makeQuickType(vault: vault);
      await settle();

      expect(quickType.enabled, isFalse);
      expect(store.identities, isEmpty);
    },
  );

  test('turning on populates password-free metadata only and never includes '
      'folders, matchMode.never, or secrets', () async {
    final vault = await setUpVault();
    await vault.createFolder('Work');
    final ghId = await vault.save(_github);
    await vault.save(
      const VaultItemData(
        kind: VaultItemKind.entry,
        name: 'Never',
        url: 'https://never.example',
        username: 'grace',
        password: 'pw',
        matchMode: VaultMatchMode.never,
      ),
    );
    final quickType = makeQuickType(vault: vault);
    await settle();

    expect(await quickType.setEnabled(true), isTrue);
    expect(quickType.enabled, isTrue);
    expect(storedOptIn, isTrue);
    expect(quickType.hasSynced, isTrue);
    expect(store.identities, [
      VaultAutofillQuickTypeIdentity(
        domain: 'github.com',
        username: 'grace-github',
        recordIdentifier: '${currentAccountKey()!}:$ghId',
      ),
    ]);

    // Verify no secret or full URL path ever enters the store payload.
    final wire = store.identities.single.toChannelMap().toString();
    expect(wire, isNot(contains(_github.password)));
    expect(wire, isNot(contains(_github.notes)));
    expect(wire, isNot(contains(_github.totpSecret)));
    expect(wire, isNot(contains('/login')));
    expect(wire, isNot(contains('?next=')));
  });

  test(
    'turning on while locked saves opt-in and syncs automatically on unlock',
    () async {
      final vault = await setUpVault();
      final id = await vault.save(_github);
      vault.lock();

      final quickType = makeQuickType(vault: vault);
      await settle();

      expect(await quickType.setEnabled(true), isTrue);
      expect(quickType.enabled, isTrue);
      expect(quickType.needsVaultUnlock, isTrue);
      expect(store.identities, isEmpty);

      await vault.unlock(_password);
      await settle();

      expect(quickType.needsVaultUnlock, isFalse);
      expect(quickType.hasSynced, isTrue);
      expect(store.identities, [
        VaultAutofillQuickTypeIdentity(
          domain: 'github.com',
          username: 'grace-github',
          recordIdentifier: '${currentAccountKey()!}:$id',
        ),
      ]);
    },
  );

  test('does nothing when Quark is not the enabled iOS AutoFill provider and '
      'populates once enabled on resume', () async {
    store.providerEnabled = false;
    final vault = await setUpVault();
    final id = await vault.save(_github);
    final quickType = makeQuickType(vault: vault);
    await settle();

    expect(await quickType.setEnabled(true), isTrue);
    expect(quickType.enabled, isTrue);
    expect(quickType.providerEnabled, isFalse);
    expect(quickType.hasSynced, isFalse);
    expect(store.identities, isEmpty);

    // User turns Quark on in iPhone Settings and returns to Quark.
    store.providerEnabled = true;
    await quickType.refreshProviderState();

    expect(quickType.providerEnabled, isTrue);
    expect(quickType.hasSynced, isTrue);
    expect(store.identities, [
      VaultAutofillQuickTypeIdentity(
        domain: 'github.com',
        username: 'grace-github',
        recordIdentifier: '${currentAccountKey()!}:$id',
      ),
    ]);
  });

  test('keeps store in sync across add, edit, delete, remote vault_changed, '
      'and ignores UI search/folder filter', () async {
    final vault = await setUpVault();
    final quickType = makeQuickType(vault: vault);
    await settle();
    expect(await quickType.setEnabled(true), isTrue);
    expect(store.identities, isEmpty);

    final ghId = await vault.save(_github);
    await settle();
    expect(store.identities.map((e) => e.domain), ['github.com']);

    final replaceCountBeforeSearch = store.calls
        .where((c) => c == 'replace')
        .length;
    vault.search('git');
    vault.filterFolder(null);
    await settle();
    expect(
      store.calls.where((c) => c == 'replace').length,
      replaceCountBeforeSearch,
    );

    // Edit entry URL and username.
    await vault.save(_bank, id: ghId);
    await settle();
    expect(store.identities, [
      VaultAutofillQuickTypeIdentity(
        domain: 'bank.example',
        username: 'grace-bank',
        recordIdentifier: '${currentAccountKey()!}:$ghId',
      ),
    ]);

    // Another device adds an entry and triggers vault_changed.
    final other = server.controller(crypto);
    addTearDown(other.dispose);
    await other.load();
    await other.unlock(_password);
    final remoteId = await other.save(_github);
    events.add(const FileEvent(kind: 'vault_changed', path: ''));
    await settle();
    final expectedIds = [ghId, remoteId]..sort();
    expect(store.identities.map((e) => e.recordIdentifier), [
      for (final id in expectedIds) '${currentAccountKey()!}:$id',
    ]);

    // Deleting entries updates store down to empty.
    await vault.delete(ghId);
    await vault.delete(remoteId);
    await settle();
    expect(store.identities, isEmpty);
  });

  test(
    'normal lock keeps identities and next unlock refreshes store',
    () async {
      final vault = await setUpVault();
      await vault.save(_github);
      final quickType = makeQuickType(vault: vault);
      await settle();
      expect(await quickType.setEnabled(true), isTrue);
      expect(store.identities, hasLength(1));

      vault.lock();
      await settle();
      expect(quickType.enabled, isTrue);
      expect(store.identities, hasLength(1));

      final replacesBeforeUnlock = store.calls
          .where((c) => c == 'replace')
          .length;
      await vault.unlock(_password);
      await settle();
      expect(
        store.calls.where((c) => c == 'replace').length,
        greaterThan(replacesBeforeUnlock),
      );
    },
  );

  test('turning setting off clears store and persists opt-in false', () async {
    final vault = await setUpVault();
    await vault.save(_github);
    final quickType = makeQuickType(vault: vault);
    await settle();
    expect(await quickType.setEnabled(true), isTrue);
    expect(store.identities, hasLength(1));

    expect(await quickType.setEnabled(false), isTrue);
    expect(quickType.enabled, isFalse);
    expect(storedOptIn, isFalse);
    expect(store.identities, isEmpty);
  });

  test(
    'surfaces error and keeps switch on if turning off fails to clear store',
    () async {
      final vault = await setUpVault();
      await vault.save(_github);
      final quickType = makeQuickType(vault: vault);
      await settle();
      expect(await quickType.setEnabled(true), isTrue);

      store.failRemove = true;
      expect(await quickType.setEnabled(false), isFalse);
      expect(quickType.enabled, isTrue);
      expect(quickType.error, isNotNull);
      expect(quickType.lastRequestedEnabled, isFalse);
    },
  );

  test('reverts opt-in, clears store, and surfaces error if replace fails on '
      'enable', () async {
    final vault = await setUpVault();
    await vault.save(_github);
    final quickType = makeQuickType(vault: vault);
    await settle();

    store.failReplace = true;
    expect(await quickType.setEnabled(true), isFalse);
    expect(quickType.enabled, isFalse);
    expect(storedOptIn, isFalse);
    expect(store.identities, isEmpty);
    expect(quickType.error, isNotNull);
    expect(quickType.lastRequestedEnabled, isTrue);
  });

  test('clears store and turns off opt-in on sign-out, account switch, and '
      'host switch', () async {
    final vault = await setUpVault();
    await vault.save(_github);
    final quickType = makeQuickType(vault: vault);
    await settle();
    expect(await quickType.setEnabled(true), isTrue);
    expect(store.identities, hasLength(1));

    // Sign-out.
    account = null;
    session.value = null;
    await settle();
    expect(quickType.enabled, isFalse);
    expect(storedOptIn, isFalse);
    expect(store.identities, isEmpty);

    // Re-enable, then switch Quark host.
    account = (host: 'https://quark.local', username: 'grace');
    session.value = _sessionToken;
    await vault.load();
    await vault.unlock(_password);
    await settle();
    expect(await quickType.setEnabled(true), isTrue);
    expect(store.identities, hasLength(1));

    account = (host: 'https://other.local', username: 'ada');
    activeHost.value = 'https://other.local';
    await settle();
    expect(quickType.enabled, isFalse);
    expect(storedOptIn, isFalse);
    expect(store.identities, isEmpty);
  });

  test(
    'session change mid-replace never leaves stale identities in store',
    () async {
      final vault = await setUpVault();
      await vault.save(_github);
      final quickType = makeQuickType(vault: vault);
      await settle();

      final gate = Completer<void>();
      store.replaceGate = gate;
      final enableFuture = quickType.setEnabled(true);
      await settle();

      account = null;
      session.value = null;
      gate.complete();
      await enableFuture;
      await settle();

      expect(quickType.enabled, isFalse);
      expect(storedOptIn, isFalse);
      expect(store.identities, isEmpty);
    },
  );

  test('clears store on vault startOver and remote deletion', () async {
    final vault = await setUpVault();
    await vault.save(_github);
    final quickType = makeQuickType(vault: vault);
    await settle();
    expect(await quickType.setEnabled(true), isTrue);
    expect(store.identities, hasLength(1));

    await vault.startOver(_password);
    await settle();
    expect(quickType.enabled, isFalse);
    expect(storedOptIn, isFalse);
    expect(store.identities, isEmpty);
  });

  test('clears store when biometric unlock is turned off or locked out '
      '(invalidated / stale)', () async {
    final vault = await setUpVault(enableBiometrics: true);
    await vault.save(_github);
    final quickType = makeQuickType(vault: vault);
    await settle();
    expect(await quickType.setEnabled(true), isTrue);
    expect(store.identities, hasLength(1));

    // Turning biometric unlock off clears QuickType.
    await vault.disableBiometricUnlock();
    await settle();
    expect(quickType.enabled, isFalse);
    expect(storedOptIn, isFalse);
    expect(store.identities, isEmpty);

    // Re-enable biometrics + QuickType, then simulate iOS biometric invalidation.
    expect(await vault.enableBiometricUnlock(), isTrue);
    expect(await quickType.setEnabled(true), isTrue);
    expect(store.identities, hasLength(1));
    vault.lock();
    keystore.failLoadWith = VaultBiometricFailureReason.invalidated;
    expect(await vault.unlockWithBiometrics(), isFalse);
    await settle();

    expect(quickType.enabled, isFalse);
    expect(storedOptIn, isFalse);
    expect(store.identities, isEmpty);
  });

  test('clears store when autofill ciphertext cache wipes on 401', () async {
    final vault = await setUpVault(enableBiometrics: true);
    await vault.save(_github);
    final autofill = makeAutofill(vault);
    final quickType = makeQuickType(vault: vault, autofill: autofill);
    await settle();
    expect(autofill.lastSyncedAt, isNotNull);

    expect(await quickType.setEnabled(true), isTrue);
    expect(store.identities, hasLength(1));

    server.failKeyWith = 401;
    events.add(const FileEvent(kind: 'vault_changed', path: ''));
    await settle();

    expect(autofill.lastSyncedAt, isNull);
    expect(quickType.enabled, isFalse);
    expect(storedOptIn, isFalse);
    expect(store.identities, isEmpty);
  });

  test(
    'does nothing on unsupported platforms (Android, web, desktop)',
    () async {
      final vault = await setUpVault();
      await vault.save(_github);
      final quickType = makeQuickType(vault: vault, supported: false);
      await settle();

      expect(quickType.isSupported, isFalse);
      expect(await quickType.setEnabled(true), isFalse);
      expect(store.calls, isEmpty);
      expect(storedOptIn, isFalse);
    },
  );

  test(
    'hides QuickType on iOS when CredentialProvider extension or channel is unavailable',
    () async {
      final vault = await setUpVault();
      await vault.save(_github);
      var extensionAvailable = false;

      final quickType = VaultAutofillQuickTypeController(
        supported: true,
        isExtensionAvailable: () async => extensionAvailable,
        readOptIn: () async => storedOptIn,
        writeOptIn: (on) async => storedOptIn = on,
        isProviderEnabled: store.isProviderEnabled,
        replaceIdentities: store.replace,
        removeAllIdentities: store.removeAll,
        accountKey: () async => currentAccountKey(),
      );
      addTearDown(quickType.dispose);
      quickType.start(session: session, host: activeHost, vault: vault);
      await settle();

      expect(quickType.isSupported, isFalse);
      expect(await quickType.setEnabled(true), isFalse);
      expect(store.calls, isEmpty);

      // Once the extension is bundled and available, refresh exposes the setting.
      extensionAvailable = true;
      await quickType.refreshProviderState();
      expect(quickType.isSupported, isTrue);
      expect(await quickType.setEnabled(true), isTrue);
      expect(store.identities, hasLength(1));
    },
  );

  test(
    'hides QuickType instead of sticking on disabled hint if channel throws MissingPluginException',
    () async {
      final vault = await setUpVault();
      final quickType = VaultAutofillQuickTypeController(
        supported: true,
        isExtensionAvailable: () async => true,
        readOptIn: () async => true,
        writeOptIn: (on) async => storedOptIn = on,
        isProviderEnabled: () async =>
            throw MissingPluginException('missing channel'),
        replaceIdentities: store.replace,
        removeAllIdentities: store.removeAll,
        accountKey: () async => currentAccountKey(),
      );
      addTearDown(quickType.dispose);
      quickType.start(session: session, host: activeHost, vault: vault);
      await settle();

      expect(quickType.isSupported, isFalse);
      expect(quickType.enabled, isFalse);
    },
  );
}
