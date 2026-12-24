import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/services/vault_biometric_keystore.dart';
import 'package:quark/services/vault_integrity.dart';
import 'package:quark/services/vault_integrity_pin_store.dart';
import 'package:quark/services/vault_integrity_pin_store_io.dart';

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
    late NativeVaultIntegrityPinStore store;

    setUp(() {
      nativeStorage = {};
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            final args = call.arguments as Map? ?? const {};
            switch (call.method) {
              case 'readHead':
                return nativeStorage[args['accountKey'] as String];
              case 'writeHead':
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

      expect(await store.read(accountA), isNull);

      await store.write(accountA, pinA);
      await store.write(accountB, pinB);

      expect(await store.read(accountA), pinA);
      expect(await store.read(accountB), pinB);

      await store.delete(accountA);
      expect(await store.read(accountA), isNull);
      expect(await store.read(accountB), pinB);

      await store.deleteAll();
      expect(await store.read(accountB), isNull);
    });

    test(
      'rejects invalid account keys and corrupted native payloads',
      () async {
        expect(await store.read('../escape'), isNull);
        await expectLater(
          () => store.write('../escape', _samplePin()),
          throwsArgumentError,
        );

        nativeStorage[accountA] = Uint8List(10);
        expect(await store.read(accountA), isNull);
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

      expect(await store.read(accountA), isNull);
      expect(await store.read(accountB), pinB);
    });
  });

  group('NativeVaultIntegrityPinStore desktop file fallback', () {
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

        final store = NativeVaultIntegrityPinStore(
          isMobilePlatform: () => false,
          fallbackDirectory: () async => tempDir,
        );

        final pin = _samplePin(counter: 12, fill: 9);
        await store.write(accountA, pin);
        expect(await store.read(accountA), pin);

        await store.delete(accountA);
        expect(await store.read(accountA), isNull);
      },
    );
  });
}
