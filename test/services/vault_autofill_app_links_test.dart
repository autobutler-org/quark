// cspell:ignore assetlinks digitalassetlinks
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/models/vault_item.dart';
import 'package:quark/services/vault_autofill_app_links.dart';
import 'package:quark/services/vault_autofill_app_links_io.dart';

const _sampleDigestHex =
    '146de983c5730650d8eeb9952f34fc6416a08342e61dbea88a0496b23fcf44e5';
const _sampleDigestColon =
    '14:6D:E9:83:C5:73:06:50:D8:EE:B9:95:2F:34:FC:64:'
    '16:A0:83:42:E6:1D:BE:A8:8A:04:96:B2:3F:CF:44:E5';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('VaultPendingAndroidAppLink', () {
    test('parses a valid pending link and canonicalizes the fingerprint', () {
      final parsed = VaultPendingAndroidAppLink.fromChannelMap({
        'accountKey': 'acct_${'a' * 64}',
        'itemId': 42,
        'packageName': 'com.example.bank',
        'sha256CertFingerprints': [_sampleDigestHex],
        'label': 'Example Bank',
      });

      expect(parsed, isNotNull);
      expect(parsed!.itemId, 42);
      expect(parsed.app.packageName, 'com.example.bank');
      expect(parsed.app.sha256CertFingerprints, [_sampleDigestColon]);
      expect(parsed.app.label, 'Example Bank');
    });

    test('rejects pending links without a valid SHA-256 fingerprint', () {
      for (final bad in [
        {
          'accountKey': 'acct_${'a' * 64}',
          'itemId': 42,
          'packageName': 'com.example.bank',
          'sha256CertFingerprints': <String>[],
        },
        {
          'accountKey': 'acct_${'a' * 64}',
          'itemId': 42,
          'packageName': 'com.example.bank',
          'sha256CertFingerprints': ['AB:CD'],
        },
        {
          'accountKey': 'acct_${'a' * 64}',
          'itemId': 0,
          'packageName': 'com.example.bank',
          'sha256CertFingerprints': [_sampleDigestColon],
        },
        {
          'accountKey': 'acct_${'a' * 64}',
          'itemId': 42,
          'packageName': '',
          'sha256CertFingerprints': [_sampleDigestColon],
        },
      ]) {
        expect(VaultPendingAndroidAppLink.fromChannelMap(bad), isNull);
      }
    });
  });

  group('MethodChannelVaultAutofillAppLinksStore', () {
    const channel = MethodChannel('test/vault_autofill_app_links');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

    tearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
    });

    test('is a no-op without invoking the channel off Android', () async {
      var calls = 0;
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls++;
        return const [];
      });

      final store = MethodChannelVaultAutofillAppLinksStore(
        channel: channel,
        isSupportedPlatform: () => false,
      );

      expect(await store.listPending('acct_${'a' * 64}'), isEmpty);
      await store.removePending(
        accountKey: 'acct_${'a' * 64}',
        itemId: 1,
        packageName: 'com.example.bank',
      );
      await store.removePendingPackage(
        accountKey: 'acct_${'a' * 64}',
        packageName: 'com.example.bank',
      );
      await store.clearPendingForAccount('acct_${'a' * 64}');
      expect(calls, 0);
    });

    test(
      'forwards listPending, removePending, removePendingPackage, and clearPendingForAccount on Android',
      () async {
        final calls = <(String, Map<Object?, Object?>?)>[];
        final accountKey = 'acct_${'b' * 64}';
        messenger.setMockMethodCallHandler(channel, (call) async {
          calls.add((call.method, call.arguments as Map<Object?, Object?>?));
          if (call.method == 'listPending') {
            return [
              {
                'accountKey': accountKey,
                'itemId': 7,
                'packageName': 'com.example.bank',
                'sha256CertFingerprints': [_sampleDigestHex],
                'label': 'Example Bank',
              },
              // Malformed entry without valid cert fingerprint is filtered out.
              {
                'accountKey': accountKey,
                'itemId': 8,
                'packageName': 'com.evil.phish',
                'sha256CertFingerprints': <String>[],
              },
            ];
          }
          return null;
        });

        final store = MethodChannelVaultAutofillAppLinksStore(
          channel: channel,
          isSupportedPlatform: () => true,
        );

        final listed = await store.listPending(accountKey);
        expect(listed, [
          VaultPendingAndroidAppLink(
            accountKey: accountKey,
            itemId: 7,
            app: const VaultAndroidApp(
              packageName: 'com.example.bank',
              sha256CertFingerprints: [_sampleDigestColon],
              label: 'Example Bank',
            ),
          ),
        ]);

        await store.removePending(
          accountKey: accountKey,
          itemId: 7,
          packageName: 'com.example.bank',
        );
        await store.removePendingPackage(
          accountKey: accountKey,
          packageName: 'com.example.bank',
          itemId: 7,
        );
        await store.clearPendingForAccount(accountKey);

        expect(calls.map((c) => c.$1).toList(), [
          'listPending',
          'removePending',
          'removePendingPackage',
          'clearPendingForAccount',
        ]);
      },
    );

    test(
      'fails safely on MissingPluginException and PlatformException',
      () async {
        final store = MethodChannelVaultAutofillAppLinksStore(
          channel: channel,
          isSupportedPlatform: () => true,
        );

        expect(await store.listPending('acct_${'c' * 64}'), isEmpty);

        messenger.setMockMethodCallHandler(channel, (call) async {
          throw PlatformException(code: 'unavailable');
        });

        expect(await store.listPending('acct_${'c' * 64}'), isEmpty);
        await store.removePending(
          accountKey: 'acct_${'c' * 64}',
          itemId: 1,
          packageName: 'com.example.bank',
        );
        await store.clearPendingForAccount('acct_${'c' * 64}');
      },
    );
  });

  group('Android native app matching security and wiring contracts (#3601)', () {
    final mainActivity = File(
      'android/app/src/main/kotlin/org/autobutler/MainActivity.kt',
    ).readAsStringSync();
    final browsers = File(
      'android/app/src/main/kotlin/org/autobutler/vault/VaultAutofillBrowsers.kt',
    ).readAsStringSync();
    final itemData = File(
      'android/app/src/main/kotlin/org/autobutler/vault/VaultItemData.kt',
    ).readAsStringSync();
    final service = File(
      'android/app/src/main/kotlin/org/autobutler/vault/QuarkAutofillService.kt',
    ).readAsStringSync();
    final unlockActivity = File(
      'android/app/src/main/kotlin/org/autobutler/vault/AutofillUnlockActivity.kt',
    ).readAsStringSync();
    final appMatcher = File(
      'android/app/src/main/kotlin/org/autobutler/vault/VaultAutofillAppMatcher.kt',
    ).readAsStringSync();
    final dal = File(
      'android/app/src/main/kotlin/org/autobutler/vault/VaultAutofillDigitalAssetLinks.kt',
    ).readAsStringSync();
    final linksStore = File(
      'android/app/src/main/kotlin/org/autobutler/vault/VaultAutofillAppLinksStore.kt',
    ).readAsStringSync();
    final linksChannel = File(
      'android/app/src/main/kotlin/org/autobutler/vault/VaultAutofillAppLinksChannel.kt',
    ).readAsStringSync();
    final stringsXml = File(
      'android/app/src/main/res/values/strings.xml',
    ).readAsStringSync();
    final unlockLayout = File(
      'android/app/src/main/res/layout/autofill_unlock_activity.xml',
    ).readAsStringSync();

    test('wires VaultAutofillAppLinksChannel matching Dart channel name', () {
      expect(
        linksChannel,
        contains(MethodChannelVaultAutofillAppLinksStore.defaultChannel.name),
      );
      expect(mainActivity, contains('VaultAutofillAppLinksChannel.register('));
      expect(mainActivity, contains('VaultAutofillAppLinksChannel.detach()'));
    });

    test(
      'verifies package name + single-signer SHA-256 cert digest everywhere',
      () {
        expect(browsers, contains('fun installedSingleSignerDigest('));
        expect(browsers, contains('if (digests.size != 1) return null'));

        // Both QuarkAutofillService and AutofillUnlockActivity verify the cert.
        expect(service, contains('installedSingleSignerDigest('));
        expect(unlockActivity, contains('installedSingleSignerDigest('));

        // Constant-time 64-hex SHA-256 verification; never package name alone.
        expect(appMatcher, contains('^[0-9a-f]{64}\$'));
        expect(appMatcher, contains('VaultCrypto.constantTimeEquals'));
        expect(appMatcher, contains('matchesFingerprintList'));

        // Kotlin VaultItemData parses androidApps matching Dart's layout.
        expect(itemData, contains('data class VaultAndroidApp'));
        expect(itemData, contains('"androidApps"'));
        expect(itemData, contains('"packageName"'));
        expect(itemData, contains('"sha256CertFingerprints"'));
      },
    );

    test(
      'Digital Asset Links checks direct HTTPS assetlinks.json with no third-party API',
      () {
        // Never contacts Google's third-party Digital Asset Links API.
        for (final source in [dal, appMatcher, service, unlockActivity]) {
          expect(source, isNot(contains('googleapis.com')));
          expect(source, isNot(contains('digitalassetlinks.googleapis')));
        }

        expect(dal, contains('/.well-known/assetlinks.json'));
        expect(dal, contains('HttpsURLConnection'));
        expect(dal, contains('instanceFollowRedirects = false'));
        expect(dal, contains('delegate_permission/common.get_login_creds'));
        expect(dal, contains('delegate_permission/common.handle_all_urls'));
        expect(dal, contains('"android_app"'));
        expect(dal, contains('"package_name"'));
        expect(dal, contains('"sha256_cert_fingerprints"'));
        expect(dal, contains('matchesFingerprintList'));
      },
    );

    test(
      'ships plain-words first-time link confirmation and matching layout IDs',
      () {
        expect(stringsXml, contains('Use this login for %1\$s?'));
        expect(stringsXml, contains('Use and remember'));
        expect(stringsXml, contains('Just this once'));

        for (final id in [
          'autofill_unlock_search',
          'autofill_unlock_confirm_detail',
          'autofill_unlock_link_actions',
          'autofill_unlock_link_remember',
          'autofill_unlock_link_once',
        ]) {
          expect(unlockLayout, contains('android:id="@+id/$id"'));
          expect(unlockActivity, contains('R.id.$id'));
        }
      },
    );

    test('enforces zero plaintext logging and zero duplicated crypto', () {
      for (final source in [appMatcher, dal, linksStore, linksChannel]) {
        expect(source, isNot(contains('ChaCha20')));
        expect(source, isNot(contains('Cipher.getInstance')));
        expect(source, isNot(contains('android.util.Log')));
        expect(source, isNot(contains('println(')));
      }
    });
  });
}
