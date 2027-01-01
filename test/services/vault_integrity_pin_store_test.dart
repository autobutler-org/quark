import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/services/vault_biometric_keystore.dart';
import 'package:quark/services/vault_integrity.dart';
import 'package:quark/services/vault_integrity_pin_store.dart';
import 'package:quark/services/vault_integrity_pin_store_io.dart';

import '../support/secure_storage.dart';

VaultIntegrityPin _samplePin({int counter = 4, int fill = 7}) =>
    VaultIntegrityPin(
      keyFp: Uint8List.fromList(List.filled(16, fill)),
      counter: counter,
      headHash: Uint8List.fromList(List.filled(32, fill + 1)),
      writtenAtMillis: 1798100000000,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final accountA = vaultBiometricAccountKey(
    host: 'https://home.quark.local',
    username: 'alice',
  )!;
  final accountB = vaultBiometricAccountKey(
    host: 'https://home.quark.local',
    username: 'bob',
  )!;

  group('NativeVaultIntegrityPinStore on mobile MethodChannel', () {
    const channel = MethodChannel('test.vault_integrity_pin_store');
    late Map<String, Uint8List> nativeStorage;
    late PlatformException? readError;
    late PlatformException? writeError;
    late NativeVaultIntegrityPinStore store;

    setUp(() {
      nativeStorage = {};
      readError = null;
      writeError = null;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            final args = call.arguments as Map? ?? const {};
            switch (call.method) {
              case 'readHead':
                if (readError != null) throw readError!;
                return nativeStorage[args['accountKey'] as String];
              case 'writeHead':
                if (writeError != null) throw writeError!;
                nativeStorage[args['accountKey'] as String] =
                    Uint8List.fromList(args['head'] as Uint8List);
                return null;
              case 'deleteHead':
                nativeStorage.remove(args['accountKey'] as String);
                return null;
              case 'deleteAllHeads':
                nativeStorage.clear();
                return null;
            }
            return null;
          });
      store = NativeVaultIntegrityPinStore(
        channel: channel,
        isMobilePlatform: () => true,
      );
    });

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    test('round-trips pins per account with strict isolation', () async {
      final pinA = _samplePin(counter: 3, fill: 1);
      final pinB = _samplePin(counter: 9, fill: 2);

      expect(await store.read(accountA), const VaultIntegrityPinAbsent());

      await store.write(accountA, pinA);
      await store.write(accountB, pinB);

      expect(await store.read(accountA), VaultIntegrityPinPresent(pinA));
      expect(await store.read(accountB), VaultIntegrityPinPresent(pinB));

      await store.delete(accountA);
      expect(await store.read(accountA), const VaultIntegrityPinAbsent());
      expect(await store.read(accountB), VaultIntegrityPinPresent(pinB));

      await store.deleteAll();
      expect(await store.read(accountB), const VaultIntegrityPinAbsent());
    });

    test(
      'distinguishes absent from corrupt payloads and invalid account keys',
      () async {
        expect(await store.read('../escape'), const VaultIntegrityPinCorrupt());
        await expectLater(
          () => store.write('../escape', _samplePin()),
          throwsArgumentError,
        );

        nativeStorage[accountA] = Uint8List(10);
        expect(await store.read(accountA), const VaultIntegrityPinCorrupt());

        nativeStorage.remove(accountA);
        readError = PlatformException(
          code: 'corrupt',
          message: 'malformed head pin',
        );
        expect(await store.read(accountA), const VaultIntegrityPinCorrupt());
      },
    );

    test(
      'surfaces storageError on native keystore/keychain read errors and MissingPluginException',
      () async {
        readError = PlatformException(
          code: 'storage_error',
          message: 'keychain read status -25308',
        );
        expect(
          await store.read(accountA),
          const VaultIntegrityPinStorageError(),
        );

        const unmocked = MethodChannel('test.unmocked_vault_head');
        final unmockedStore = NativeVaultIntegrityPinStore(
          channel: unmocked,
          isMobilePlatform: () => true,
        );
        expect(
          await unmockedStore.read(accountA),
          const VaultIntegrityPinStorageError(),
        );
      },
    );

    test(
      'throws VaultIntegrityPinStorageException when writeHead fails',
      () async {
        writeError = PlatformException(
          code: 'storage_error',
          message: 'could not store head pin',
        );
        await expectLater(
          () => store.write(accountA, _samplePin()),
          throwsA(isA<VaultIntegrityPinStorageException>()),
        );

        const unmocked = MethodChannel('test.unmocked_vault_head');
        final unmockedStore = NativeVaultIntegrityPinStore(
          channel: unmocked,
          isMobilePlatform: () => true,
        );
        await expectLater(
          () => unmockedStore.write(accountA, _samplePin()),
          throwsA(isA<VaultIntegrityPinStorageException>()),
        );
      },
    );

    test('forgetVaultIntegrityPin removes only the targeted account', () async {
      final pinA = _samplePin(counter: 2, fill: 5);
      final pinB = _samplePin(counter: 5, fill: 6);
      await store.write(accountA, pinA);
      await store.write(accountB, pinB);

      await forgetVaultIntegrityPin(
        host: 'https://home.quark.local/',
        username: 'alice',
        store: store,
      );

      expect(await store.read(accountA), const VaultIntegrityPinAbsent());
      expect(await store.read(accountB), VaultIntegrityPinPresent(pinB));
    });
  });

  group('NativeVaultIntegrityPinStore desktop storage and file fallback', () {
    test(
      'writes atomically and reads back when secure storage is unavailable',
      () async {
        final tempDir = await Directory.systemTemp.createTemp(
          'vault_head_test_',
        );
        addTearDown(() async {
          if (await tempDir.exists()) {
            await tempDir.delete(recursive: true);
          }
        });

        mockSecureStorage(
          null,
          PlatformException(code: 'no_keyring', message: 'unavailable'),
        );

        final store = NativeVaultIntegrityPinStore(
          isMobilePlatform: () => false,
          fallbackDirectory: () async => tempDir,
        );

        expect(await store.read(accountA), const VaultIntegrityPinAbsent());

        final pin = _samplePin(counter: 12, fill: 9);
        await store.write(accountA, pin);
        expect(await store.read(accountA), VaultIntegrityPinPresent(pin));

        await store.delete(accountA);
        expect(await store.read(accountA), const VaultIntegrityPinAbsent());
      },
    );

    test(
      'fails closed on corrupt secure-storage entries and corrupt fallback files',
      () async {
        final tempDir = await Directory.systemTemp.createTemp(
          'vault_head_corrupt_',
        );
        addTearDown(() async {
          if (await tempDir.exists()) {
            await tempDir.delete(recursive: true);
          }
        });

        final keyring = <String, String>{
          'vault_head_$accountA': '!!!not-base64!!!',
          'vault_head_$accountB': base64Encode(Uint8List(12)),
        };
        mockSecureStorage(keyring);

        final store = NativeVaultIntegrityPinStore(
          isMobilePlatform: () => false,
          fallbackDirectory: () async => tempDir,
        );

        expect(await store.read(accountA), const VaultIntegrityPinCorrupt());
        expect(await store.read(accountB), const VaultIntegrityPinCorrupt());

        // Also test corrupt fallback file when secure storage has no entry.
        keyring.clear();
        await File('${tempDir.path}/$accountA.bin').writeAsBytes([1, 2, 3]);
        expect(await store.read(accountA), const VaultIntegrityPinCorrupt());
      },
    );

    test(
      'surfaces storageError and write failure when both keyring and fallback fail',
      () async {
        mockSecureStorage(
          null,
          PlatformException(code: 'no_keyring', message: 'unavailable'),
        );

        final unavailableStore = NativeVaultIntegrityPinStore(
          isMobilePlatform: () => false,
          fallbackDirectory: () async => null,
        );

        expect(
          await unavailableStore.read(accountA),
          const VaultIntegrityPinStorageError(),
        );
        await expectLater(
          () => unavailableStore.write(accountA, _samplePin()),
          throwsA(isA<VaultIntegrityPinStorageException>()),
        );

        // Blocking file at the fallback directory path forces a write I/O error.
        final tempRoot = await Directory.systemTemp.createTemp(
          'vault_head_blocked_',
        );
        addTearDown(() async {
          if (await tempRoot.exists()) {
            await tempRoot.delete(recursive: true);
          }
        });
        final blockingFile = File('${tempRoot.path}/not_a_dir');
        await blockingFile.writeAsString('occupied');

        final blockedStore = NativeVaultIntegrityPinStore(
          isMobilePlatform: () => false,
          fallbackDirectory: () async => Directory(blockingFile.path),
        );
        await expectLater(
          () => blockedStore.write(accountA, _samplePin()),
          throwsA(isA<VaultIntegrityPinStorageException>()),
        );
      },
    );
  });
}
