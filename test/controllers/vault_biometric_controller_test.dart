import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/vault_controller.dart';
import 'package:quark/models/vault_item.dart';
import 'package:quark/models/vault_key.dart';
import 'package:quark/services/account_crypto.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/services/vault_biometric_keystore.dart';
import 'package:quark/utils/error_text.dart';

import '../support/fake_vault.dart';
import '../support/fake_vault_biometric_keystore.dart';

const _password = 'correct horse battery staple';

void main() {
  late AccountCrypto crypto;
  late FakeVault server;
  late FakeVaultBiometricKeystore keystore;
  late StreamController<FileEvent> events;
  late ValueNotifier<String?> session;
  late String? currentHost;
  late String? currentUsername;

  setUpAll(() async => crypto = await AccountCrypto.load());

  setUp(() {
    server = FakeVault()..loginAuthKey = fakeLoginAuthKey(crypto, _password);
    keystore = FakeVaultBiometricKeystore(available: true);
    events = StreamController<FileEvent>.broadcast();
    session = ValueNotifier('token-1');
    currentHost = 'https://quark.local';
    currentUsername = 'grace';
  });

  tearDown(() => events.close());

  String? currentAccountKey() =>
      vaultBiometricAccountKey(host: currentHost, username: currentUsername);

  VaultController makeController({
    Duration autoLockAfter = const Duration(minutes: 15),
    Future<Uint8List> Function()? authSalt,
  }) {
    final c = server.controller(
      crypto,
      events: events.stream,
      session: session,
      autoLockAfter: autoLockAfter,
      authSalt: authSalt,
      biometricKeystore: keystore,
      accountKey: currentAccountKey,
      isSignedIn: () => session.value != null,
    );
    addTearDown(c.dispose);
    return c;
  }

  const entry = VaultItemData(
    kind: VaultItemKind.entry,
    name: 'Bank',
    url: 'https://bank.example',
    username: 'grace',
    password: 'super-secret-password',
  );

  test('biometric unlock is opt-in per device, off by default, and never '
      'sends the key to the server', () async {
    final c = makeController();
    await c.load();
    await c.setUp(_password);
    await c.save(entry);

    expect(c.biometricAvailable, isTrue);
    expect(c.biometricEnabled, isFalse);
    expect(c.shouldOfferBiometricUnlock, isTrue);
    expect(keystore.stored, isEmpty);

    final enabled = await c.enableBiometricUnlock();
    expect(enabled, isTrue);
    expect(c.biometricEnabled, isTrue);
    expect(c.shouldOfferBiometricUnlock, isFalse);

    final accountKey = currentAccountKey()!;
    expect(keystore.stored.keys, [accountKey]);
    final storedKey = keystore.stored[accountKey]!.key;
    expect(storedKey, hasLength(32));
    for (final body in server.sent) {
      expect(body, isNot(contains(base64Encode(storedKey))));
    }
  });

  test('unlocks with biometrics without asking for the password', () async {
    final first = makeController();
    await first.load();
    await first.setUp(_password);
    await first.save(entry);
    expect(await first.enableBiometricUnlock(), isTrue);

    // Fresh controller simulates reopening /vault while locked.
    final second = makeController();
    await second.load();
    expect(second.status, VaultStatus.locked);
    expect(second.canUnlockWithBiometrics, isTrue);
    expect(second.shouldAutoPromptBiometric, isTrue);

    final ok = await second.unlockWithBiometrics();
    expect(ok, isTrue);
    expect(second.status, VaultStatus.unlocked);
    expect(second.entries.single.data.name, 'Bank');
    expect(second.entries.single.data.password, 'super-secret-password');
    expect(second.formError, isNull);
  });

  test('manual lock and idle lock forget in-memory key but keep keystore '
      'entry without auto-prompting again', () async {
    final c = makeController(autoLockAfter: const Duration(milliseconds: 40));
    await c.load();
    await c.setUp(_password);
    await c.save(entry);
    await c.enableBiometricUnlock();

    c.lock();
    expect(c.status, VaultStatus.locked);
    expect(c.entries, isEmpty);
    expect(c.canUnlockWithBiometrics, isTrue);
    expect(c.shouldAutoPromptBiometric, isFalse);
    expect(keystore.stored, isNotEmpty);

    // Re-unlock with biometrics, then let the idle timer lock it.
    expect(await c.unlockWithBiometrics(), isTrue);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(c.status, VaultStatus.locked);
    expect(c.canUnlockWithBiometrics, isTrue);
    expect(c.shouldAutoPromptBiometric, isFalse);
    expect(keystore.stored, isNotEmpty);
  });

  test('turning off biometric unlock deletes the cached key', () async {
    final c = makeController();
    await c.load();
    await c.setUp(_password);
    await c.enableBiometricUnlock();
    expect(keystore.stored, isNotEmpty);

    await c.disableBiometricUnlock();

    expect(c.biometricEnabled, isFalse);
    expect(keystore.stored, isEmpty);
  });

  test('canceling biometrics leaves the vault locked with no error', () async {
    final c = makeController();
    await c.load();
    await c.setUp(_password);
    await c.enableBiometricUnlock();
    c.lock();

    keystore.failLoadWith = VaultBiometricFailureReason.canceled;
    final ok = await c.unlockWithBiometrics();

    expect(ok, isFalse);
    expect(c.status, VaultStatus.locked);
    expect(c.formError, isNull);
    expect(c.biometricNotice, isNull);
    expect(c.biometricEnabled, isTrue);
    expect(keystore.stored, isNotEmpty);
  });

  test('enrollment change invalidates the cached key and falls back to '
      'password with plain copy', () async {
    final c = makeController();
    await c.load();
    await c.setUp(_password);
    await c.enableBiometricUnlock();
    c.lock();

    keystore.failLoadWith = VaultBiometricFailureReason.invalidated;
    final ok = await c.unlockWithBiometrics();

    expect(ok, isFalse);
    expect(c.status, VaultStatus.locked);
    expect(c.biometricEnabled, isFalse);
    expect(c.canUnlockWithBiometrics, isFalse);
    expect(keystore.stored, isEmpty);
    expect(
      c.formError,
      isA<MessageException>().having(
        (e) => e.message,
        'message',
        Errors.vaultBiometricChanged,
      ),
    );

    // Password fallback still unlocks the vault.
    await c.unlock(_password);
    expect(c.status, VaultStatus.unlocked);
  });

  test(
    'vault replaced from another session invalidates stale cached key',
    () async {
      final c = makeController();
      await c.load();
      await c.setUp(_password);
      await c.save(entry);
      await c.enableBiometricUnlock();
      c.lock();

      // Another device deletes and recreates the vault with a new key & item.
      await server.deleteVault(server.loginAuthKey!);
      final other = server.controller(
        crypto,
        authSalt: () async => fakeVaultSalt,
      );
      addTearDown(other.dispose);
      await other.load();
      await other.setUp(_password);
      await other.save(entry);

      await c.load();
      final ok = await c.unlockWithBiometrics();

      expect(ok, isFalse);
      expect(c.status, VaultStatus.locked);
      expect(c.biometricEnabled, isFalse);
      expect(keystore.stored, isEmpty);
      expect(
        c.formError,
        isA<MessageException>().having(
          (e) => e.message,
          'message',
          Errors.vaultBiometricStale,
        ),
      );
    },
  );

  group('clearing events leave no key in the keystore', () {
    test('sign-out deletes the cached key', () async {
      final c = makeController();
      await c.load();
      await c.setUp(_password);
      await c.enableBiometricUnlock();
      expect(keystore.stored, isNotEmpty);

      session.value = null;
      await pumpEventQueue();

      expect(keystore.stored, isEmpty);
      expect(c.biometricEnabled, isFalse);
    });

    test('switching Quark deletes the previous account cached key', () async {
      final c = makeController();
      await c.load();
      await c.setUp(_password);
      await c.enableBiometricUnlock();
      final oldAccountKey = currentAccountKey()!;
      expect(keystore.stored.containsKey(oldAccountKey), isTrue);

      currentHost = 'https://other-quark.local';
      session.value = 'token-2';
      await pumpEventQueue();

      expect(keystore.stored.containsKey(oldAccountKey), isFalse);
      expect(keystore.deletedKeys, contains(oldAccountKey));
    });

    test(
      'switching account on the same Quark deletes the cached key',
      () async {
        final c = makeController();
        await c.load();
        await c.setUp(_password);
        await c.enableBiometricUnlock();
        final oldAccountKey = currentAccountKey()!;

        currentUsername = 'bob';
        session.value = 'token-bob';
        await pumpEventQueue();

        expect(keystore.stored.containsKey(oldAccountKey), isFalse);
        expect(keystore.deletedKeys, contains(oldAccountKey));
      },
    );

    test('startOver deletes the cached key', () async {
      final c = makeController();
      await c.load();
      await c.setUp(_password);
      await c.enableBiometricUnlock();
      expect(keystore.stored, isNotEmpty);

      await c.startOver(_password);

      expect(c.status, VaultStatus.noVault);
      expect(keystore.stored, isEmpty);
      expect(c.biometricEnabled, isFalse);
    });

    test('vault deleted from another session deletes the cached key', () async {
      final c = makeController();
      await c.load();
      await c.setUp(_password);
      await c.enableBiometricUnlock();
      expect(keystore.stored, isNotEmpty);

      await server.deleteVault(server.loginAuthKey!);
      events.add(
        const FileEvent(kind: 'vault_changed', path: '', data: {'itemId': 0}),
      );
      await pumpEventQueue();

      expect(c.status, VaultStatus.noVault);
      expect(keystore.stored, isEmpty);
      expect(c.biometricEnabled, isFalse);
    });
  });

  test('password change keeps the vault key so cached biometric unlock stays '
      'valid', () async {
    final c = makeController();
    await c.load();
    await c.setUp(_password);
    await c.save(entry);
    await c.enableBiometricUnlock();
    c.lock();

    // Simulate password change re-wrapping the same vault key under a new
    // login password on the server (JN-VT-020).
    const newPassword = 'brand new login password';
    final oldKeys = crypto.deriveAuthKeys(_password, fakeVaultSalt, cheapKdf);
    final newKeys = crypto.deriveAuthKeys(newPassword, fakeVaultSalt, cheapKdf);
    final rawVaultKey = crypto.unwrapVaultKey(
      server.key!.byPassword,
      oldKeys.vaultWrapKey,
      wrongSecret: 'x',
    );
    addTearDown(oldKeys.dispose);
    addTearDown(newKeys.dispose);
    addTearDown(rawVaultKey.dispose);
    server.key = WrappedVaultKey(
      byPassword: crypto.wrapVaultKey(
        rawVaultKey,
        newKeys.vaultWrapKey,
        fakeVaultSalt,
      ),
      byPhrase: server.key!.byPhrase,
      kdfParams: server.key!.kdfParams,
    );

    await c.load();
    expect(await c.unlockWithBiometrics(), isTrue);
    expect(c.entries.single.data.password, 'super-secret-password');
  });

  test('unavailable device (e.g. web) never offers biometric unlock', () async {
    keystore.available = false;
    final c = makeController();
    await c.load();
    await c.setUp(_password);

    expect(c.biometricAvailable, isFalse);
    expect(c.shouldOfferBiometricUnlock, isFalse);
    expect(c.canUnlockWithBiometrics, isFalse);
  });
}
