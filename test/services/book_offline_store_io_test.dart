// cspell:ignore Moby

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/models/book.dart';
import 'package:quark/models/book_offline_record.dart';
import 'package:quark/services/book_offline_store.dart';
import 'package:quark/services/book_offline_store_io.dart';

void main() {
  late Directory tempDir;
  late IoBookOfflineStore store;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('quark_book_offline_test_');
    store = IoBookOfflineStore(root: () async => tempDir);
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  const book = Book(
    path: 'Books/moby.epub',
    fileName: 'moby.epub',
    title: 'Moby-Dick',
    authors: ['Herman Melville'],
    format: 'epub',
    size: 512,
    mtime: 1700000000,
  );

  test(
    'commits staging atomically, persists index, and isolates account scopes',
    () async {
      final aliceScope = bookOfflineScopeKey('https://home.local', 'alice');
      final bobScope = bookOfflineScopeKey('https://home.local', 'bob');

      await store.writeStagingBytes(
        aliceScope,
        book.key,
        'manifest.json',
        Uint8List.fromList(utf8.encode('{"metadata":{"title":"Moby-Dick"}}')),
      );
      await store.writeStagingBytes(
        aliceScope,
        book.key,
        'chapters/0.ndjson',
        Uint8List.fromList(utf8.encode('{"t":"end"}\n')),
      );

      final bytes = await store.commitStaging(
        aliceScope,
        BookOfflineRecord.fromBook(
          book,
          bundleBytes: 0,
          downloadedAt: DateTime.utc(2026, 6, 1),
        ),
      );
      expect(bytes, greaterThan(0));

      // Reopen a fresh store over the same directory to verify persistence.
      final reopened = IoBookOfflineStore(root: () async => tempDir);
      final aliceBooks = await reopened.listBooks(aliceScope);
      final bobBooks = await reopened.listBooks(bobScope);

      expect(aliceBooks, hasLength(1));
      expect(aliceBooks.single.title, 'Moby-Dick');
      expect(aliceBooks.single.bundleBytes, bytes);
      expect(bobBooks, isEmpty);

      final resolved = await reopened.resolveBundleFilePath(
        aliceScope,
        book.key,
        'manifest.json',
      );
      expect(resolved, isNotNull);
      expect(File(resolved!).existsSync(), isTrue);

      // Sign-out cleanup for alice removes alice's directory only.
      await reopened.writeStagingBytes(
        bobScope,
        book.key,
        'manifest.json',
        Uint8List.fromList([1, 2, 3]),
      );
      await reopened.commitStaging(
        bobScope,
        BookOfflineRecord.fromBook(
          book,
          bundleBytes: 0,
          downloadedAt: DateTime.utc(2026, 6, 1),
        ),
      );

      await reopened.forget(host: 'https://home.local', account: 'alice');
      expect(await reopened.listBooks(aliceScope), isEmpty);
      expect(await reopened.listBooks(bobScope), hasLength(1));

      // Host removal wipes every account under that host.
      await reopened.forget(host: 'https://home.local');
      expect(await reopened.listBooks(bobScope), isEmpty);
    },
  );

  test('rejects path traversal in relative bundle paths', () async {
    final scope = bookOfflineScopeKey('https://home.local', 'alice');
    await expectLater(
      store.writeStagingBytes(scope, book.key, '../escape.txt', Uint8List(1)),
      throwsArgumentError,
    );
  });
}
