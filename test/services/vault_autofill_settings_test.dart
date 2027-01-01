// cspell:ignore Recents vanadium cromite fennec fdroid ironfox ironfoxoss
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/services/vault_autofill_settings_io.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('MethodChannelVaultAutofillSettings', () {
    const channel = MethodChannel('test/vault_autofill_settings');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

    tearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
    });

    test('returns false without invoking the channel off Android', () async {
      var calls = 0;
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls++;
        return true;
      });

      final settings = MethodChannelVaultAutofillSettings(
        channel: channel,
        isSupportedPlatform: () => false,
      );

      expect(await settings.isSupported(), isFalse);
      expect(await settings.isEnabled(), isFalse);
      expect(await settings.openSettings(), isFalse);
      expect(calls, 0);
    });

    test(
      'forwards isSupported, isEnabled, and openSettings on Android',
      () async {
        final calls = <String>[];
        var enabled = false;
        messenger.setMockMethodCallHandler(channel, (call) async {
          calls.add(call.method);
          return switch (call.method) {
            'isSupported' => true,
            'isEnabled' => enabled,
            'openSettings' => (() {
              enabled = true;
              return true;
            })(),
            _ => null,
          };
        });

        final settings = MethodChannelVaultAutofillSettings(
          channel: channel,
          isSupportedPlatform: () => true,
        );

        expect(await settings.isSupported(), isTrue);
        expect(await settings.isEnabled(), isFalse);
        expect(await settings.openSettings(), isTrue);
        expect(await settings.isEnabled(), isTrue);
        expect(calls, [
          'isSupported',
          'isEnabled',
          'openSettings',
          'isEnabled',
        ]);
      },
    );

    test(
      'returns false on MissingPluginException, PlatformException, and null',
      () async {
        final settings = MethodChannelVaultAutofillSettings(
          channel: channel,
          isSupportedPlatform: () => true,
        );

        // No mock handler registered -> MissingPluginException.
        expect(await settings.isSupported(), isFalse);
        expect(await settings.isEnabled(), isFalse);
        expect(await settings.openSettings(), isFalse);

        messenger.setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'isEnabled') return null;
          throw PlatformException(code: 'unavailable');
        });

        expect(await settings.isSupported(), isFalse);
        expect(await settings.isEnabled(), isFalse);
        expect(await settings.openSettings(), isFalse);
      },
    );
  });

  group('Android AutofillService manifest and channel parity', () {
    final manifest = File(
      'android/app/src/main/AndroidManifest.xml',
    ).readAsStringSync();
    final serviceXml = File(
      'android/app/src/main/res/xml/autofill_service.xml',
    ).readAsStringSync();
    final boolsBase = File(
      'android/app/src/main/res/values/bools.xml',
    ).readAsStringSync();
    final boolsV26 = File(
      'android/app/src/main/res/values-v26/bools.xml',
    ).readAsStringSync();
    final mainActivity = File(
      'android/app/src/main/kotlin/org/autobutler/MainActivity.kt',
    ).readAsStringSync();
    final settingsChannel = File(
      'android/app/src/main/kotlin/org/autobutler/vault/VaultAutofillSettingsChannel.kt',
    ).readAsStringSync();
    final browsers = File(
      'android/app/src/main/kotlin/org/autobutler/vault/VaultAutofillBrowsers.kt',
    ).readAsStringSync();

    test(
      'declares AutofillService gated to API 26+ and non-exported unlock activity',
      () {
        expect(
          manifest,
          contains('android:name="org.autobutler.vault.QuarkAutofillService"'),
        );
        expect(
          manifest,
          contains('android:enabled="@bool/quark_autofill_enabled"'),
        );
        expect(
          manifest,
          contains(
            'android:permission="android.permission.BIND_AUTOFILL_SERVICE"',
          ),
        );
        expect(manifest, contains('android.service.autofill.AutofillService'));
        expect(manifest, contains('android:name="android.autofill"'));
        expect(manifest, contains('android:resource="@xml/autofill_service"'));

        expect(
          manifest,
          contains(
            'android:name="org.autobutler.vault.AutofillUnlockActivity"',
          ),
        );
        expect(manifest, contains('android:exported="false"'));
        expect(manifest, contains('android:excludeFromRecents="true"'));

        expect(
          boolsBase,
          contains('<bool name="quark_autofill_enabled">false</bool>'),
        );
        expect(
          boolsV26,
          contains('<bool name="quark_autofill_enabled">true</bool>'),
        );
        expect(
          serviceXml,
          contains('android:settingsActivity="org.autobutler.MainActivity"'),
        );
      },
    );

    test(
      'wires VaultAutofillSettingsChannel with matching Dart channel name',
      () {
        expect(
          settingsChannel,
          contains(MethodChannelVaultAutofillSettings.defaultChannel.name),
        );
        expect(
          mainActivity,
          contains('VaultAutofillSettingsChannel.register('),
        );
        expect(mainActivity, contains('VaultAutofillSettingsChannel.detach()'));
      },
    );

    test(
      'every allowlisted browser has a 64-hex SHA-256 cert and <queries> entry',
      () {
        final entryMatches = RegExp(
          r'"([a-z][a-z0-9_]*(?:\.[a-z][a-z0-9_]*)+)"\s+to\s+setOf\(([^)]*)\)',
        ).allMatches(browsers);
        final allowlist = <String, Set<String>>{};
        for (final match in entryMatches) {
          final pkg = match.group(1)!;
          final body = match.group(2)!;
          final digests = [
            for (final d in RegExp(r'"([^"]+)"').allMatches(body)) d.group(1)!,
          ];
          expect(
            digests,
            isNotEmpty,
            reason: 'Allowlisted browser $pkg has no pinned certificate digest',
          );
          for (final digest in digests) {
            expect(
              digest,
              matches(RegExp(r'^[0-9a-f]{64}$')),
              reason: 'Invalid SHA-256 digest for $pkg: $digest',
            );
          }
          allowlist[pkg] = digests.toSet();
        }

        expect(allowlist.keys, contains('com.android.chrome'));
        expect(allowlist.keys, contains('org.mozilla.firefox'));
        expect(
          allowlist['app.vanadium.browser'],
          equals({
            'c6adb8b83c6d4c17d292afde56fd488a51d316ff8f2c11c5410223bff8a7dbb3',
          }),
        );
        expect(
          allowlist['org.cromite.cromite'],
          equals({
            '633fa41d8211d6d0916a819b89668c6de92e64232da67f9d16fd81c3b7e923ff',
          }),
        );
        expect(
          allowlist['org.mozilla.fennec_fdroid'],
          equals({
            '06665358efd8ba05be236a47a12cb0958d7d75dd939d77c2b31f5398537ebdc5',
          }),
        );
        expect(
          allowlist['org.ironfoxoss.ironfox'],
          equals({
            'c5e291b5a571f9c8cd9a9799c2c94e02ec9703948893f2ca756d67b94204f904',
          }),
        );

        final queriesMatch = RegExp(
          r'<queries>([\s\S]*?)</queries>',
        ).firstMatch(manifest);
        expect(
          queriesMatch,
          isNotNull,
          reason: 'AndroidManifest.xml missing <queries> block',
        );
        final queriesBlock = queriesMatch!.group(1)!;

        final queryPackages = {
          for (final m in RegExp(
            r'<package\s+android:name="([^"]+)"\s*/>',
          ).allMatches(queriesBlock))
            m.group(1)!,
        };
        for (final pkg in allowlist.keys) {
          expect(
            queriesBlock,
            contains('<package android:name="$pkg" />'),
            reason:
                'AndroidManifest.xml <queries> missing allowlisted browser $pkg',
          );
        }
        expect(queryPackages, equals(allowlist.keys.toSet()));
      },
    );
  });
}
