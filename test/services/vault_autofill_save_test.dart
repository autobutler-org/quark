import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/models/vault_item.dart';
import 'package:quark/services/vault_autofill_save.dart';
import 'package:quark/services/vault_autofill_save_io.dart';

const _sampleDigestHex =
    '146de983c5730650d8eeb9952f34fc6416a08342e61dbea88a0496b23fcf44e5';
const _sampleDigestColon =
    '14:6D:E9:83:C5:73:06:50:D8:EE:B9:95:2F:34:FC:64:'
    '16:A0:83:42:E6:1D:BE:A8:8A:04:96:B2:3F:CF:44:E5';
final _sampleAccountKey = 'acct_${'a' * 64}';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('VaultAutofillSaveRequest', () {
    test(
      'parses biometric web save, builds Plaintext Layout 1 item, redacts toString, and wipes key',
      () {
        final rawKey = Uint8List.fromList(List.generate(32, (i) => i + 1));
        final req = VaultAutofillSaveRequest.fromChannelMap({
          'name': 'example.com',
          'url': 'https://example.com',
          'username': 'grace@example.com',
          'password': 'super-secret-password',
          'authMode': 'biometric',
          'accountKey': _sampleAccountKey,
          'vaultKey': rawKey,
        });

        expect(req, isNotNull);
        expect(req!.authMode, VaultAutofillSaveAuthMode.biometric);
        expect(req.accountKey, _sampleAccountKey);
        expect(req.androidApp, isNull);

        // toString never leaks credentials.
        final description = req.toString();
        expect(description, isNot(contains('super-secret-password')));
        expect(description, isNot(contains('grace@example.com')));
        expect(description, isNot(contains('example.com')));

        // Produces Plaintext Layout 1 JSON matching VaultItemData.toJson.
        final item = req.toVaultItemData();
        expect(item.kind, VaultItemKind.entry);
        expect(item.name, 'example.com');
        expect(item.url, 'https://example.com');
        expect(item.username, 'grace@example.com');
        expect(item.password, 'super-secret-password');
        expect(item.androidApps, isEmpty);

        // wipe() zeroes the raw 32-byte key buffer in place.
        req.wipe();
        expect(rawKey.every((b) => b == 0), isTrue);
      },
    );

    test(
      'parses password-unlocked native Android app save with canonicalized SHA-256 cert',
      () {
        final req = VaultAutofillSaveRequest.fromChannelMap({
          'name': 'Example Bank',
          'url': '',
          'username': 'grace',
          'password': 'bank-secret-password',
          'authMode': 'password',
          'accountPassword': 'my-quark-password',
          'androidApp': {
            'packageName': 'com.example.bank',
            'sha256CertFingerprints': [_sampleDigestHex],
            'label': 'Example Bank',
          },
        });

        expect(req, isNotNull);
        expect(req!.authMode, VaultAutofillSaveAuthMode.password);
        expect(req.accountPassword, 'my-quark-password');
        expect(req.androidApp, isNotNull);
        expect(req.androidApp!.packageName, 'com.example.bank');
        expect(req.androidApp!.sha256CertFingerprints, [_sampleDigestColon]);

        final item = req.toVaultItemData();
        expect(item.kind, VaultItemKind.entry);
        expect(item.name, 'Example Bank');
        expect(item.url, isEmpty);
        expect(item.androidApps, hasLength(1));
        expect(item.androidApps.single.packageName, 'com.example.bank');
      },
    );

    test(
      'rejects malformed requests, package-only androidApp links, and wipes bad biometric key buffers',
      () {
        final badKey = Uint8List.fromList(List.generate(32, (i) => 0x5a));
        expect(
          VaultAutofillSaveRequest.fromChannelMap({
            'name': 'example.com',
            'url': 'https://example.com',
            'username': 'grace',
            'password': 'secret',
            'authMode': 'biometric',
            'accountKey': 'not-a-valid-key',
            'vaultKey': badKey,
          }),
          isNull,
        );
        expect(badKey.every((b) => b == 0), isTrue);

        for (final bad in [
          // Blank password
          {
            'name': 'example.com',
            'url': 'https://example.com',
            'username': 'grace',
            'password': '   ',
            'authMode': 'password',
            'accountPassword': 'pw',
          },
          // Blank name
          {
            'name': '  ',
            'url': 'https://example.com',
            'username': 'grace',
            'password': 'secret',
            'authMode': 'password',
            'accountPassword': 'pw',
          },
          // Missing accountPassword in password mode
          {
            'name': 'example.com',
            'url': 'https://example.com',
            'username': 'grace',
            'password': 'secret',
            'authMode': 'password',
            'accountPassword': '',
          },
          // Unknown auth mode
          {
            'name': 'example.com',
            'url': 'https://example.com',
            'username': 'grace',
            'password': 'secret',
            'authMode': 'none',
          },
          // Package-only androidApp without valid SHA-256 cert fingerprint
          {
            'name': 'Example Bank',
            'url': '',
            'username': 'grace',
            'password': 'secret',
            'authMode': 'password',
            'accountPassword': 'pw',
            'androidApp': {
              'packageName': 'com.example.bank',
              'sha256CertFingerprints': <String>[],
            },
          },
          // Wrong vaultKey length in biometric mode
          {
            'name': 'example.com',
            'url': 'https://example.com',
            'username': 'grace',
            'password': 'secret',
            'authMode': 'biometric',
            'accountKey': _sampleAccountKey,
            'vaultKey': Uint8List(16),
          },
        ]) {
          expect(VaultAutofillSaveRequest.fromChannelMap(bad), isNull);
        }
      },
    );
  });

  group('MethodChannelVaultAutofillSaveBridge', () {
    const channel = MethodChannel('test/vault_autofill_save');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

    tearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
    });

    test('is a no-op without touching the channel off Android', () async {
      var calls = 0;
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls++;
        return null;
      });

      final bridge = MethodChannelVaultAutofillSaveBridge(
        channel: channel,
        isSupportedPlatform: () => false,
      );
      bridge.registerHandler(
        onSave: (_) async => const VaultAutofillSaveSuccess(1),
        onCheckStatus: () async => VaultAutofillAccountStatus.ready,
      );
      await bridge.markReady();
      expect(await bridge.cacheDirectory(create: true), isNull);
      expect(await bridge.readKeystoreFingerprint(_sampleAccountKey), isNull);
      await bridge.deleteKeystoreKey(_sampleAccountKey);
      bridge.unregisterHandler();
      expect(calls, 0);
    });

    test(
      'forwards outbound methods and dispatches inbound saveLogin and checkStatus on Android',
      () async {
        final outbound = <String>[];
        final fp = Uint8List.fromList(List.generate(16, (i) => i + 1));
        messenger.setMockMethodCallHandler(channel, (call) async {
          outbound.add(call.method);
          return switch (call.method) {
            'autofillCacheDirectory' => '/tmp/vault-autofill',
            'readKeystoreFingerprint' => fp,
            _ => null,
          };
        });

        final bridge = MethodChannelVaultAutofillSaveBridge(
          channel: channel,
          isSupportedPlatform: () => true,
        );
        await bridge.markReady();
        expect(
          await bridge.cacheDirectory(create: true),
          '/tmp/vault-autofill',
        );
        expect(await bridge.readKeystoreFingerprint(_sampleAccountKey), fp);
        await bridge.deleteKeystoreKey(_sampleAccountKey);
        expect(outbound, [
          'ready',
          'autofillCacheDirectory',
          'readKeystoreFingerprint',
          'deleteKeystoreKey',
        ]);

        // Clear outbound mock before registering inbound handler.
        messenger.setMockMethodCallHandler(channel, null);

        Uint8List? seenKey;
        bridge.registerHandler(
          onSave: (req) async {
            seenKey = req.vaultKey;
            expect(req.name, 'example.com');
            return const VaultAutofillSaveSuccess(42);
          },
          onCheckStatus: () async => VaultAutofillAccountStatus.signedOut,
        );

        final statusReply = await _simulateNativeCall(channel, 'checkStatus');
        expect(statusReply, 'signed_out');

        final keyBytes = Uint8List.fromList(List.generate(32, (i) => 9));
        final saveReply = await _simulateNativeCall(channel, 'saveLogin', {
          'name': 'example.com',
          'url': 'https://example.com',
          'username': 'grace',
          'password': 'secret',
          'authMode': 'biometric',
          'accountKey': _sampleAccountKey,
          'vaultKey': keyBytes,
        });
        expect(saveReply, {'ok': true, 'itemId': 42});
        // Bridge wipes the decoded key buffer in finally after onSave returns.
        expect(seenKey, isNotNull);
        expect(seenKey!.every((b) => b == 0), isTrue);

        // Malformed args fail closed without invoking onSave.
        final badReply = await _simulateNativeCall(channel, 'saveLogin', {
          'name': '',
          'password': '',
          'authMode': 'biometric',
        });
        expect((badReply as Map)['ok'], isFalse);
        expect(badReply['code'], 'failed');

        bridge.unregisterHandler();
      },
    );
  });

  group('Android autofill save manifest and channel parity (#3602)', () {
    test('declares AutofillSaveActivity and wires VaultAutofillSaveBridge', () {
      final manifest = File(
        'android/app/src/main/AndroidManifest.xml',
      ).readAsStringSync();
      final mainActivity = File(
        'android/app/src/main/kotlin/org/autobutler/MainActivity.kt',
      ).readAsStringSync();
      final saveBridge = File(
        'android/app/src/main/kotlin/org/autobutler/vault/VaultAutofillSaveBridge.kt',
      ).readAsStringSync();
      final dartMain = File('lib/main.dart').readAsStringSync();

      expect(
        manifest,
        contains('android:name="org.autobutler.vault.AutofillSaveActivity"'),
      );
      expect(mainActivity, contains('VaultAutofillSaveBridge.attach('));
      expect(mainActivity, contains('VaultAutofillSaveBridge.detachApp()'));
      expect(
        saveBridge,
        contains(MethodChannelVaultAutofillSaveBridge.defaultChannel.name),
      );
      expect(saveBridge, contains('vaultAutofillSaveBackgroundMain'));
      expect(dartMain, contains('void vaultAutofillSaveBackgroundMain()'));
    });
  });
}

Future<Object?> _simulateNativeCall(
  MethodChannel channel,
  String method, [
  Object? arguments,
]) async {
  final codec = channel.codec;
  final encoded = codec.encodeMethodCall(MethodCall(method, arguments));
  ByteData? response;
  await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .handlePlatformMessage(channel.name, encoded, (data) {
        response = data;
      });
  if (response == null) return null;
  return codec.decodeEnvelope(response!);
}
