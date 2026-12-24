// cspell:ignore Recents
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/models/vault_item.dart';
import 'package:quark/services/vault_autofill_save.dart';
import 'package:quark/services/vault_autofill_save_io.dart';
import 'package:quark/utils/error_text.dart';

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

  group('Android autofill save security and wiring contracts (#3602)', () {
    final manifest = File(
      'android/app/src/main/AndroidManifest.xml',
    ).readAsStringSync();
    final mainActivity = File(
      'android/app/src/main/kotlin/org/autobutler/MainActivity.kt',
    ).readAsStringSync();
    final service = File(
      'android/app/src/main/kotlin/org/autobutler/vault/QuarkAutofillService.kt',
    ).readAsStringSync();
    final saveStore = File(
      'android/app/src/main/kotlin/org/autobutler/vault/VaultAutofillSaveStore.kt',
    ).readAsStringSync();
    final saveParser = File(
      'android/app/src/main/kotlin/org/autobutler/vault/VaultAutofillSaveParser.kt',
    ).readAsStringSync();
    final saveBridge = File(
      'android/app/src/main/kotlin/org/autobutler/vault/VaultAutofillSaveBridge.kt',
    ).readAsStringSync();
    final saveActivity = File(
      'android/app/src/main/kotlin/org/autobutler/vault/AutofillSaveActivity.kt',
    ).readAsStringSync();
    final stringsXml = File(
      'android/app/src/main/res/values/strings.xml',
    ).readAsStringSync();
    final saveLayout = File(
      'android/app/src/main/res/layout/autofill_save_activity.xml',
    ).readAsStringSync();
    final dartMain = File('lib/main.dart').readAsStringSync();

    test(
      'declares non-exported AutofillSaveActivity and wires VaultAutofillSaveBridge',
      () {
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
        expect(
          dartMain,
          contains('VaultAutofillSaveController.instance.start'),
        );
      },
    );

    test(
      'attaches SaveInfo, handles onSaveRequest, and keeps plaintext out of Intents and disk',
      () {
        expect(service, contains('VaultAutofillSaveParser.buildSaveInfo('));
        expect(service, contains('responseBuilder.setSaveInfo(saveInfo)'));
        expect(service, contains('VaultAutofillSaveParser.parse(structures)'));
        expect(service, contains('VaultAutofillSaveStore.put('));
        expect(service, contains('AutofillSaveActivity.createSaveIntent('));
        expect(service, contains('parsed.wipe()'));

        // SaveIntent passes ONLY the opaque saveId token.
        expect(saveActivity, contains('EXTRA_SAVE_ID'));
        expect(saveActivity, isNot(contains('EXTRA_PASSWORD')));
        expect(saveActivity, isNot(contains('EXTRA_USERNAME')));

        // In-memory CharArray store with TTL and explicit wiping; never writes files.
        expect(saveStore, contains('CharArray'));
        expect(saveStore, contains('Arrays.fill(password'));
        expect(saveStore, contains('TTL_MILLIS'));
        expect(saveStore, isNot(contains('java.io.File')));
        expect(saveStore, isNot(contains('getSharedPreferences')));
      },
    );

    test(
      'asks in plain words ("Save this login to Quark?"), requires unlock, and protects UI',
      () {
        expect(
          stringsXml,
          contains(
            '<string name="autofill_save_dialog_title">Save this login to Quark?</string>',
          ),
        );
        expect(stringsXml, contains('signed out'));
        expect(stringsXml, contains('vault is locked'));

        expect(
          saveActivity,
          contains('WindowManager.LayoutParams.FLAG_SECURE'),
        );
        expect(saveActivity, contains('BiometricPrompt.CryptoObject'));
        expect(saveActivity, contains('BIOMETRIC_STRONG'));
        expect(saveActivity, contains('VaultAutofillReader.prepareKeyDecrypt'));
        expect(saveActivity, contains('VaultAutofillReader.unwrapVaultKey'));
        expect(saveActivity, contains('VaultCrypto.wipe(vaultKey)'));
        expect(
          saveActivity,
          contains('VaultAutofillSaveStore.discard(saveId)'),
        );
        expect(saveActivity, contains('clearPasswordField()'));

        // Layout IDs match AutofillSaveActivity and password field disables autofill recursion.
        expect(saveLayout, contains('android:importantForAutofill="no"'));
        expect(saveLayout, contains('android:inputType="textPassword"'));
        for (final id in [
          'autofill_save_title',
          'autofill_save_summary',
          'autofill_save_message',
          'autofill_save_password',
          'autofill_save_primary',
          'autofill_save_secondary',
          'autofill_save_cancel',
        ]) {
          expect(saveLayout, contains('android:id="@+id/$id"'));
        }
      },
    );

    test(
      'enforces zero plaintext logging, zero duplicated crypto, and plain-language Dart errors',
      () {
        for (final source in [
          saveStore,
          saveParser,
          saveBridge,
          saveActivity,
        ]) {
          expect(source, isNot(contains('ChaCha20')));
          expect(source, isNot(contains('Cipher.getInstance')));
          expect(source, isNot(contains('android.util.Log')));
          expect(source, isNot(contains('println(')));
        }

        expect(Errors.vaultAutofillSaveSignedOut, contains('signed out'));
        expect(Errors.vaultAutofillSaveSessionExpired, contains('expired'));
        expect(Errors.vaultAutofillSaveNoVault, contains('Set up your vault'));
        expect(
          Errors.vaultAutofillSaveRestoredVault,
          contains('restored vault'),
        );
        expect(Errors.vaultAutofillSaveOffline, contains("can't reach"));
      },
    );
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
