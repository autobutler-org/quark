// cspell:ignore octocat
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/models/account_keys.dart';
import 'package:quark/models/vault_item.dart';
import 'package:quark/services/account_crypto.dart';
import 'package:quark/services/vault_autofill_cache.dart';
import 'package:quark/services/vault_biometric_keystore.dart';
import 'package:quark/utils/error_text.dart';

const _vectorsPath = 'test/testdata/vault_autofill_vectors.json';

Uint8List _byteList(Object? raw) =>
    Uint8List.fromList((raw! as List).cast<int>());

/// Host-or-parent-domain matching rule shared with native autofill readers
/// (#3597): matches when [url]'s host equals [site]'s host or is a subdomain
/// of [site]'s host.
bool _matchesHost(String url, String site) {
  final host = VaultItemData.hostOf(url);
  final siteHost = VaultItemData.hostOf(site);
  return host.isNotEmpty &&
      siteHost.isNotEmpty &&
      (host == siteHost || host.endsWith('.$siteHost'));
}

/// Pins the shared vector file (`test/testdata/vault_autofill_vectors.json`)
/// against the Dart vault implementation so Dart, iOS Swift
/// (`ios/Shared/VaultAutofillReader.swift`), Android Kotlin
/// (`android/app/src/main/kotlin/org/autobutler/vault/`), and the browser
/// extension can never drift (#3597).
void main() {
  late AccountCrypto crypto;
  late Map<String, dynamic> vectors;

  setUpAll(() async {
    crypto = await AccountCrypto.load();
    vectors =
        jsonDecode(File(_vectorsPath).readAsStringSync())
            as Map<String, dynamic>;
  });

  group('wrap vectors', () {
    test('deriveAuthKeys and unwrapVaultKey match the shared wrap vector', () {
      final wrap = vectors['wrap'] as Map<String, dynamic>;
      final salt = base64Decode(wrap['salt'] as String);
      final kdfJson = wrap['kdfParams'] as Map<String, dynamic>;
      final params = KdfParams(
        opsLimit: kdfJson['opsLimit'] as int,
        memLimit: kdfJson['memLimit'] as int,
      );

      final derived = crypto.deriveAuthKeys(
        wrap['password'] as String,
        salt,
        params,
      );
      addTearDown(derived.dispose);

      expect(
        derived.vaultWrapKey.extractBytes(),
        _byteList(wrap['vaultWrapKey']),
      );

      final opened = crypto.unwrapVaultKey(
        WrappedSecret(
          wrapped: base64Decode(wrap['wrapped'] as String),
          salt: salt,
        ),
        derived.vaultWrapKey,
        wrongSecret: 'wrong',
      );
      addTearDown(opened.dispose);

      expect(opened.extractBytes(), _byteList(wrap['vaultKey']));
    });

    test('rejects every invalid wrap vector', () {
      final wrap = vectors['wrap'] as Map<String, dynamic>;
      final salt = base64Decode(wrap['salt'] as String);
      final rejections = (wrap['rejections'] as List)
          .cast<Map<String, dynamic>>();

      for (final rejection in rejections) {
        final key = crypto.importVaultKey(_byteList(rejection['key']));
        addTearDown(key.dispose);

        expect(
          () => crypto.unwrapWithKey(
            WrappedSecret(
              wrapped: base64Decode(rejection['wrapped'] as String),
              salt: salt,
            ),
            key,
            wrongSecret: 'wrong',
          ),
          throwsA(isA<MessageException>()),
          reason: rejection['name'] as String,
        );
      }
    });
  });

  group('item vectors', () {
    test('decrypts the primary shared item vector and additional items', () {
      final item = vectors['item'] as Map<String, dynamic>;
      final key = crypto.importVaultKey(_byteList(item['key']));
      addTearDown(key.dispose);

      final opened = crypto.decryptVaultItem(
        base64Decode(item['ciphertext'] as String),
        base64Decode(item['nonce'] as String),
        key,
        formatVersion: item['formatVersion'] as int,
        wrongKey: 'wrong',
      );
      expect(utf8.decode(opened), item['plaintext']);

      final decoded = VaultItemData.decode(opened);
      expect(decoded.kind, VaultItemKind.entry);
      expect(decoded.name, 'GitHub');
      expect(decoded.url, 'https://github.com/login');
      expect(decoded.username, 'octocat');
      expect(decoded.password, 'hunter2');
      expect(decoded.totpSecret, 'JBSWY3DPEHPK3PXP');
      expect(decoded.folderId, 7);
      expect(decoded.customFields, hasLength(1));
      expect(decoded.customFields.single.label, 'pin');
      expect(decoded.customFields.single.value, '1234');
      expect(decoded.customFields.single.hidden, isTrue);

      final additional = (item['additionalItems'] as List)
          .cast<Map<String, dynamic>>();
      for (final extra in additional) {
        final extraKey = crypto.importVaultKey(_byteList(extra['key']));
        addTearDown(extraKey.dispose);
        final extraPlaintext = crypto.decryptVaultItem(
          base64Decode(extra['ciphertext'] as String),
          base64Decode(extra['nonce'] as String),
          extraKey,
          formatVersion: extra['formatVersion'] as int,
          wrongKey: 'wrong',
        );
        expect(
          utf8.decode(extraPlaintext),
          extra['plaintext'],
          reason: extra['name'] as String,
        );
      }
    });

    test('fails closed on every item rejection vector', () {
      final item = vectors['item'] as Map<String, dynamic>;
      final rejections = (item['rejections'] as List)
          .cast<Map<String, dynamic>>();

      for (final rejection in rejections) {
        final key = crypto.importVaultKey(_byteList(rejection['key']));
        addTearDown(key.dispose);

        expect(
          () => crypto.decryptVaultItem(
            base64Decode(rejection['ciphertext'] as String),
            base64Decode(rejection['nonce'] as String),
            key,
            formatVersion: rejection['formatVersion'] as int,
            wrongKey: 'wrong',
          ),
          throwsA(anyOf(isA<MessageException>(), isA<RangeError>())),
          reason: rejection['name'] as String,
        );
      }
    });
  });

  group('fingerprint and account key vectors', () {
    test('vaultKeyFingerprint matches every pinned keyed BLAKE2b vector', () {
      final fingerprints = (vectors['fingerprints'] as List)
          .cast<Map<String, dynamic>>();
      expect(fingerprints, isNotEmpty);

      for (final entry in fingerprints) {
        final key = crypto.importVaultKey(_byteList(entry['key']));
        addTearDown(key.dispose);
        expect(
          base64Encode(crypto.vaultKeyFingerprint(key)),
          entry['fingerprint'],
          reason: entry['name'] as String,
        );
      }
    });

    test('accountKey normalization matches every pinned vector', () {
      final rows = (vectors['accountKeys'] as List)
          .cast<Map<String, dynamic>>();
      expect(rows, isNotEmpty);

      for (final row in rows) {
        final host = row['host'] as String;
        final username = row['username'] as String;
        final expected = row['accountKey'] as String?;

        expect(
          VaultAutofillCache.accountKey(host: host, username: username),
          expected,
          reason: '$host / $username',
        );
        expect(
          vaultBiometricAccountKey(host: host, username: username),
          expected,
          reason: '$host / $username',
        );
      }
    });
  });

  group('shared autofill cache snapshot vectors', () {
    test('VaultAutofillCache.decode and VaultAutofillCache.encode agree on '
        'the shared cache fixture', () {
      final fixture = vectors['cacheSnapshot'] as Map<String, dynamic>;
      final rawJson = fixture['json'] as String;
      final snapshot = VaultAutofillCache.decode(rawJson);
      expect(snapshot, isNotNull);

      final key = crypto.importVaultKey(_byteList(fixture['vaultKey']));
      addTearDown(key.dispose);
      expect(snapshot!.keyFingerprint, crypto.vaultKeyFingerprint(key));

      // Re-encoding the decoded snapshot produces byte-identical JSON.
      final reEncoded = VaultAutofillCache.encode(
        host: snapshot.host,
        username: snapshot.username,
        keyFingerprint: snapshot.keyFingerprint,
        items: snapshot.items,
        syncedAt: snapshot.syncedAt,
      );
      expect(reEncoded, rawJson);

      final opened = <int, VaultItemData>{};
      for (final item in snapshot.items) {
        if (item.formatVersion != VaultItemData.formatVersion) continue;
        final bytes = crypto.decryptVaultItem(
          item.ciphertext,
          item.nonce,
          key,
          formatVersion: item.formatVersion,
          wrongKey: 'wrong',
        );
        opened[item.id] = VaultItemData.decode(bytes);
      }
      expect(opened.keys.toList(), fixture['expectedOpenedIds']);

      final queries = (fixture['matchesForUrl'] as List)
          .cast<Map<String, dynamic>>();
      for (final query in queries) {
        final url = query['url'] as String;
        final matchedIds = <int>[
          for (final entry in opened.entries)
            if (entry.value.kind == VaultItemKind.entry &&
                entry.value.matchMode != VaultMatchMode.never &&
                switch (entry.value.matchMode) {
                  VaultMatchMode.host =>
                    VaultItemData.hostOf(url).isNotEmpty &&
                        VaultItemData.hostOf(url) ==
                            VaultItemData.hostOf(entry.value.url),
                  VaultMatchMode.never => false,
                  _ => _matchesHost(url, entry.value.url),
                })
              entry.key,
        ];
        expect(matchedIds, query['expectedIds'], reason: url);
      }

      // Mismatched fingerprint decodes syntactically but disagrees with key.
      final mismatched = VaultAutofillCache.decode(
        fixture['mismatchedFingerprintJson'] as String,
      );
      expect(mismatched, isNotNull);
      expect(
        mismatched!.keyFingerprint,
        isNot(crypto.vaultKeyFingerprint(key)),
      );

      for (final bad
          in (fixture['invalidSnapshots'] as List)
              .cast<Map<String, dynamic>>()) {
        expect(
          VaultAutofillCache.decode(bad['json'] as String),
          isNull,
          reason: bad['name'] as String,
        );
      }
    });
  });

  group('Android VaultKeyFile layout vector', () {
    test('AAD and 77-byte record header match VaultKeyFile format v1', () {
      final keyFile = vectors['androidKeyFile'] as Map<String, dynamic>;
      final accountKey = keyFile['accountKey'] as String;
      final fingerprint = base64Decode(keyFile['fingerprint'] as String);
      final iv = base64Decode(keyFile['iv'] as String);
      final aad = base64Decode(keyFile['aad'] as String);
      final record = base64Decode(keyFile['record'] as String);
      final vaultKey = crypto.importVaultKey(_byteList(keyFile['vaultKey']));
      addTearDown(vaultKey.dispose);

      expect(VaultAutofillCache.isValidAccountKey(accountKey), isTrue);
      expect(fingerprint, crypto.vaultKeyFingerprint(vaultKey));
      expect(iv, hasLength(12));
      expect(record, hasLength(77));
      expect(record[0], 1);
      expect(record.sublist(1, 17), fingerprint);
      expect(record.sublist(17, 29), iv);

      final expectedAad = Uint8List.fromList([
        ...utf8.encode('quark-vault-keystore-v1'),
        0,
        1,
        ...utf8.encode(accountKey),
        0,
        ...fingerprint,
      ]);
      expect(aad, expectedAad);
    });
  });

  group('host parsing and matching vectors', () {
    test('VaultItemData.hostOf agrees with every pinned host vector', () {
      final rows = (vectors['hosts'] as List).cast<Map<String, dynamic>>();
      expect(rows, isNotEmpty);

      for (final row in rows) {
        expect(
          VaultItemData.hostOf(row['url'] as String),
          row['host'],
          reason: row['url'] as String,
        );
      }
    });

    test('host matching agrees with every pinned match vector', () {
      final rows = (vectors['matches'] as List).cast<Map<String, dynamic>>();
      expect(rows, isNotEmpty);

      for (final row in rows) {
        expect(
          _matchesHost(row['url'] as String, row['site'] as String),
          row['matches'],
          reason: '${row['url']} vs ${row['site']}',
        );
      }
    });
  });

  group('item JSON vectors', () {
    test('VaultItemData.decode agrees with every pinned item JSON vector', () {
      final rows = (vectors['itemJson'] as List).cast<Map<String, dynamic>>();
      expect(rows, isNotEmpty);

      for (final row in rows) {
        final name = row['name'] as String;
        final rawBytes = Uint8List.fromList(utf8.encode(row['json'] as String));
        if (row['error'] == true) {
          expect(
            () => VaultItemData.decode(rawBytes),
            throwsA(anything),
            reason: name,
          );
          continue;
        }
        final decoded = VaultItemData.decode(rawBytes);
        final expected = row['item'] as Map<String, dynamic>;
        expect(decoded.kind.name, expected['kind'], reason: name);
        expect(decoded.name, expected['name'], reason: name);
        expect(decoded.url, expected['url'], reason: name);
        expect(decoded.username, expected['username'], reason: name);
        expect(decoded.password, expected['password'], reason: name);
        expect(decoded.notes, expected['notes'], reason: name);
        expect(decoded.totpSecret, expected['totpSecret'], reason: name);
        expect(decoded.folderId, expected['folderId'], reason: name);
        expect(decoded.matchMode.name, expected['matchMode'], reason: name);
        expect(
          [for (final f in decoded.customFields) f.toJson()],
          expected['customFields'],
          reason: name,
        );
      }
    });
  });

  group('native reader constant parity', () {
    test('Swift and Kotlin readers pin the exact Dart wire and storage '
        'constants', () {
      final swift = File(
        'ios/Shared/VaultAutofillReader.swift',
      ).readAsStringSync();
      final kotlinCrypto = File(
        'android/app/src/main/kotlin/org/autobutler/vault/VaultCrypto.kt',
      ).readAsStringSync();
      final kotlinReader = File(
        'android/app/src/main/kotlin/org/autobutler/vault/VaultAutofillReader.kt',
      ).readAsStringSync();

      for (final constant in [
        'quark-vault-item-v1',
        'quark-vault-key-fingerprint-v1',
        VaultAutofillCache.appGroup,
        VaultAutofillCache.directoryName,
        'org.autobutler.quark.vault',
      ]) {
        expect(swift, contains(constant), reason: 'Swift missing $constant');
      }

      for (final constant in [
        'quark-vault-item-v1',
        'quark-vault-key-fingerprint-v1',
        'ChaCha20-Poly1305',
      ]) {
        expect(
          kotlinCrypto,
          contains(constant),
          reason: 'Kotlin VaultCrypto missing $constant',
        );
      }

      for (final constant in [
        'AndroidKeyStore',
        'quark_vault_autofill_v1',
        'vault-keystore',
        VaultAutofillCache.directoryName,
        'AES/GCM/NoPadding',
      ]) {
        expect(
          kotlinReader,
          contains(constant),
          reason: 'Kotlin VaultAutofillReader missing $constant',
        );
      }
    });
  });
}
