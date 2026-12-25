// cspell:ignore assetlinks
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/models/vault_item.dart';
import 'package:quark/services/vault_autofill_cache.dart';
import 'package:quark/services/vault_autofill_cache_io.dart';
import 'package:quark/services/vault_autofill_cache_web.dart';
import 'package:quark/services/vault_biometric_keystore.dart';
import 'package:quark/utils/error_text.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final fingerprint = Uint8List.fromList(List.generate(16, (i) => i + 1));

  group('VaultAutofillCache.accountKey', () {
    test('matches vaultBiometricAccountKey identically', () {
      final a = VaultAutofillCache.accountKey(
        host: 'https://Quark.Local///',
        username: 'grace',
      );
      final biometric = vaultBiometricAccountKey(
        host: 'https://quark.local',
        username: 'grace',
      );
      expect(a, isNotNull);
      expect(a, biometric);
      expect(VaultAutofillCache.isValidAccountKey(a!), isTrue);
    });

    test('distinguishes hosts and usernames and rejects blanks', () {
      final a = VaultAutofillCache.accountKey(
        host: 'https://quark.local',
        username: 'grace',
      );
      final b = VaultAutofillCache.accountKey(
        host: 'https://quark.local',
        username: 'ada',
      );
      final c = VaultAutofillCache.accountKey(
        host: 'https://other.local',
        username: 'grace',
      );
      expect({a, b, c}, hasLength(3));
      expect(
        VaultAutofillCache.accountKey(host: null, username: 'grace'),
        isNull,
      );
      expect(
        VaultAutofillCache.accountKey(
          host: 'https://quark.local',
          username: '',
        ),
        isNull,
      );
    });

    test('rejects invalid or path-traversing account keys', () {
      for (final bad in [
        '',
        'acct_short',
        '../escape',
        'acct_${'g' * 64}',
        'acct_${'A' * 64}',
        'other_${'a' * 64}',
      ]) {
        expect(VaultAutofillCache.isValidAccountKey(bad), isFalse);
        expect(() => VaultAutofillCache.fileName(bad), throwsArgumentError);
      }
    });
  });

  group('VaultAutofillCache.encode and decode', () {
    test('encodes exact server ciphertext bytes and round-trips cleanly', () {
      final serverJson = [
        {
          'id': 7,
          'ciphertext': base64Encode(List.generate(48, (i) => i)),
          'nonce': base64Encode(List.generate(24, (i) => 200 + i % 50)),
          'formatVersion': 1,
        },
        {
          'id': 42,
          'ciphertext': base64Encode(List.generate(32, (i) => 255 - i)),
          'nonce': base64Encode(List.generate(24, (i) => i * 3)),
          'formatVersion': 1,
        },
      ];
      final items = [
        for (final raw in serverJson) VaultCiphertext.fromJson(raw),
      ];
      final syncedAt = DateTime.utc(2026, 10, 20, 12, 30);

      final encoded = VaultAutofillCache.encode(
        host: 'https://quark.local/',
        username: 'grace',
        keyFingerprint: fingerprint,
        items: items,
        syncedAt: syncedAt,
      );
      final json = jsonDecode(encoded) as Map<String, dynamic>;
      expect(json, {
        'schema': VaultAutofillCache.schema,
        'host': 'https://quark.local',
        'username': 'grace',
        'keyFingerprint': base64Encode(fingerprint),
        'syncedAt': '2026-10-20T12:30:00.000Z',
        'counter': 0,
        'manifest': null,
        'items': serverJson,
      });

      final decoded = VaultAutofillCache.decode(encoded);
      expect(decoded, isNotNull);
      expect(decoded!.schema, VaultAutofillCache.schema);
      expect(decoded.host, 'https://quark.local');
      expect(decoded.username, 'grace');
      expect(decoded.keyFingerprint, fingerprint);
      expect(decoded.syncedAt, syncedAt);
      expect(decoded.counter, 0);
      expect(decoded.manifest, isNull);
      expect(decoded.items, hasLength(2));
      expect(decoded.items[0].id, 7);
      expect(decoded.items[0].ciphertext, items[0].ciphertext);
      expect(decoded.items[0].nonce, items[0].nonce);
      expect(decoded.items[0].formatVersion, 1);
      expect(decoded.isStaleAt(syncedAt.add(const Duration(days: 7))), isFalse);
      expect(
        decoded.isStaleAt(syncedAt.add(const Duration(days: 7, seconds: 1))),
        isTrue,
      );
    });

    test(
      'round-trips non-zero manifest counter and binary manifest and decodes legacy omitted fields',
      () {
        final manifestBytes = Uint8List.fromList(
          List.generate(92, (i) => (i * 7) & 0xff),
        );
        final syncedAt = DateTime.utc(2026, 12, 24, 9, 15);
        final encoded = VaultAutofillCache.encode(
          host: 'https://quark.local',
          username: 'grace',
          keyFingerprint: fingerprint,
          counter: 9007199254740991,
          manifest: manifestBytes,
          items: const [],
          syncedAt: syncedAt,
        );
        final decoded = VaultAutofillCache.decode(encoded);
        expect(decoded, isNotNull);
        expect(decoded!.counter, 9007199254740991);
        expect(decoded.manifest, manifestBytes);

        // Pre-#5486 JSON without counter or manifest keys defaults to 0 and null.
        final legacyRaw = jsonEncode({
          'schema': VaultAutofillCache.schema,
          'host': 'https://quark.local',
          'username': 'grace',
          'keyFingerprint': base64Encode(fingerprint),
          'syncedAt': syncedAt.toIso8601String(),
          'items': const <Object>[],
        });
        final legacyDecoded = VaultAutofillCache.decode(legacyRaw);
        expect(legacyDecoded, isNotNull);
        expect(legacyDecoded!.counter, 0);
        expect(legacyDecoded.manifest, isNull);
      },
    );

    test(
      'validates encode inputs and rejects malformed payloads on decode',
      () {
        expect(
          () => VaultAutofillCache.encode(
            host: '   ',
            username: 'grace',
            keyFingerprint: fingerprint,
            items: const [],
            syncedAt: DateTime.utc(2026),
          ),
          throwsArgumentError,
        );
        expect(
          () => VaultAutofillCache.encode(
            host: 'https://quark.local',
            username: '',
            keyFingerprint: fingerprint,
            items: const [],
            syncedAt: DateTime.utc(2026),
          ),
          throwsArgumentError,
        );
        expect(
          () => VaultAutofillCache.encode(
            host: 'https://quark.local',
            username: 'grace',
            keyFingerprint: Uint8List(8),
            items: const [],
            syncedAt: DateTime.utc(2026),
          ),
          throwsArgumentError,
        );

        expect(VaultAutofillCache.decode('not json'), isNull);
        expect(VaultAutofillCache.decode('{"schema":2}'), isNull);
        expect(
          VaultAutofillCache.decode(
            jsonEncode({
              'schema': 1,
              'host': 'https://quark.local',
              'username': 'grace',
              'keyFingerprint': base64Encode([1, 2, 3]),
              'syncedAt': '2026-10-20T12:00:00.000Z',
              'items': const <Object>[],
            }),
          ),
          isNull,
        );
        expect(
          () => VaultAutofillCache.encode(
            host: 'https://quark.local',
            username: 'grace',
            keyFingerprint: fingerprint,
            counter: -1,
            items: const [],
            syncedAt: DateTime.utc(2026),
          ),
          throwsRangeError,
        );
        expect(
          () => VaultAutofillCache.encode(
            host: 'https://quark.local',
            username: 'grace',
            keyFingerprint: fingerprint,
            counter: 1,
            manifest: Uint8List(0),
            items: const [],
            syncedAt: DateTime.utc(2026),
          ),
          throwsArgumentError,
        );
        for (final badExtra in [
          {'counter': -1},
          {'counter': null},
          {'counter': 1.5},
          {'counter': '1'},
          {'manifest': ''},
          {'manifest': 42},
        ]) {
          expect(
            VaultAutofillCache.decode(
              jsonEncode({
                'schema': 1,
                'host': 'https://quark.local',
                'username': 'grace',
                'keyFingerprint': base64Encode(fingerprint),
                'syncedAt': '2026-10-20T12:00:00.000Z',
                'items': const <Object>[],
                ...badExtra,
              }),
            ),
            isNull,
            reason: '$badExtra',
          );
        }
      },
    );
  });

  group('NativeVaultAutofillCacheStore', () {
    late Directory root;
    late List<String> excludedPaths;
    late NativeVaultAutofillCacheStore store;
    final keyA = VaultAutofillCache.accountKey(
      host: 'https://quark.local',
      username: 'grace',
    )!;
    final keyB = VaultAutofillCache.accountKey(
      host: 'https://quark.local',
      username: 'ada',
    )!;

    setUp(() {
      root = Directory.systemTemp.createTempSync('vault_autofill_cache_test');
      excludedPaths = [];
      store = NativeVaultAutofillCacheStore(
        directory: ({bool create = false}) async =>
            '${root.path}/${VaultAutofillCache.directoryName}',
        excludeFromBackup: (path) async => excludedPaths.add(path),
      );
    });

    tearDown(() => root.deleteSync(recursive: true));

    List<String> fileNames() {
      final dir = Directory('${root.path}/${VaultAutofillCache.directoryName}');
      if (!dir.existsSync()) return const [];
      return [for (final entity in dir.listSync()) entity.uri.pathSegments.last]
        ..sort();
    }

    test(
      'writes atomically, excludes from backup, and leaves no temp file',
      () async {
        await store.write(keyA, '{"v":1}');
        await store.write(keyA, '{"v":2,"x":"ü"}');

        expect(fileNames(), ['$keyA.json']);
        expect(await store.read(keyA), '{"v":2,"x":"ü"}');
        expect(
          excludedPaths,
          contains('${root.path}/${VaultAutofillCache.directoryName}'),
        );
        expect(
          File(
            '${root.path}/${VaultAutofillCache.directoryName}/$keyA.json',
          ).readAsBytesSync(),
          utf8.encode('{"v":2,"x":"ü"}'),
        );
      },
    );

    test('writing another account removes the previous account file', () async {
      await store.write(keyA, '{"a":1}');
      await store.write(keyB, '{"b":2}');
      expect(fileNames(), ['$keyB.json']);
      expect(await store.read(keyA), isNull);
      expect(await store.read(keyB), '{"b":2}');
    });

    test(
      'writing preserves native autofill sidecars while clear wipes everything',
      () async {
        await store.write(keyA, '{"a":1}');
        final dir = Directory(
          '${root.path}/${VaultAutofillCache.directoryName}',
        );
        File('${dir.path}/pending-app-links.json').writeAsStringSync('{}');
        File('${dir.path}/assetlinks-cache.json').writeAsStringSync('{}');

        await store.write(keyB, '{"b":2}');
        expect(fileNames(), [
          '$keyB.json',
          'assetlinks-cache.json',
          'pending-app-links.json',
        ]);

        await store.clear();
        expect(fileNames(), isEmpty);
      },
    );

    test(
      'delete removes one account file and any leftover temp file',
      () async {
        await store.write(keyA, '{"a":1}');
        File(
          '${root.path}/${VaultAutofillCache.directoryName}/$keyA.json.tmp',
        ).writeAsStringSync('partial');

        await store.delete(keyA);
        expect(fileNames(), isEmpty);
        expect(await store.read(keyA), isNull);
      },
    );

    test('clear removes the cache directory and is idempotent', () async {
      await store.write(keyA, '{"a":1}');
      await store.clear();
      expect(
        Directory(
          '${root.path}/${VaultAutofillCache.directoryName}',
        ).existsSync(),
        isFalse,
      );
      await store.clear();
    });

    test(
      'rejects invalid keys on write and ignores them on read/delete',
      () async {
        await expectLater(store.write('../bad', '{}'), throwsArgumentError);
        expect(await store.read('../bad'), isNull);
        await store.delete('../bad');
      },
    );

    test('resolves directory through the platform channel on mobile', () async {
      const channel = MethodChannel('test/vault_autofill_channel');
      final calls = <MethodCall>[];
      final targetDir = '${root.path}/from_channel';
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            calls.add(call);
            if (call.method == 'autofillCacheDirectory') {
              return targetDir;
            }
            return null;
          });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null);
      });

      final mobileStore = NativeVaultAutofillCacheStore(
        channel: channel,
        isSupportedPlatform: () => true,
        excludeFromBackup: (_) async {},
      );
      await mobileStore.write(keyA, '{"ok":true}');
      expect(await mobileStore.read(keyA), '{"ok":true}');
      await mobileStore.clear();

      expect(
        calls.map((c) => (c.method, (c.arguments as Map)['create'])).toList(),
        [
          ('autofillCacheDirectory', true),
          ('autofillCacheDirectory', false),
          ('autofillCacheDirectory', false),
        ],
      );
    });

    test(
      'no-ops on desktop or when container directory is unavailable',
      () async {
        const channel = MethodChannel('test/vault_autofill_desktop');
        var calls = 0;
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, (call) async {
              calls++;
              return null;
            });
        addTearDown(() {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(channel, null);
        });

        final desktop = NativeVaultAutofillCacheStore(
          channel: channel,
          isSupportedPlatform: () => false,
        );
        await desktop.write(keyA, '{}');
        expect(await desktop.read(keyA), isNull);
        await desktop.delete(keyA);
        await desktop.clear();
        expect(calls, 0);

        final unavailable = NativeVaultAutofillCacheStore(
          channel: channel,
          isSupportedPlatform: () => true,
        );
        await unavailable.write(keyA, '{}');
        expect(await unavailable.read(keyA), isNull);
        await unavailable.clear();
      },
    );
  });

  group('WebVaultAutofillCacheStore and helpers', () {
    test('web stub performs no-ops', () async {
      const stub = WebVaultAutofillCacheStore();
      final key = VaultAutofillCache.accountKey(
        host: 'https://quark.local',
        username: 'grace',
      )!;
      await stub.write(key, '{}');
      expect(await stub.read(key), isNull);
      await stub.delete(key);
      await stub.clear();
    });

    test('forgetVaultAutofillCache deletes only the named account', () async {
      final deleted = <String>[];
      final fakeStore = _RecordingStore(onDelete: deleted.add);
      final expected = VaultAutofillCache.accountKey(
        host: 'https://quark.local',
        username: 'grace',
      )!;

      await forgetVaultAutofillCache(
        host: 'https://quark.local',
        username: 'grace',
        store: fakeStore,
      );
      await forgetVaultAutofillCache(
        host: null,
        username: 'grace',
        store: fakeStore,
      );
      expect(deleted, [expected]);
    });

    test('Errors.vaultAutofillStale uses plain wording', () {
      expect(
        Errors.vaultAutofillStale('Oct 20, 2026'),
        'Last updated Oct 20, 2026. Open Quark to refresh.',
      );
    });
  });
}

class _RecordingStore implements VaultAutofillCacheStore {
  _RecordingStore({required this.onDelete});

  final void Function(String accountKey) onDelete;

  @override
  Future<void> clear() async {}

  @override
  Future<void> delete(String accountKey) async => onDelete(accountKey);

  @override
  Future<String?> read(String accountKey) async => null;

  @override
  Future<void> write(String accountKey, String contents) async {}
}
