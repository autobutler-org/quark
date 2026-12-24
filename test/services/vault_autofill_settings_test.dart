// cspell:ignore Recents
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

  group('Android AutofillService manifest, resource, and security contracts', () {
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
    final service = File(
      'android/app/src/main/kotlin/org/autobutler/vault/QuarkAutofillService.kt',
    ).readAsStringSync();
    final unlockActivity = File(
      'android/app/src/main/kotlin/org/autobutler/vault/AutofillUnlockActivity.kt',
    ).readAsStringSync();
    final browsers = File(
      'android/app/src/main/kotlin/org/autobutler/vault/VaultAutofillBrowsers.kt',
    ).readAsStringSync();
    final parser = File(
      'android/app/src/main/kotlin/org/autobutler/vault/VaultAutofillParser.kt',
    ).readAsStringSync();
    final matcher = File(
      'android/app/src/main/kotlin/org/autobutler/vault/VaultAutofillMatcher.kt',
    ).readAsStringSync();
    final datasets = File(
      'android/app/src/main/kotlin/org/autobutler/vault/VaultAutofillDatasets.kt',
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
          settingsChannel,
          contains('ACTION_REQUEST_SET_AUTOFILL_SERVICE'),
        );
        expect(settingsChannel, contains('hasEnabledAutofillServices'));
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
        final pkgMatches = RegExp(
          r'"([a-z][a-z0-9_]*(?:\.[a-z][a-z0-9_]*)+)"\s+to\s+setOf\(',
        ).allMatches(browsers);
        final packages = [for (final m in pkgMatches) m.group(1)!];
        expect(packages, contains('com.android.chrome'));
        expect(packages, contains('org.mozilla.firefox'));
        expect(packages.length, greaterThanOrEqualTo(5));

        for (final pkg in packages) {
          expect(
            manifest,
            contains('<package android:name="$pkg" />'),
            reason:
                'AndroidManifest.xml <queries> missing allowlisted browser $pkg',
          );
        }

        final digestMatches = RegExp(r'"([0-9a-f]{64})"').allMatches(browsers);
        expect(digestMatches.length, greaterThanOrEqualTo(packages.length));
      },
    );

    test(
      'enforces crypto reuse, no SaveInfo, FLAG_SECURE, and zero plaintext logging',
      () {
        // Never duplicates crypto primitives in the autofill service layer.
        for (final source in [
          service,
          unlockActivity,
          parser,
          matcher,
          datasets,
          settingsChannel,
        ]) {
          expect(source, isNot(contains('ChaCha20')));
          expect(source, isNot(contains('Cipher.getInstance')));
          expect(source, isNot(contains('android.util.Log')));
          expect(source, isNot(contains('println(')));
        }

        // Uses immutable PendingIntents and omits SaveInfo (#3602).
        expect(service, contains('PendingIntent.FLAG_IMMUTABLE'));
        expect(service, isNot(contains('SaveInfo.Builder')));
        expect(service, isNot(contains('.setSaveInfo(')));

        // Protects unlock UI with FLAG_SECURE and wipes vault keys after use.
        expect(
          unlockActivity,
          contains('WindowManager.LayoutParams.FLAG_SECURE'),
        );
        expect(
          unlockActivity,
          contains('VaultAutofillReader.prepareKeyDecrypt'),
        );
        expect(unlockActivity, contains('VaultAutofillReader.unwrapVaultKey'));
        expect(unlockActivity, contains('VaultAutofillReader.openSnapshot'));
        expect(unlockActivity, contains('VaultCrypto.wipe(vaultKey)'));
        expect(unlockActivity, contains('BiometricPrompt.CryptoObject'));

        // Reuses VaultHosts from #3597 and keeps AppDomainResolver plug-in for #3601.
        expect(matcher, contains('VaultHosts.matches'));
        expect(matcher, contains('interface AppDomainResolver'));
      },
    );
  });
}
