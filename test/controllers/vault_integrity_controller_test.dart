import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/vault_autofill_controller.dart';
import 'package:quark/controllers/vault_controller.dart';
import 'package:quark/models/vault_item.dart';
import 'package:quark/services/account_crypto.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/services/vault_biometric_keystore.dart';
import 'package:quark/services/vault_integrity.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/vault_export.dart';

import '../support/fake_vault.dart';
import '../support/fake_vault_biometric_keystore.dart';
import '../support/fake_vault_integrity_pin_store.dart';

const _password = 'correct horse battery staple';

void main() {
  late AccountCrypto crypto;
  late FakeVault server;
  late FakeVaultIntegrityPinStore pinStore;
  late StreamController<FileEvent> events;
  late ValueNotifier<String?> session;
  late DateTime clock;

  final accountKey = vaultBiometricAccountKey(
    host: 'https://quark.local',
    username: 'ada',
  )!;

  setUpAll(() async => crypto = await AccountCrypto.load());

  setUp(() {
    server = FakeVault()..loginAuthKey = fakeLoginAuthKey(crypto, _password);
    pinStore = FakeVaultIntegrityPinStore();
    events = StreamController<FileEvent>.broadcast();
    session = ValueNotifier<String?>('token');
    clock = DateTime.utc(2026, 12, 24, 10, 0);
  });

  tearDown(() => events.close());

  VaultController makeController({
    FakeVault? vaultServer,
    FakeVaultIntegrityPinStore? pins,
  }) {
    final c = (vaultServer ?? server).controller(
      crypto,
      events: events.stream,
      session: session,
      integrityPinStore: pins ?? pinStore,
      now: () => clock,
      accountKey: () => accountKey,
    );
    addTearDown(c.dispose);
    return c;
  }

  const bankEntry = VaultItemData(
    kind: VaultItemKind.entry,
    name: 'Example Bank',
    url: 'https://bank.example/login',
    username: 'ada@example.com',
    password: 'bank-password-1',
  );

  const mailEntry = VaultItemData(
    kind: VaultItemKind.entry,
    name: 'Email',
    url: 'https://mail.example/login',
    username: 'ada@example.com',
    password: 'mail-password-1',
  );

  test(
    'bootstraps pre-manifest vault to counter 1 on first unlock and pins head',
    () async {
      // Seed a pre-manifest vault (items written via legacy route, manifest == null).
      final legacy = server.controller(
        crypto,
        useAtomicCommits: false,
        integrityPinStore: FakeVaultIntegrityPinStore(),
      );
      addTearDown(legacy.dispose);
      await legacy.load();
      await legacy.setUp(_password);
      await legacy.save(bankEntry);
      expect(server.manifest, isNull);
      expect(server.manifestCounter, 0);

      // New device unlocks -> bootstraps counter 1 and writes pin.
      final device = makeController();
      await device.load();
      await device.unlock(_password);

      expect(device.status, VaultStatus.unlocked);
      expect(device.integrityAlert, isNull);
      expect(device.manifestCounter, 1);
      expect(server.manifestCounter, 1);
      expect(server.manifest, isNotNull);
      expect(pinStore.pins[accountKey]?.counter, 1);
    },
  );

  test(
    'second device edits advance counter monotonically with no warning',
    () async {
      final phonePins = FakeVaultIntegrityPinStore();
      final desktopPins = FakeVaultIntegrityPinStore();

      final phone = makeController(pins: phonePins);
      await phone.load();
      await phone.setUp(_password);
      final bankId = await phone.save(bankEntry);
      expect(phone.manifestCounter, 1);
      expect(phonePins.pins[accountKey]?.counter, 1);

      // Desktop opens for the first time (TOFU) -> verifies and pins counter 1.
      final desktop = makeController(pins: desktopPins);
      await desktop.load();
      await desktop.unlock(_password);
      expect(desktop.integrityAlert, isNull);
      expect(desktopPins.pins[accountKey]?.counter, 1);

      // Phone makes two more edits (counters 2 and 3).
      await phone.save(mailEntry);
      await phone.save(
        bankEntry.copyWith(password: 'bank-password-2'),
        id: bankId,
      );
      expect(server.manifestCounter, 3);

      // Desktop refreshes -> advances pin to 3 with zero warning.
      await desktop.load();
      expect(desktop.integrityAlert, isNull);
      expect(desktop.manifestCounter, 3);
      expect(desktopPins.pins[accountKey]?.counter, 3);
      expect(desktop.entries, hasLength(2));
    },
  );

  test(
    'concurrent 409 retries unrelated edits and flags same-item conflicts',
    () async {
      final phonePins = FakeVaultIntegrityPinStore();
      final desktopPins = FakeVaultIntegrityPinStore();

      final phone = makeController(pins: phonePins);
      await phone.load();
      await phone.setUp(_password);
      final bankId = await phone.save(bankEntry);
      final mailId = await phone.save(mailEntry);

      final desktop = makeController(pins: desktopPins);
      await desktop.load();
      await desktop.unlock(_password);
      expect(desktop.manifestCounter, 2);

      // Phone edits mailEntry (counter 2 -> 3) while desktop still thinks counter is 2.
      await phone.save(
        mailEntry.copyWith(password: 'mail-password-2'),
        id: mailId,
      );
      expect(server.manifestCounter, 3);

      // Desktop edits bankEntry (unrelated item) -> 409 -> refreshes -> retries -> commits counter 4!
      await desktop.save(
        bankEntry.copyWith(password: 'bank-password-2'),
        id: bankId,
      );
      expect(server.manifestCounter, 4);
      expect(desktop.manifestCounter, 4);
      expect(desktop.itemById(mailId)!.data.password, 'mail-password-2');
      expect(desktop.itemById(bankId)!.data.password, 'bank-password-2');

      // Now phone (stale at counter 3) tries to edit bankEntry (same item desktop changed) -> conflict!
      await expectLater(
        phone.save(bankEntry.copyWith(password: 'phone-overwrite'), id: bankId),
        throwsA(
          isA<MessageException>().having(
            (e) => e.message,
            'message',
            Errors.vaultItemChanged,
          ),
        ),
      );
      // Desktop's edit is preserved, not overwritten.
      expect(phone.itemById(bankId)!.data.password, 'bank-password-2');
      expect(server.manifestCounter, 4);
    },
  );

  test(
    'whole-vault rollback / backup restore pauses writes, keeps entries readable, never lowers pin silently, and resumes after confirmation',
    () async {
      final c = makeController();
      await c.load();
      await c.setUp(_password);
      await c.save(bankEntry);
      expect(server.manifestCounter, 1);

      // Take a backup snapshot at counter 1.
      final backupManifest = Uint8List.fromList(server.manifest!);
      final backupItems = {
        for (final entry in server.items.entries) entry.key: entry.value,
      };

      // Advance vault to counter 2 later in the day.
      clock = DateTime.utc(2026, 12, 24, 15, 30);
      await c.save(mailEntry);
      expect(server.manifestCounter, 2);
      expect(pinStore.pins[accountKey]?.counter, 2);

      // Server rolls back to counter 1 backup snapshot.
      server.items
        ..clear()
        ..addAll(backupItems);
      server.manifest = backupManifest;
      server.manifestCounter = 1;

      await c.load();
      expect(c.integrityAlert, isNotNull);
      expect(c.integrityAlert!.kind, VaultIntegrityProblemKind.rollback);
      expect(c.integrityAlert!.servedCounter, 1);
      expect(c.integrityAlert!.pinnedCounter, 2);
      expect(c.writesPaused, isTrue);

      // Entries remain readable and exportable (no silent lockout).
      expect(c.entries.map((e) => e.data.name), ['Example Bank']);
      expect(c.export(VaultExportFormat.json), contains('Example Bank'));

      // Writes are paused.
      await expectLater(
        c.save(mailEntry),
        throwsA(
          isA<MessageException>().having(
            (e) => e.message,
            'message',
            Errors.vaultWritesPaused,
          ),
        ),
      );

      // Pin was NOT silently lowered.
      expect(pinStore.pins[accountKey]?.counter, 2);

      // Explicit user confirmation adopts the restored version and resumes writes.
      await c.acceptIntegrityAlert();
      expect(c.integrityAlert, isNull);
      expect(c.writesPaused, isFalse);
      expect(pinStore.pins[accountKey]?.counter, 1);

      await c.save(mailEntry);
      expect(server.manifestCounter, 2);
      expect(pinStore.pins[accountKey]?.counter, 2);
    },
  );

  test(
    'head pin survives sign-out (401 wipe resistance) and catches rollback after re-sign-in',
    () async {
      final c = makeController();
      await c.load();
      await c.setUp(_password);
      await c.save(bankEntry);
      final backupManifest = Uint8List.fromList(server.manifest!);
      final backupItems = Map<int, VaultCiphertext>.of(server.items);

      await c.save(mailEntry);
      expect(pinStore.pins[accountKey]?.counter, 2);

      // Simulate forced sign-out / 401 session revocation.
      session.value = null;
      expect(pinStore.pins[accountKey]?.counter, 2);

      // Server rolls back while user is signed out.
      server.items
        ..clear()
        ..addAll(backupItems);
      server.manifest = backupManifest;
      server.manifestCounter = 1;

      // User signs back in and unlocks -> rollback MUST still be caught!
      session.value = 'new-token';
      await c.load();
      await c.unlock(_password);
      expect(c.integrityAlert, isNotNull);
      expect(c.integrityAlert!.kind, VaultIntegrityProblemKind.rollback);
      expect(c.writesPaused, isTrue);
    },
  );

  test(
    'detects swapped and dropped items, flags affected rows, and pauses autofill cache',
    () async {
      final bioStore = FakeVaultBiometricKeystore(available: true);
      final cacheStore = MemoryVaultAutofillCacheStore();
      final c = server.controller(
        crypto,
        events: events.stream,
        session: session,
        biometricKeystore: bioStore,
        autofillCacheStore: cacheStore,
        integrityPinStore: pinStore,
        now: () => clock,
        accountKey: () => accountKey,
      );
      addTearDown(c.dispose);

      final autofill = VaultAutofillController(
        fetchKey: server.fetchKey,
        fetchState: server.fetchState,
        account: () async => (host: 'https://quark.local', username: 'ada'),
        biometricKeystore: bioStore,
        integrityPinStore: pinStore,
        cacheStore: cacheStore,
        now: () => clock,
        enabled: true,
      );
      addTearDown(autofill.dispose);

      await c.load();
      await c.setUp(_password);
      final id1 = await c.save(bankEntry);
      final id2 = await c.save(mailEntry);
      await c.enableBiometricUnlock();

      autofill.start(events: events.stream, session: session, vault: c);
      await autofill.refresh();
      expect(cacheStore.files, isNotEmpty);

      // Swap ciphertexts between id1 and id2 on the server!
      final orig1 = server.items[id1]!;
      final orig2 = server.items[id2]!;
      server.items[id1] = VaultCiphertext(
        id: id1,
        ciphertext: orig2.ciphertext,
        nonce: orig2.nonce,
      );
      server.items[id2] = VaultCiphertext(
        id: id2,
        ciphertext: orig1.ciphertext,
        nonce: orig1.nonce,
      );

      await c.load();
      expect(c.integrityAlert, isNotNull);
      expect(c.integrityAlert!.kind, VaultIntegrityProblemKind.tampered);
      expect(c.affectedEntryIds, {id1, id2});
      expect(c.visibleRows.every((r) => r.flagged), isTrue);
      expect(c.writesPaused, isTrue);

      // Autofill cache was wiped / paused on integrity alert.
      await autofill.refresh();
      expect(cacheStore.files, isEmpty);

      // Drop id2 as well -> missingCount == 1, altered == {id1}.
      server.items.remove(id2);
      await c.load();
      expect(c.integrityAlert!.missingCount, 1);
      expect(c.integrityAlert!.alteredItemIds, {id1});

      // Escape hatch: explicit confirmation commits a clean manifest over what's here.
      await c.acceptIntegrityAlert();
      expect(c.integrityAlert, isNull);
      expect(c.writesPaused, isFalse);
      expect(server.manifestCounter, 3);
    },
  );

  test('detects vault replaced via Start over on another device', () async {
    final deviceAPins = FakeVaultIntegrityPinStore();
    final deviceBPins = FakeVaultIntegrityPinStore();

    final deviceA = makeController(pins: deviceAPins);
    await deviceA.load();
    await deviceA.setUp(_password);
    await deviceA.save(bankEntry);
    expect(deviceAPins.pins[accountKey], isNotNull);

    // Device B starts over and sets up a brand-new vault with a new vaultKey.
    final deviceB = makeController(pins: deviceBPins);
    await deviceB.load();
    await deviceB.startOver(_password);
    await deviceB.setUp(_password);
    await deviceB.save(mailEntry);

    // Device A locks and unlocks the replaced vault -> flags replaced!
    deviceA.lock();
    await deviceA.load();
    await deviceA.unlock(_password);
    expect(deviceA.integrityAlert, isNotNull);
    expect(deviceA.integrityAlert!.kind, VaultIntegrityProblemKind.replaced);
    expect(deviceA.writesPaused, isTrue);

    await deviceA.acceptIntegrityAlert();
    expect(deviceA.integrityAlert, isNull);
    expect(deviceA.writesPaused, isFalse);
  });

  test('counts unopenable items instead of silently skipping them', () async {
    final c = makeController();
    await c.load();
    await c.setUp(_password);
    await c.save(bankEntry);

    // Add a valid item with an unsupported future formatVersion=2 and commit a
    // matching manifest so we specifically test the unopenable count.
    server.items[999] = VaultCiphertext(
      id: 999,
      ciphertext: Uint8List.fromList(List.filled(48, 5)),
      nonce: Uint8List.fromList(List.filled(24, 5)),
      formatVersion: 2,
    );
    // Clear manifest & pin so device bootstraps with both items present.
    server.manifest = null;
    server.manifestCounter = 0;
    pinStore.pins.clear();

    await c.load();
    expect(c.unopenableCount, 1);
    expect(c.entries.map((e) => e.data.name), ['Example Bank']);
  });

  test('batches imports into one atomic commit', () async {
    final c = makeController();
    await c.load();
    await c.setUp(_password);
    final counterBefore = server.manifestCounter;

    const csv =
        'name,url,username,password,note,folder\n'
        'Alpha,https://alpha.example,a,pw1,,Work\n'
        'Beta,https://beta.example,b,pw2,,Work\n'
        'Gamma,https://gamma.example,g,pw3,,Personal\n';

    final result = await c.import(csv);
    expect(result.imported, 3);
    expect(result.errors, isEmpty);
    // All 3 entries + 2 folders committed in one atomic counter step.
    expect(server.manifestCounter, counterBefore + 1);
    expect(pinStore.pins[accountKey]?.counter, server.manifestCounter);
  });

  test(
    'fails closed on corrupt head pin rather than falling back to first-sync TOFU',
    () async {
      final seed = makeController();
      await seed.load();
      await seed.setUp(_password);
      await seed.save(bankEntry);
      expect(server.manifestCounter, 1);

      final corruptPins = FakeVaultIntegrityPinStore()
        ..corruptAccounts.add(accountKey);
      final device = makeController(pins: corruptPins);
      await device.load();
      await device.unlock(_password);

      expect(device.status, VaultStatus.unlocked);
      expect(device.integrityAlert, isNotNull);
      expect(device.integrityAlert!.kind, VaultIntegrityProblemKind.pinCorrupt);
      expect(device.writesPaused, isTrue);
      // Corrupt pin must NOT be silently overwritten without user confirmation.
      expect(corruptPins.writeCount, 0);
      expect(corruptPins.pins[accountKey], isNull);
      // Entries remain readable and exportable.
      expect(device.entries.map((e) => e.data.name), ['Example Bank']);

      await expectLater(
        device.save(mailEntry),
        throwsA(
          isA<MessageException>().having(
            (e) => e.message,
            'message',
            Errors.vaultWritesPaused,
          ),
        ),
      );

      // Explicit confirmation repairs the local pin and resumes writes.
      await device.acceptIntegrityAlert();
      expect(device.integrityAlert, isNull);
      expect(device.writesPaused, isFalse);
      expect(corruptPins.pins[accountKey]?.counter, 1);
    },
  );

  test(
    'refuses silent pre-manifest bootstrap when existing head pin is corrupt or unreadable',
    () async {
      final legacy = server.controller(
        crypto,
        useAtomicCommits: false,
        integrityPinStore: FakeVaultIntegrityPinStore(),
      );
      addTearDown(legacy.dispose);
      await legacy.load();
      await legacy.setUp(_password);
      await legacy.save(bankEntry);
      expect(server.manifest, isNull);
      expect(server.manifestCounter, 0);

      final corruptPins = FakeVaultIntegrityPinStore()
        ..corruptAccounts.add(accountKey);
      final device = makeController(pins: corruptPins);
      await device.load();
      await device.unlock(_password);

      expect(device.integrityAlert, isNotNull);
      expect(device.integrityAlert!.kind, VaultIntegrityProblemKind.pinCorrupt);
      expect(device.writesPaused, isTrue);
      expect(server.manifest, isNull);
      expect(server.manifestCounter, 0);
      expect(corruptPins.writeCount, 0);
    },
  );

  test(
    'fails closed on head-pin storage read errors and never overwrites a higher pin',
    () async {
      final c = makeController();
      await c.load();
      await c.setUp(_password);
      await c.save(bankEntry);
      final backupManifest = Uint8List.fromList(server.manifest!);
      final backupItems = Map<int, VaultCiphertext>.of(server.items);

      await c.save(mailEntry);
      expect(pinStore.pins[accountKey]?.counter, 2);

      // Server rolls back to counter 1 while local keystore is temporarily unreadable.
      server.items
        ..clear()
        ..addAll(backupItems);
      server.manifest = backupManifest;
      server.manifestCounter = 1;
      pinStore.failReads = true;

      c.lock();
      await c.load();
      await c.unlock(_password);

      expect(c.integrityAlert, isNotNull);
      expect(c.integrityAlert!.kind, VaultIntegrityProblemKind.pinStorageError);
      expect(c.writesPaused, isTrue);
      expect(pinStore.pins[accountKey]?.counter, 2);

      // Calling acceptIntegrityAlert while storage still fails throws and keeps alert active.
      await expectLater(
        c.acceptIntegrityAlert(),
        throwsA(isA<VaultIntegrityPinStorageException>()),
      );
      expect(c.writesPaused, isTrue);
      expect(pinStore.pins[accountKey]?.counter, 2);

      // Once storage recovers, refreshing reads counter 2 and catches the rollback!
      pinStore.failReads = false;
      await c.load();
      expect(c.integrityAlert, isNotNull);
      expect(c.integrityAlert!.kind, VaultIntegrityProblemKind.rollback);
      expect(c.writesPaused, isTrue);
      expect(pinStore.pins[accountKey]?.counter, 2);
    },
  );

  test(
    'surfaces pinStorageError when persisting a new head pin fails on unlock or mutation',
    () async {
      final phonePins = FakeVaultIntegrityPinStore();
      final phone = makeController(pins: phonePins);
      await phone.load();
      await phone.setUp(_password);
      await phone.save(bankEntry);
      expect(server.manifestCounter, 1);

      // First-sync device fails to persist its initial head pin.
      final brokenPins = FakeVaultIntegrityPinStore()..failWrites = true;
      final desktop = makeController(pins: brokenPins);
      await desktop.load();
      await desktop.unlock(_password);

      expect(desktop.status, VaultStatus.unlocked);
      expect(desktop.integrityAlert, isNotNull);
      expect(
        desktop.integrityAlert!.kind,
        VaultIntegrityProblemKind.pinStorageError,
      );
      expect(desktop.writesPaused, isTrue);
      expect(brokenPins.pins[accountKey], isNull);

      // Once storage recovers, refresh persists the pin and resumes writes.
      brokenPins.failWrites = false;
      await desktop.load();
      expect(desktop.integrityAlert, isNull);
      expect(desktop.writesPaused, isFalse);
      expect(brokenPins.pins[accountKey]?.counter, 1);

      // Now simulate a write failure when persisting an updated pin after save().
      brokenPins.failWrites = true;
      await expectLater(
        desktop.save(mailEntry),
        throwsA(isA<VaultIntegrityPinStorageException>()),
      );
      expect(
        Errors.vault(
          const VaultIntegrityPinStorageException('write failed'),
          'save the entry',
        ),
        Errors.vaultIntegrityPinStorageFailed,
      );
      expect(desktop.integrityAlert, isNotNull);
      expect(
        desktop.integrityAlert!.kind,
        VaultIntegrityProblemKind.pinStorageError,
      );
      expect(desktop.writesPaused, isTrue);
    },
  );
}
