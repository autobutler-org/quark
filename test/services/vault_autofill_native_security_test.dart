// cspell:ignore assetlinks biometry
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/services/vault_autofill_cache.dart';

/// Strip `/* ... */` and `// ...` comments while keeping string literals intact
/// enough for static security guardrail checks over native Kotlin/Swift files.
String _stripComments(String source) => source
    .replaceAll(RegExp(r'/\*[\s\S]*?\*/'), '')
    .replaceAll(RegExp(r'//.*'), '');

final _forbiddenKotlinLogging = RegExp(
  r'\b(?:android\.util\.Log|Log\.(?:v|d|i|w|e|wtf)|println|printStackTrace)\b|'
  r'\bprint\s*\(|\bSystem\.(?:out|err)\b',
);

final _forbiddenSwiftLogging = RegExp(
  r'\b(?:print|debugPrint|dump|NSLog|os_log|Logger)\s*\(|\bimport\s+os\b',
);

final _addFlagSecure = RegExp(
  r'window\.(?:addFlags|setFlags)\s*\([^)]*WindowManager\.LayoutParams\.FLAG_SECURE',
);

final _clearFlagSecure = RegExp(
  r'window\.clearFlags\s*\([^)]*WindowManager\.LayoutParams\.FLAG_SECURE',
);

bool _hasForbiddenKotlinLogging(String source) =>
    _forbiddenKotlinLogging.hasMatch(_stripComments(source));

bool _hasForbiddenSwiftLogging(String source) =>
    _forbiddenSwiftLogging.hasMatch(_stripComments(source));

bool _hasFlagSecure(String source) {
  final code = _stripComments(source);
  return _addFlagSecure.hasMatch(code) && !_clearFlagSecure.hasMatch(code);
}

/// Static security and privacy guardrails across Android and iOS native Vault
/// AutoFill sources (#6032), running in `test-frontend` on every pull request
/// alongside the native Android JUnit and iOS XCTest suites in `build.yml`.
void main() {
  group('guardrail detector self-tests (#6032)', () {
    test('detects Kotlin and Swift logging calls while ignoring comments', () {
      expect(
        _hasForbiddenKotlinLogging('android.util.Log.d("Vault", secret)'),
        isTrue,
      );
      expect(_hasForbiddenKotlinLogging('Log.w("Vault", username)'), isTrue);
      expect(_hasForbiddenKotlinLogging('println(password)'), isTrue);
      expect(_hasForbiddenKotlinLogging('print(password)'), isTrue);
      expect(_hasForbiddenKotlinLogging('System.err.println(err)'), isTrue);
      expect(_hasForbiddenKotlinLogging('err.printStackTrace()'), isTrue);
      expect(
        _hasForbiddenKotlinLogging(
          '// Never call android.util.Log or println(secret)\n'
          '/* Log.d("Vault", "comment") */\n'
          'val fp = VaultCrypto.fingerprint(vaultKey)',
        ),
        isFalse,
      );

      expect(_hasForbiddenSwiftLogging('print(password)'), isTrue);
      expect(_hasForbiddenSwiftLogging('debugPrint(entry)'), isTrue);
      expect(_hasForbiddenSwiftLogging('NSLog("%@", username)'), isTrue);
      expect(_hasForbiddenSwiftLogging('os_log("domain")'), isTrue);
      expect(_hasForbiddenSwiftLogging('Logger().info("secret")'), isTrue);
      expect(_hasForbiddenSwiftLogging('import os.log'), isTrue);
      expect(
        _hasForbiddenSwiftLogging(
          '/// Never logs via print(secret), NSLog, or os_log.\n'
          'let fp = VaultCrypto.fingerprint(vaultKey: key)',
        ),
        isFalse,
      );
    });

    test('detects FLAG_SECURE removal or clearing in Android activities', () {
      const protectedActivity = '''
override fun onCreate(savedInstanceState: Bundle?) {
    super.onCreate(savedInstanceState)
    window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
}
''';
      expect(_hasFlagSecure(protectedActivity), isTrue);
      expect(
        _hasFlagSecure(
          protectedActivity.replaceAll(
            'window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)',
            '// window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)',
          ),
        ),
        isFalse,
      );
      expect(
        _hasFlagSecure(
          '$protectedActivity\n'
          'window.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)',
        ),
        isFalse,
      );
    });
  });

  group('Android native Vault Autofill security guardrails (#6032)', () {
    final vaultDir = Directory(
      'android/app/src/main/kotlin/org/autobutler/vault',
    );
    final vaultFiles =
        vaultDir
            .listSync()
            .whereType<File>()
            .where((f) => f.path.endsWith('.kt'))
            .toList()
          ..sort((a, b) => a.path.compareTo(b.path));

    final allGuardedKotlinFiles = [
      ...vaultFiles,
      File(
        'android/app/src/main/kotlin/org/autobutler/VaultKeystoreChannel.kt',
      ),
      File('android/app/src/main/kotlin/org/autobutler/VaultKeyFile.kt'),
      File(
        'android/app/src/main/kotlin/org/autobutler/VaultIntegrityHeadFile.kt',
      ),
    ];

    test('zero secret logging, third-party DAL calls, or duplicated crypto', () {
      expect(vaultFiles.length, greaterThanOrEqualTo(15));
      for (final file in allGuardedKotlinFiles) {
        final raw = file.readAsStringSync();
        expect(
          _hasForbiddenKotlinLogging(raw),
          isFalse,
          reason: 'Forbidden logging call in ${file.path}',
        );
        expect(
          _stripComments(raw),
          isNot(contains('googleapis.com')),
          reason: 'Third-party googleapis.com reference in ${file.path}',
        );
        // Mutation check on the live file contents: appending a Log call fails.
        expect(
          _hasForbiddenKotlinLogging('$raw\nLog.d("Vault", "leak")'),
          isTrue,
        );
      }

      const allowedCryptoFiles = {'VaultCrypto.kt', 'VaultAutofillReader.kt'};
      for (final file in vaultFiles) {
        final name = file.uri.pathSegments.last;
        if (allowedCryptoFiles.contains(name)) continue;
        final code = _stripComments(file.readAsStringSync());
        expect(
          code,
          isNot(contains('ChaCha20')),
          reason: 'Duplicated ChaCha20 primitive in ${file.path}',
        );
        expect(
          code,
          isNot(contains('Cipher.getInstance')),
          reason: 'Duplicated Cipher.getInstance in ${file.path}',
        );
      }
    });

    test(
      'enforces FLAG_SECURE, CryptoObject, BIOMETRIC_STRONG, key wiping, and immutable PendingIntents',
      () {
        for (final path in [
          'android/app/src/main/kotlin/org/autobutler/vault/AutofillUnlockActivity.kt',
          'android/app/src/main/kotlin/org/autobutler/vault/AutofillSaveActivity.kt',
        ]) {
          final raw = File(path).readAsStringSync();
          final code = _stripComments(raw);
          expect(
            _hasFlagSecure(raw),
            isTrue,
            reason: '$path must enforce WindowManager.LayoutParams.FLAG_SECURE',
          );
          // Mutation check on the live activity source: removing FLAG_SECURE fails.
          expect(
            _hasFlagSecure(
              raw.replaceAll('WindowManager.LayoutParams.FLAG_SECURE', '0'),
            ),
            isFalse,
          );
          expect(code, contains('BiometricPrompt.CryptoObject'));
          expect(code, contains('BIOMETRIC_STRONG'));
          expect(code, contains('VaultCrypto.wipe(vaultKey)'));
          expect(code, contains('installedSingleSignerDigest('));
        }

        final serviceCode = _stripComments(
          File(
            'android/app/src/main/kotlin/org/autobutler/vault/QuarkAutofillService.kt',
          ).readAsStringSync(),
        );
        expect(serviceCode, contains('PendingIntent.FLAG_IMMUTABLE'));
        expect(serviceCode, isNot(contains('PendingIntent.FLAG_MUTABLE')));
        expect(serviceCode, contains('installedSingleSignerDigest('));
        expect(serviceCode, contains('parsed.wipe()'));

        final saveBridgeCode = _stripComments(
          File(
            'android/app/src/main/kotlin/org/autobutler/vault/VaultAutofillSaveBridge.kt',
          ).readAsStringSync(),
        );
        expect(saveBridgeCode, contains('VaultCrypto.wipe('));
      },
    );

    test(
      'keeps save credentials out of Intents/disk and verifies single-signer certs and direct HTTPS DAL',
      () {
        final saveActivityCode = _stripComments(
          File(
            'android/app/src/main/kotlin/org/autobutler/vault/AutofillSaveActivity.kt',
          ).readAsStringSync(),
        );
        expect(saveActivityCode, contains('EXTRA_SAVE_ID'));
        expect(saveActivityCode, isNot(contains('EXTRA_PASSWORD')));
        expect(saveActivityCode, isNot(contains('EXTRA_USERNAME')));

        final saveStoreCode = _stripComments(
          File(
            'android/app/src/main/kotlin/org/autobutler/vault/VaultAutofillSaveStore.kt',
          ).readAsStringSync(),
        );
        expect(saveStoreCode, contains('CharArray'));
        expect(saveStoreCode, contains('Arrays.fill(password'));
        expect(saveStoreCode, contains('TTL_MILLIS'));
        expect(saveStoreCode, isNot(contains('java.io.File')));
        expect(saveStoreCode, isNot(contains('getSharedPreferences')));

        final saveLayout = File(
          'android/app/src/main/res/layout/autofill_save_activity.xml',
        ).readAsStringSync();
        expect(saveLayout, contains('android:importantForAutofill="no"'));
        expect(saveLayout, contains('android:inputType="textPassword"'));

        final browsersCode = _stripComments(
          File(
            'android/app/src/main/kotlin/org/autobutler/vault/VaultAutofillBrowsers.kt',
          ).readAsStringSync(),
        );
        expect(browsersCode, contains('if (digests.size != 1) return null'));
        expect(browsersCode, contains('hasMultipleSigners()'));

        final appMatcherCode = _stripComments(
          File(
            'android/app/src/main/kotlin/org/autobutler/vault/VaultAutofillAppMatcher.kt',
          ).readAsStringSync(),
        );
        expect(appMatcherCode, contains(r'^[0-9a-f]{64}$'));
        expect(appMatcherCode, contains('VaultCrypto.constantTimeEquals'));

        final dalCode = _stripComments(
          File(
            'android/app/src/main/kotlin/org/autobutler/vault/VaultAutofillDigitalAssetLinks.kt',
          ).readAsStringSync(),
        );
        expect(dalCode, contains('/.well-known/assetlinks.json'));
        expect(dalCode, contains('HttpsURLConnection'));
        expect(dalCode, contains('instanceFollowRedirects = false'));
      },
    );
  });

  group('iOS native Vault Autofill security guardrails (#6032)', () {
    final credentialProviderFiles =
        Directory('ios/CredentialProvider')
            .listSync()
            .whereType<File>()
            .where((f) => f.path.endsWith('.swift'))
            .toList()
          ..sort((a, b) => a.path.compareTo(b.path));

    final guardedSwiftFiles = [
      File('ios/Shared/VaultAutofillReader.swift'),
      File('ios/Runner/VaultAutofillQuickTypeChannel.swift'),
      File('ios/Runner/VaultKeystoreChannel.swift'),
      ...credentialProviderFiles,
    ];

    test('zero secret logging or duplicated CryptoKit in autofill layer', () {
      expect(credentialProviderFiles.length, greaterThanOrEqualTo(6));
      for (final file in guardedSwiftFiles) {
        final raw = file.readAsStringSync();
        expect(
          _hasForbiddenSwiftLogging(raw),
          isFalse,
          reason: 'Forbidden logging call in ${file.path}',
        );
        expect(_hasForbiddenSwiftLogging('$raw\nprint("leak")'), isTrue);
      }

      for (final file in [
        File('ios/Runner/VaultAutofillQuickTypeChannel.swift'),
        ...credentialProviderFiles,
      ]) {
        expect(
          _stripComments(file.readAsStringSync()),
          isNot(contains('CryptoKit')),
          reason: 'Duplicated CryptoKit import in ${file.path}',
        );
      }
    });

    test(
      'enforces QuickType state gate, password-free identity keys, biometric gate, and key wiping',
      () {
        final quickTypeCode = _stripComments(
          File(
            'ios/Runner/VaultAutofillQuickTypeChannel.swift',
          ).readAsStringSync(),
        );
        final extensionHelperCode = _stripComments(
          File(
            'ios/CredentialProvider/CredentialIdentityStoreHelper.swift',
          ).readAsStringSync(),
        );
        final providerVcCode = _stripComments(
          File(
            'ios/CredentialProvider/CredentialProviderViewController.swift',
          ).readAsStringSync(),
        );
        final sessionCode = _stripComments(
          File(
            'ios/CredentialProvider/CredentialVaultSession.swift',
          ).readAsStringSync(),
        );

        expect(quickTypeCode, contains('guard state.isEnabled'));
        expect(quickTypeCode, contains('allowedIdentityKeys'));
        expect(quickTypeCode, isNot(contains('"password"')));
        expect(quickTypeCode, contains('accountPart.hasPrefix("acct_")'));
        expect(quickTypeCode, contains('accountPart.count == 69'));

        // Extension recordIdentifier parser agrees with Dart's `<accountKey>:<itemId>`.
        expect(extensionHelperCode, contains(r'\(accountKey):\(itemId)'));
        expect(
          VaultAutofillCache.isValidAccountKey('acct_${'0' * 64}'),
          isTrue,
        );

        // Extension never releases credentials silently and wipes decrypted buffers.
        expect(providerVcCode, contains('.userInteractionRequired'));
        expect(sessionCode, contains('localizedFallbackTitle = ""'));
        expect(sessionCode, contains('VaultCrypto.wipe(&'));
      },
    );
  });
}
