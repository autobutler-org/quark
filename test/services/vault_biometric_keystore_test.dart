import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/services/account_crypto.dart';
import 'package:quark/services/vault_biometric_keystore.dart';
import 'package:quark/services/vault_biometric_keystore_io.dart';
import 'package:quark/services/vault_biometric_keystore_web.dart';

import '../support/fake_vault_biometric_keystore.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('vaultBiometricAccountKey', () {
    test('normalizes host case and trailing slashes into an opaque key', () {
      final a = vaultBiometricAccountKey(
        host: 'https://Quark.Local///',
        username: 'grace',
      );
      final b = vaultBiometricAccountKey(
        host: '  https://quark.local ',
        username: 'grace',
      );
      expect(a, isNotNull);
      expect(a, b);
      expect(a, matches(RegExp(r'^acct_[0-9a-f]{64}$')));
      expect(a, isNot(contains('quark.local')));
      expect(a, isNot(contains('grace')));
    });

    test('distinguishes hosts and usernames and rejects missing values', () {
      final one = vaultBiometricAccountKey(
        host: 'https://a.local',
        username: 'alice',
      );
      final two = vaultBiometricAccountKey(
        host: 'https://b.local',
        username: 'alice',
      );
      final three = vaultBiometricAccountKey(
        host: 'https://a.local',
        username: 'bob',
      );
      expect({one, two, three}, hasLength(3));
      expect(vaultBiometricAccountKey(host: null, username: 'alice'), isNull);
      expect(vaultBiometricAccountKey(host: '   ', username: 'alice'), isNull);
      expect(
        vaultBiometricAccountKey(host: 'https://a.local', username: ''),
        isNull,
      );
    });
  });

  group('AccountCrypto vault key fingerprint and import', () {
    late AccountCrypto crypto;

    setUpAll(() async => crypto = await AccountCrypto.load());

    test('computes deterministic 16-byte keyed BLAKE2b fingerprint', () {
      final key = crypto.generateVaultKey();
      final other = crypto.generateVaultKey();
      addTearDown(key.dispose);
      addTearDown(other.dispose);

      final fp = crypto.vaultKeyFingerprint(key);
      final expected = crypto.sodium.crypto.genericHash(
        message: Uint8List.fromList(
          utf8.encode('quark-vault-key-fingerprint-v1'),
        ),
        key: key,
        outLen: 16,
      );
      expect(fp, hasLength(16));
      expect(fp, expected);
      expect(crypto.vaultKeyFingerprint(other), isNot(fp));
    });

    test('importVaultKey copies 32 bytes and zeroes the source buffer', () {
      final raw = Uint8List.fromList(List.generate(32, (i) => i + 1));
      final expected = Uint8List.fromList(raw);
      final imported = crypto.importVaultKey(raw);
      addTearDown(imported.dispose);

      expect(imported.extractBytes(), expected);
      expect(raw, List.filled(32, 0));
    });

    test('importVaultKey rejects wrong length and still zeroes buffer', () {
      final raw = Uint8List.fromList([1, 2, 3, 4]);
      expect(() => crypto.importVaultKey(raw), throwsArgumentError);
      expect(raw, [0, 0, 0, 0]);
    });
  });

  group('MethodChannelVaultBiometricKeystore', () {
    const channel = MethodChannel('test/vault_keystore');
    final accountKey = vaultBiometricAccountKey(
      host: 'https://quark.local',
      username: 'ada',
    )!;
    final keyBytes = Uint8List.fromList(List.generate(32, (i) => i + 7));
    final fpBytes = Uint8List.fromList(List.generate(16, (i) => i + 1));

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    test(
      'reports unavailable on desktop without calling the channel',
      () async {
        var calls = 0;
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, (call) async {
              calls++;
              return true;
            });

        final store = MethodChannelVaultBiometricKeystore(
          channel: channel,
          isSupportedPlatform: () => false,
        );

        expect(await store.isAvailable(), isFalse);
        expect(await store.hasKey(accountKey), isFalse);
        expect(await store.readFingerprint(accountKey), isNull);
        expect(
          await store.storeKey(
            accountKey: accountKey,
            key: keyBytes,
            fingerprint: fpBytes,
            promptTitle: 't',
            promptSubtitle: 's',
            cancelLabel: 'c',
          ),
          isA<VaultBiometricStoreFailed>().having(
            (r) => r.reason,
            'reason',
            VaultBiometricFailureReason.unavailable,
          ),
        );
        expect(
          await store.loadKey(
            accountKey: accountKey,
            promptTitle: 't',
            promptSubtitle: 's',
            cancelLabel: 'c',
          ),
          isA<VaultBiometricKeyFailed>().having(
            (r) => r.reason,
            'reason',
            VaultBiometricFailureReason.unavailable,
          ),
        );
        await store.deleteKey(accountKey);
        await store.deleteAllKeys();
        expect(calls, 0);
      },
    );

    test(
      'round-trips store, hasKey, readFingerprint, load, and delete',
      () async {
        final methods = <String>[];
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, (call) async {
              methods.add(call.method);
              return switch (call.method) {
                'isAvailable' => true,
                'hasKey' => true,
                'readFingerprint' => fpBytes,
                'storeKey' => null,
                'loadKey' => {'key': keyBytes, 'fingerprint': fpBytes},
                'deleteKey' || 'deleteAllKeys' => null,
                _ => throw MissingPluginException(),
              };
            });

        final store = MethodChannelVaultBiometricKeystore(
          channel: channel,
          isSupportedPlatform: () => true,
        );

        expect(await store.isAvailable(), isTrue);
        expect(
          await store.storeKey(
            accountKey: accountKey,
            key: keyBytes,
            fingerprint: fpBytes,
            promptTitle: 'Turn on',
            promptSubtitle: 'Confirm',
            cancelLabel: 'Cancel',
          ),
          isA<VaultBiometricStoreOk>(),
        );
        expect(await store.hasKey(accountKey), isTrue);
        expect(await store.readFingerprint(accountKey), fpBytes);
        final loaded = await store.loadKey(
          accountKey: accountKey,
          promptTitle: 'Unlock',
          promptSubtitle: 'Confirm',
          cancelLabel: 'Use password',
        );
        expect(
          loaded,
          isA<VaultBiometricKeyLoaded>()
              .having((r) => r.key, 'key', keyBytes)
              .having((r) => r.fingerprint, 'fingerprint', fpBytes),
        );
        await store.deleteKey(accountKey);
        await store.deleteAllKeys();
        expect(methods, [
          'isAvailable',
          'storeKey',
          'hasKey',
          'readFingerprint',
          'loadKey',
          'deleteKey',
          'deleteAllKeys',
        ]);
      },
    );

    test('maps platform error codes cleanly', () async {
      String nextCode = 'canceled';
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            throw PlatformException(code: nextCode, message: 'internal');
          });
      final store = MethodChannelVaultBiometricKeystore(
        channel: channel,
        isSupportedPlatform: () => true,
      );

      for (final (code, expected) in const [
        ('canceled', VaultBiometricFailureReason.canceled),
        ('invalidated', VaultBiometricFailureReason.invalidated),
        ('unavailable', VaultBiometricFailureReason.unavailable),
        ('other', VaultBiometricFailureReason.failed),
      ]) {
        nextCode = code;
        final res = await store.loadKey(
          accountKey: accountKey,
          promptTitle: 't',
          promptSubtitle: 's',
          cancelLabel: 'c',
        );
        expect(
          res,
          isA<VaultBiometricKeyFailed>().having(
            (r) => r.reason,
            'reason',
            expected,
          ),
        );
      }
    });
  });

  group('WebVaultBiometricKeystore', () {
    test('always reports unavailable and performs no-op deletes', () async {
      const stub = WebVaultBiometricKeystore();
      final accountKey = vaultBiometricAccountKey(
        host: 'https://quark.local',
        username: 'ada',
      )!;
      expect(await stub.isAvailable(), isFalse);
      expect(await stub.hasKey(accountKey), isFalse);
      expect(await stub.readFingerprint(accountKey), isNull);
      expect(
        await stub.loadKey(
          accountKey: accountKey,
          promptTitle: 't',
          promptSubtitle: 's',
          cancelLabel: 'c',
        ),
        isA<VaultBiometricKeyFailed>().having(
          (r) => r.reason,
          'reason',
          VaultBiometricFailureReason.unavailable,
        ),
      );
      await stub.deleteKey(accountKey);
      await stub.deleteAllKeys();
    });
  });

  test('forgetVaultBiometricKey deletes the matching account key', () async {
    final fake = FakeVaultBiometricKeystore();
    final key = vaultBiometricAccountKey(
      host: 'https://quark.local',
      username: 'ada',
    )!;
    fake.stored[key] = (key: Uint8List(32), fingerprint: Uint8List(16));

    await forgetVaultBiometricKey(
      host: 'https://quark.local/',
      username: 'ada',
      keystore: fake,
    );

    expect(fake.stored, isEmpty);
    expect(fake.deletedKeys, [key]);
  });
}
