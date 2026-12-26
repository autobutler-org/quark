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

  group('Android channel parity (#3601)', () {
    test('wires VaultAutofillAppLinksChannel matching Dart channel name', () {
      final mainActivity = File(
        'android/app/src/main/kotlin/org/autobutler/MainActivity.kt',
      ).readAsStringSync();
      final linksChannel = File(
        'android/app/src/main/kotlin/org/autobutler/vault/VaultAutofillAppLinksChannel.kt',
      ).readAsStringSync();

      expect(
        linksChannel,
        contains(MethodChannelVaultAutofillAppLinksStore.defaultChannel.name),
      );
      expect(mainActivity, contains('VaultAutofillAppLinksChannel.register('));
      expect(mainActivity, contains('VaultAutofillAppLinksChannel.detach()'));
    });
  });
}
