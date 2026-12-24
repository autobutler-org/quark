// cspell:ignore Earthsea

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:quark/controllers/book_offline_controller.dart';
import 'package:quark/controllers/books_controller.dart';
import 'package:quark/models/book.dart';
import 'package:quark/models/local_reading_place.dart';
import 'package:quark/models/reading_state.dart';
import 'package:quark/services/book_offline_download_manager.dart';
import 'package:quark/services/book_offline_store_io.dart';
import 'package:quark/utils/book_offline_sync.dart';
import 'package:quark_widgets/quark_widgets.dart' show BookOfflineStatus;
import 'package:shared_preferences/shared_preferences.dart';

Uint8List _testManifest(String title) => Uint8List.fromList(
  utf8.encode(
    jsonEncode({
      'metadata': {
        'title': title,
        'authors': ['Ursula K. Le Guin'],
      },
      'spine': [
        {'index': 0, 'size': 42},
      ],
      'contents': const [],
    }),
  ),
);

Uint8List _testChapter(String text) => Uint8List.fromList(
  utf8.encode(
    [
      jsonEncode({'type': 'meta', 'version': 1, 'format': 'epub'}),
      jsonEncode({
        'type': 'paragraph',
        'runs': [
          {'text': text},
        ],
      }),
      jsonEncode({
        'type': 'end',
        'truncated': false,
        'words': 2,
        'characters': text.length,
        'paragraphs': 1,
      }),
    ].join('\n'),
  ),
);

void main() {
  late Directory tempDir;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    tempDir = await Directory.systemTemp.createTemp('quark_offline_ctrl_test_');
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  test(
    'BookOfflineController saves, reads offline, removes, and syncs pending reading positions',
    () async {
      const scope = 'https://quark.local\u0000alice';
      const book = Book(
        path: 'Books/earthsea.epub',
        fileName: 'earthsea.epub',
        title: 'A Wizard of Earthsea',
        authors: ['Ursula K. Le Guin'],
        format: 'epub',
        size: 1024,
      );

      final store = IoBookOfflineStore(root: () async => tempDir);
      final localPlaces = <String, LocalReadingPlace>{
        book.path: LocalReadingPlace(
          locator: '{"chapter":0,"block":1,"offset":0}',
          progress: 0.5,
          updatedAt: DateTime.utc(2026, 6, 1, 12, 0),
          deviceName: 'Phone',
          pendingSync: true,
        ),
      };
      var syncedToServer = 0;

      final controller = BookOfflineController(
        storage: store,
        scope: () => scope,
        isSupportedOverride: true,
        listLocalPlaces: ({scope}) async => {book.key: localPlaces[book.path]!},
        clearLocalPlaces: ({required host, account}) async =>
            localPlaces.clear(),
        downloadManager: BookOfflineDownloadManager(
          storage: store,
          fetchManifestBytes: (_, {serial}) async =>
              _testManifest('A Wizard of Earthsea'),
          fetchChapterBytes: (_, _, {serial}) async =>
              _testChapter('Only in silence the word.'),
          fetchPartBytes: (_, _, {serial}) async => Uint8List(0),
          fetchPdfStream: (_, {serial, offset = 0}) =>
              throw UnimplementedError(),
          fetchComicManifestBytes: (_, {serial}) => throw UnimplementedError(),
          fetchComicPageBytes: (_, _, {serial, maxBytes = 0}) =>
              throw UnimplementedError(),
        ),
        syncManager: BookOfflineSyncManager(
          listPendingPlaces: ({scope}) async => [
            for (final entry in localPlaces.entries)
              if (entry.value.pendingSync)
                BookOfflinePendingPlace(relPath: entry.key, place: entry.value),
          ],
          pushReadingState:
              (
                relPath, {
                serial,
                required locator,
                required progress,
                deviceName,
                clientUpdatedAt,
              }) async {
                syncedToServer++;
                return ReadingState(
                  locator: locator,
                  progress: progress,
                  deviceName: deviceName ?? '',
                  updatedAt: clientUpdatedAt,
                );
              },
          writeLocalPlace: (relPath, place, {serial, scope}) async {
            localPlaces[relPath] = place;
          },
          deleteLocalPlace: (relPath, {serial, scope}) async {
            localPlaces.remove(relPath);
          },
        ),
        syncRetryInterval: Duration.zero,
      );
      addTearDown(controller.dispose);

      await controller.reload();
      expect(controller.savedCount, 0);
      expect(controller.pendingSyncCount, 1);

      // Save the book locally.
      final record = await controller.saveBook(book);
      expect(record.bundleBytes, greaterThan(0));
      expect(controller.isSaved(book.path), isTrue);
      expect(controller.stateFor(book.key).status, BookOfflineStatus.saved);
      expect(controller.totalBytes, record.bundleBytes);

      // Open the saved book completely offline from disk.
      final manifest = await controller.readManifest(book.path);
      expect(manifest?.title, 'A Wizard of Earthsea');
      final blocks = await controller.readChapter(book.path, 0);
      expect(blocks, isNotEmpty);

      // BooksController falls back to saved books with local progress when
      // Quark is unreachable.
      final booksController = BooksController(
        offlineBooks: controller,
        listBooks: (_, _) async =>
            throw http.ClientException('Network is unreachable'),
      );
      addTearDown(booksController.dispose);
      await booksController.refresh();
      expect(booksController.isOffline, isTrue);
      expect(booksController.error, isNull);
      expect(booksController.items, hasLength(1));
      expect(booksController.items.single.title, 'A Wizard of Earthsea');
      expect(booksController.items.single.progress, 0.5);
      expect(
        booksController.items.single.offlineState?.status,
        BookOfflineStatus.saved,
      );

      // Sync reading position back when connection returns.
      final report = await controller.syncPendingPositions();
      expect(report.pushedCount, 1);
      expect(syncedToServer, 1);
      expect(controller.pendingSyncCount, 0);

      // Remove the saved book frees space cleanly.
      await controller.removeBook(book.key);
      expect(controller.savedCount, 0);
      expect(controller.totalBytes, 0);
      expect(await controller.readManifest(book.path), isNull);
    },
  );
}
