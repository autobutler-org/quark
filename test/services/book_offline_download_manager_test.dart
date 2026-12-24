import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/models/book.dart';
import 'package:quark/models/book_manifest.dart';
import 'package:quark/models/book_offline_record.dart';
import 'package:quark/models/local_reading_place.dart';
import 'package:quark/models/reading_state.dart';
import 'package:quark/services/book_offline_download_manager.dart';
import 'package:quark/services/book_offline_store.dart';
import 'package:quark/utils/error_text.dart';

class _FakeBookOfflineStorage implements BookOfflineStorage {
  final Map<String, Map<String, BookOfflineRecord>> records = {};
  final Map<String, Map<String, Map<String, Uint8List>>> committed = {};
  final Map<String, Map<String, Map<String, Uint8List>>> staging = {};

  /// Optional trigger to simulate OS `ENOSPC` when writing a matching path.
  String? failLowDiskOnPath;

  @override
  bool get isSupported => true;

  @override
  Future<List<BookOfflineRecord>> listBooks(String scope) async =>
      List.unmodifiable((records[scope] ?? const {}).values);

  @override
  Future<BookOfflineRecord?> getBook(String scope, String bookKey) async =>
      records[scope]?[bookKey];

  @override
  Future<bool> hasStagingFile(
    String scope,
    String bookKey,
    String relativePath,
  ) async => staging[scope]?[bookKey]?.containsKey(relativePath) ?? false;

  @override
  Future<int?> stagingFileLength(
    String scope,
    String bookKey,
    String relativePath,
  ) async => staging[scope]?[bookKey]?[relativePath]?.length;

  @override
  Future<Uint8List?> readStagingBytes(
    String scope,
    String bookKey,
    String relativePath,
  ) async => staging[scope]?[bookKey]?[relativePath];

  @override
  Future<void> writeStagingBytes(
    String scope,
    String bookKey,
    String relativePath,
    Uint8List bytes,
  ) async {
    if (failLowDiskOnPath != null &&
        relativePath.contains(failLowDiskOnPath!)) {
      throw const BookOfflineLowDiskException();
    }
    staging
        .putIfAbsent(scope, () => {})
        .putIfAbsent(bookKey, () => {})[relativePath] = Uint8List.fromList(
      bytes,
    );
  }

  @override
  Future<int> writeStagingStream(
    String scope,
    String bookKey,
    String relativePath,
    Stream<List<int>> stream, {
    bool append = false,
    void Function(int bytesWritten)? onProgress,
    bool Function()? isCanceled,
  }) async {
    final existing = append
        ? (staging[scope]?[bookKey]?[relativePath] ?? Uint8List(0))
        : Uint8List(0);
    final builder = BytesBuilder(copy: false)..add(existing);
    await for (final chunk in stream) {
      if (isCanceled?.call() == true) {
        throw const BookOfflineCanceledException();
      }
      if (failLowDiskOnPath != null &&
          relativePath.contains(failLowDiskOnPath!)) {
        throw const BookOfflineLowDiskException();
      }
      builder.add(chunk);
      staging
          .putIfAbsent(scope, () => {})
          .putIfAbsent(bookKey, () => {})[relativePath] = Uint8List.fromList(
        builder.toBytes(),
      );
      onProgress?.call(builder.length);
    }
    final all = builder.takeBytes();
    staging
            .putIfAbsent(scope, () => {})
            .putIfAbsent(bookKey, () => {})[relativePath] =
        all;
    return all.length;
  }

  @override
  Future<void> clearStaging(String scope, String bookKey) async {
    staging[scope]?.remove(bookKey);
  }

  @override
  Future<int> commitStaging(String scope, BookOfflineRecord record) async {
    final files = staging[scope]?.remove(record.bookKey);
    if (files == null) {
      throw StateError('No staging files for ${record.bookKey}');
    }
    var total = 0;
    for (final bytes in files.values) {
      total += bytes.length;
    }
    committed.putIfAbsent(scope, () => {})[record.bookKey] = files;
    records.putIfAbsent(scope, () => {})[record.bookKey] = BookOfflineRecord(
      bookKey: record.bookKey,
      deviceSerial: record.deviceSerial,
      deviceName: record.deviceName,
      path: record.path,
      fileName: record.fileName,
      title: record.title,
      authors: record.authors,
      series: record.series,
      seriesIndex: record.seriesIndex,
      size: record.size,
      mtime: record.mtime,
      format: record.format,
      hasCover: record.hasCover,
      coverVersion: record.coverVersion,
      bundleKind: record.bundleKind,
      bundleBytes: total,
      downloadedAt: record.downloadedAt,
    );
    return total;
  }

  @override
  Future<Uint8List?> readBundleBytes(
    String scope,
    String bookKey,
    String relativePath,
  ) async => committed[scope]?[bookKey]?[relativePath];

  @override
  Future<String?> resolveBundleFilePath(
    String scope,
    String bookKey,
    String relativePath,
  ) async => committed[scope]?[bookKey]?.containsKey(relativePath) == true
      ? '/fake/$scope/$bookKey/$relativePath'
      : null;

  @override
  Future<void> removeBook(String scope, String bookKey) async {
    records[scope]?.remove(bookKey);
    committed[scope]?.remove(bookKey);
    staging[scope]?.remove(bookKey);
  }

  @override
  Future<void> removeAll(String scope) async {
    records.remove(scope);
    committed.remove(scope);
    staging.remove(scope);
  }

  @override
  Future<void> forget({required String host, String? account}) async {
    final prefix = account != null ? '$host\u0000$account' : '$host\u0000';
    records.removeWhere((k, _) => k == prefix || k.startsWith(prefix));
    committed.removeWhere((k, _) => k == prefix || k.startsWith(prefix));
    staging.removeWhere((k, _) => k == prefix || k.startsWith(prefix));
  }
}

Uint8List _manifestJson({
  required String title,
  required int chapters,
  String? unreadableCode,
  String? coverPart,
}) => Uint8List.fromList(
  utf8.encode(
    jsonEncode({
      'metadata': {
        'title': title,
        'authors': ['Jane Austen'],
      },
      'spine': [
        for (var i = 0; i < chapters; i++) {'index': i, 'size': 100},
      ],
      'contents': const [],
      'coverPart': ?coverPart,
      if (unreadableCode != null) 'unreadable': {'code': unreadableCode},
    }),
  ),
);

Uint8List _chapterNdjson(String text, {List<String> imageParts = const []}) {
  final lines = <String>[
    jsonEncode({'type': 'meta', 'version': 1, 'format': 'epub'}),
    jsonEncode({
      'type': 'paragraph',
      'runs': [
        {'text': text},
      ],
    }),
    for (final part in imageParts)
      jsonEncode({'type': 'image', 'part': part, 'alt': 'Illustration'}),
    jsonEncode({
      'type': 'end',
      'truncated': false,
      'words': 3,
      'characters': text.length,
      'paragraphs': 1,
    }),
  ];
  return Uint8List.fromList(utf8.encode('${lines.join('\n')}\n'));
}

void main() {
  const scope = 'https://quark.local\u0000alice';
  const epub = Book(
    path: 'Books/pride.epub',
    fileName: 'pride.epub',
    title: 'Pride and Prejudice',
    authors: ['Jane Austen'],
    format: 'epub',
    size: 2048,
    hasCover: true,
  );
  const pdf = Book(
    path: 'Books/manual.pdf',
    fileName: 'manual.pdf',
    title: 'Field Manual',
    format: 'pdf',
    size: 12,
  );
  const comic = Book(
    path: 'Books/issue1.cbz',
    fileName: 'issue1.cbz',
    title: 'Issue 1',
    format: 'cbz',
    size: 4096,
  );

  group('BookOfflineDownloadManager', () {
    test(
      'downloads reflowable book with bounded concurrency, deduplicated parts, cover, and reading state',
      () async {
        final storage = _FakeBookOfflineStorage();
        var activeFetches = 0;
        var peakConcurrency = 0;
        final fetchedParts = <String>[];
        LocalReadingPlace? seeded;

        final manager = BookOfflineDownloadManager(
          storage: storage,
          maxConcurrentParts: 2,
          now: () => DateTime.utc(2026, 6, 1, 12, 0),
          fetchManifestBytes: (_, {serial}) async => _manifestJson(
            title: 'Pride and Prejudice',
            chapters: 4,
            coverPart: 'images/cover.png',
          ),
          fetchChapterBytes: (_, index, {serial}) async {
            activeFetches++;
            if (activeFetches > peakConcurrency) {
              peakConcurrency = activeFetches;
            }
            await Future<void>.delayed(const Duration(milliseconds: 5));
            activeFetches--;
            return _chapterNdjson(
              'Chapter $index body',
              imageParts: index.isEven ? ['images/shared.png'] : const [],
            );
          },
          fetchPartBytes: (_, part, {serial}) async {
            fetchedParts.add(part);
            return Uint8List.fromList([1, 2, 3, 4]);
          },
          fetchPdfStream: (_, {serial, offset = 0}) =>
              throw UnimplementedError(),
          fetchComicManifestBytes: (_, {serial}) => throw UnimplementedError(),
          fetchComicPageBytes: (_, _, {serial, maxBytes = 0}) =>
              throw UnimplementedError(),
          fetchCoverBytes: (_) async => Uint8List.fromList([9, 8, 7]),
          fetchReadingState: (_, {serial}) async => ReadingState(
            locator: '{"chapter":1,"block":0,"offset":0}',
            progress: 0.25,
            deviceName: 'Tablet',
            updatedAt: DateTime.utc(2026, 6, 1, 10, 0),
          ),
          seedLocalPlace: (_, place, {serial}) async => seeded = place,
        );

        final progressEvents = <BookOfflineProgress>[];
        final record = await manager.download(
          scope: scope,
          book: epub,
          onProgress: progressEvents.add,
        );

        expect(peakConcurrency, lessThanOrEqualTo(2));
        expect(fetchedParts, ['images/cover.png', 'images/shared.png']);
        expect(record.bundleKind, BookOfflineBundleKind.reflowable);
        expect(record.bundleBytes, greaterThan(0));
        expect(progressEvents, isNotEmpty);
        expect(progressEvents.last.fraction, 1.0);
        expect(seeded?.progress, 0.25);
        expect(seeded?.pendingSync, isFalse);

        final stored = await storage.getBook(scope, epub.key);
        expect(stored, isNotNull);
        expect(
          await storage.readBundleBytes(scope, epub.key, 'manifest.json'),
          isNotNull,
        );
        expect(
          await storage.readBundleBytes(scope, epub.key, 'chapters/3.ndjson'),
          isNotNull,
        );
        expect(
          await storage.readBundleBytes(
            scope,
            epub.key,
            bookOfflinePartPath('images/shared.png'),
          ),
          Uint8List.fromList([1, 2, 3, 4]),
        );
        expect(
          await storage.readBundleBytes(scope, epub.key, 'cover.jpg'),
          Uint8List.fromList([9, 8, 7]),
        );
      },
    );

    test(
      'resumes interrupted reflowable download without re-fetching completed chapters',
      () async {
        final storage = _FakeBookOfflineStorage();
        var manifestCalls = 0;
        final chapterCalls = <int>[];
        var shouldFailChapter2 = true;

        final manager = BookOfflineDownloadManager(
          storage: storage,
          maxConcurrentParts: 1,
          fetchManifestBytes: (_, {serial}) async {
            manifestCalls++;
            return _manifestJson(title: 'Pride', chapters: 3);
          },
          fetchChapterBytes: (_, index, {serial}) async {
            chapterCalls.add(index);
            if (index == 2 && shouldFailChapter2) {
              throw Exception('connection reset');
            }
            return _chapterNdjson('Chapter $index');
          },
          fetchPartBytes: (_, _, {serial}) async => Uint8List(0),
          fetchPdfStream: (_, {serial, offset = 0}) =>
              throw UnimplementedError(),
          fetchComicManifestBytes: (_, {serial}) => throw UnimplementedError(),
          fetchComicPageBytes: (_, _, {serial, maxBytes = 0}) =>
              throw UnimplementedError(),
        );

        // First attempt drops at chapter 2; staging is preserved for resume.
        await expectLater(
          manager.download(scope: scope, book: epub),
          throwsA(isA<Exception>()),
        );
        expect(await storage.getBook(scope, epub.key), isNull);
        expect(
          await storage.hasStagingFile(scope, epub.key, 'chapters/0.ndjson'),
          isTrue,
        );
        expect(
          await storage.hasStagingFile(scope, epub.key, 'chapters/1.ndjson'),
          isTrue,
        );

        // Resume succeeds and only fetches chapter 2.
        shouldFailChapter2 = false;
        chapterCalls.clear();
        final record = await manager.download(scope: scope, book: epub);

        expect(manifestCalls, 1);
        expect(chapterCalls, [2]);
        expect(record.bookKey, epub.key);
        expect(await storage.getBook(scope, epub.key), isNotNull);
      },
    );

    test('resumes interrupted PDF download using byte offset', () async {
      final storage = _FakeBookOfflineStorage();
      final offsets = <int>[];
      var attempt = 0;

      final manager = BookOfflineDownloadManager(
        storage: storage,
        fetchManifestBytes: (_, {serial}) => throw UnimplementedError(),
        fetchChapterBytes: (_, _, {serial}) => throw UnimplementedError(),
        fetchPartBytes: (_, _, {serial}) => throw UnimplementedError(),
        fetchComicManifestBytes: (_, {serial}) => throw UnimplementedError(),
        fetchComicPageBytes: (_, _, {serial, maxBytes = 0}) =>
            throw UnimplementedError(),
        fetchPdfStream: (_, {serial, offset = 0}) async {
          offsets.add(offset);
          attempt++;
          if (attempt == 1) {
            return BookOfflineByteStream(
              totalBytes: 12,
              stream: () async* {
                yield utf8.encode('HELLO ');
                throw Exception('socket closed');
              }(),
            );
          }
          return BookOfflineByteStream(
            totalBytes: 12,
            resumed: true,
            stream: Stream.value(utf8.encode('WORLD!')),
          );
        },
      );

      await expectLater(
        manager.download(scope: scope, book: pdf),
        throwsA(isA<Exception>()),
      );
      expect(await storage.stagingFileLength(scope, pdf.key, 'book.pdf'), 6);

      final record = await manager.download(scope: scope, book: pdf);
      expect(offsets, [0, 6]);
      expect(record.bundleBytes, 12);
      final pdfBytes = await storage.readBundleBytes(
        scope,
        pdf.key,
        'book.pdf',
      );
      expect(utf8.decode(pdfBytes!), 'HELLO WORLD!');
    });

    test(
      'downloads comic manifest and pages and resumes after interruption',
      () async {
        final storage = _FakeBookOfflineStorage();
        final fetchedPages = <int>[];
        var failPage1 = true;

        final manager = BookOfflineDownloadManager(
          storage: storage,
          maxConcurrentParts: 1,
          fetchManifestBytes: (_, {serial}) => throw UnimplementedError(),
          fetchChapterBytes: (_, _, {serial}) => throw UnimplementedError(),
          fetchPartBytes: (_, _, {serial}) => throw UnimplementedError(),
          fetchPdfStream: (_, {serial, offset = 0}) =>
              throw UnimplementedError(),
          fetchComicManifestBytes: (_, {serial}) async => Uint8List.fromList(
            utf8.encode(
              jsonEncode({
                'metadata': {'title': 'Issue 1'},
                'pages': [
                  {
                    'index': 0,
                    'name': '01.jpg',
                    'mediaType': 'image/jpeg',
                    'size': 4,
                  },
                  {
                    'index': 1,
                    'name': '02.jpg',
                    'mediaType': 'image/jpeg',
                    'size': 4,
                  },
                ],
              }),
            ),
          ),
          fetchComicPageBytes: (_, index, {serial, maxBytes = 0}) async {
            fetchedPages.add(index);
            if (index == 1 && failPage1) {
              throw Exception('network drop');
            }
            return Uint8List.fromList([index, 1, 2, 3]);
          },
        );

        await expectLater(
          manager.download(scope: scope, book: comic),
          throwsA(isA<Exception>()),
        );
        failPage1 = false;
        fetchedPages.clear();

        final record = await manager.download(scope: scope, book: comic);
        expect(fetchedPages, [1]);
        expect(record.bundleKind, BookOfflineBundleKind.comic);
        expect(
          await storage.readBundleBytes(scope, comic.key, 'pages/0.bin'),
          Uint8List.fromList([0, 1, 2, 3]),
        );
      },
    );

    test(
      'refuses download when device free space falls below headroom without evicting existing books',
      () async {
        final storage = _FakeBookOfflineStorage();
        // Pre-populate an existing saved book.
        await storage.writeStagingBytes(
          scope,
          pdf.key,
          'book.pdf',
          Uint8List.fromList([1, 2, 3]),
        );
        await storage.commitStaging(
          scope,
          BookOfflineRecord.fromBook(
            pdf,
            bundleBytes: 3,
            downloadedAt: DateTime.utc(2026, 1, 1),
          ),
        );

        final manager = BookOfflineDownloadManager(
          storage: storage,
          minFreeDiskHeadroomBytes: 200 * 1024 * 1024,
          availableDiskBytes: () async => 150 * 1024 * 1024,
          fetchManifestBytes: (_, {serial}) => throw UnimplementedError(),
          fetchChapterBytes: (_, _, {serial}) => throw UnimplementedError(),
          fetchPartBytes: (_, _, {serial}) => throw UnimplementedError(),
          fetchPdfStream: (_, {serial, offset = 0}) =>
              throw UnimplementedError(),
          fetchComicManifestBytes: (_, {serial}) => throw UnimplementedError(),
          fetchComicPageBytes: (_, _, {serial, maxBytes = 0}) =>
              throw UnimplementedError(),
        );

        await expectLater(
          manager.download(scope: scope, book: epub),
          throwsA(
            isA<BookOfflineLowDiskException>().having(
              (e) => e.bookTitle,
              'bookTitle',
              'Pride and Prejudice',
            ),
          ),
        );
        // Existing saved book is untouched (never silently evicted).
        expect(await storage.getBook(scope, pdf.key), isNotNull);
      },
    );

    test(
      'cleans staging and preserves existing books on ENOSPC mid-download',
      () async {
        final storage = _FakeBookOfflineStorage();
        await storage.writeStagingBytes(
          scope,
          pdf.key,
          'book.pdf',
          Uint8List.fromList([1, 2, 3]),
        );
        await storage.commitStaging(
          scope,
          BookOfflineRecord.fromBook(
            pdf,
            bundleBytes: 3,
            downloadedAt: DateTime.utc(2026, 1, 1),
          ),
        );
        storage.failLowDiskOnPath = 'chapters/1.ndjson';

        final manager = BookOfflineDownloadManager(
          storage: storage,
          maxConcurrentParts: 1,
          fetchManifestBytes: (_, {serial}) async =>
              _manifestJson(title: 'Pride', chapters: 2),
          fetchChapterBytes: (_, index, {serial}) async =>
              _chapterNdjson('Chapter $index'),
          fetchPartBytes: (_, _, {serial}) async => Uint8List(0),
          fetchPdfStream: (_, {serial, offset = 0}) =>
              throw UnimplementedError(),
          fetchComicManifestBytes: (_, {serial}) => throw UnimplementedError(),
          fetchComicPageBytes: (_, _, {serial, maxBytes = 0}) =>
              throw UnimplementedError(),
        );

        await expectLater(
          manager.download(scope: scope, book: epub),
          throwsA(isA<BookOfflineLowDiskException>()),
        );
        // Partial staging cleaned so disk is freed immediately.
        expect(
          await storage.hasStagingFile(scope, epub.key, 'manifest.json'),
          isFalse,
        );
        // Existing book untouched.
        expect(await storage.getBook(scope, pdf.key), isNotNull);
      },
    );

    test(
      'refuses download when soft storage cap would be exceeded without evicting existing books',
      () async {
        final storage = _FakeBookOfflineStorage();
        await storage.writeStagingBytes(
          scope,
          pdf.key,
          'book.pdf',
          Uint8List(900),
        );
        await storage.commitStaging(
          scope,
          BookOfflineRecord.fromBook(
            pdf,
            bundleBytes: 900,
            downloadedAt: DateTime.utc(2026, 1, 1),
          ),
        );

        final manager = BookOfflineDownloadManager(
          storage: storage,
          storageLimitBytes: 1000,
          fetchManifestBytes: (_, {serial}) => throw UnimplementedError(),
          fetchChapterBytes: (_, _, {serial}) => throw UnimplementedError(),
          fetchPartBytes: (_, _, {serial}) => throw UnimplementedError(),
          fetchPdfStream: (_, {serial, offset = 0}) =>
              throw UnimplementedError(),
          fetchComicManifestBytes: (_, {serial}) => throw UnimplementedError(),
          fetchComicPageBytes: (_, _, {serial, maxBytes = 0}) =>
              throw UnimplementedError(),
        );

        await expectLater(
          manager.download(scope: scope, book: epub),
          throwsA(
            isA<BookOfflineLimitExceededException>().having(
              (e) => e.limitBytes,
              'limitBytes',
              1000,
            ),
          ),
        );
        expect(await storage.getBook(scope, pdf.key), isNotNull);
      },
    );

    test('removing a book mid-download cancels and cleans staging', () async {
      final storage = _FakeBookOfflineStorage();
      final gate = Completer<void>();

      final manager = BookOfflineDownloadManager(
        storage: storage,
        maxConcurrentParts: 1,
        fetchManifestBytes: (_, {serial}) async =>
            _manifestJson(title: 'Pride', chapters: 2),
        fetchChapterBytes: (_, index, {serial}) async {
          if (index == 1) await gate.future;
          return _chapterNdjson('Chapter $index');
        },
        fetchPartBytes: (_, _, {serial}) async => Uint8List(0),
        fetchPdfStream: (_, {serial, offset = 0}) => throw UnimplementedError(),
        fetchComicManifestBytes: (_, {serial}) => throw UnimplementedError(),
        fetchComicPageBytes: (_, _, {serial, maxBytes = 0}) =>
            throw UnimplementedError(),
      );

      final future = manager.download(scope: scope, book: epub);
      // Let chapter 0 complete and chapter 1 block on gate.
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(manager.isDownloading(epub.key), isTrue);

      await manager.remove(scope: scope, bookKey: epub.key);
      gate.complete();

      await expectLater(future, throwsA(isA<BookOfflineCanceledException>()));
      expect(await storage.getBook(scope, epub.key), isNull);
      expect(
        await storage.hasStagingFile(scope, epub.key, 'chapters/0.ndjson'),
        isFalse,
      );
    });

    test('aborts and clears staging on 422 unreadable refusal', () async {
      final storage = _FakeBookOfflineStorage();
      final manager = BookOfflineDownloadManager(
        storage: storage,
        fetchManifestBytes: (_, {serial}) async => _manifestJson(
          title: 'Locked Book',
          chapters: 0,
          unreadableCode: 'protected',
        ),
        fetchChapterBytes: (_, _, {serial}) => throw UnimplementedError(),
        fetchPartBytes: (_, _, {serial}) => throw UnimplementedError(),
        fetchPdfStream: (_, {serial, offset = 0}) => throw UnimplementedError(),
        fetchComicManifestBytes: (_, {serial}) => throw UnimplementedError(),
        fetchComicPageBytes: (_, _, {serial, maxBytes = 0}) =>
            throw UnimplementedError(),
      );

      await expectLater(
        manager.download(scope: scope, book: epub),
        throwsA(
          isA<BookRefusal>().having(
            (e) => e.code,
            'code',
            BookRefusalCode.protected,
          ),
        ),
      );
      expect(
        await storage.hasStagingFile(scope, epub.key, 'manifest.json'),
        isFalse,
      );
    });

    test(
      'rejects audiobooks in v1 with BookOfflineUnsupportedException',
      () async {
        final storage = _FakeBookOfflineStorage();
        final manager = BookOfflineDownloadManager(
          storage: storage,
          fetchManifestBytes: (_, {serial}) => throw UnimplementedError(),
          fetchChapterBytes: (_, _, {serial}) => throw UnimplementedError(),
          fetchPartBytes: (_, _, {serial}) => throw UnimplementedError(),
          fetchPdfStream: (_, {serial, offset = 0}) =>
              throw UnimplementedError(),
          fetchComicManifestBytes: (_, {serial}) => throw UnimplementedError(),
          fetchComicPageBytes: (_, _, {serial, maxBytes = 0}) =>
              throw UnimplementedError(),
        );

        const audiobook = Book(
          path: 'Books/audio.m4b',
          fileName: 'audio.m4b',
          format: 'audiobook',
        );
        await expectLater(
          manager.download(scope: scope, book: audiobook),
          throwsA(isA<BookOfflineUnsupportedException>()),
        );
      },
    );
  });
}
