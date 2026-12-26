import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:quark/models/book.dart';
import 'package:quark/models/book_manifest.dart';
import 'package:quark/models/book_offline_record.dart';
import 'package:quark/models/comic_manifest.dart';
import 'package:quark/models/local_reading_place.dart';
import 'package:quark/models/reading_state.dart';
import 'package:quark/services/book_offline_store.dart';
import 'package:quark/utils/book_offline_config.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart'
    show QuarkDocument, QuarkDocumentImage;

/// Byte stream returned by [FetchPdfStreamFn] for streaming PDF downloads.
class BookOfflineByteStream {
  /// Creates a byte stream with optional [totalBytes] and [resumed] flag.
  const BookOfflineByteStream({
    required this.stream,
    this.totalBytes = 0,
    this.resumed = false,
  });

  /// Chunks of PDF bytes.
  final Stream<List<int>> stream;

  /// Total size of the complete PDF in bytes, or 0 when unknown.
  final int totalBytes;

  /// Whether the server honored the requested byte offset (`206 Partial
  /// Content`) so the caller should append to existing staging bytes.
  final bool resumed;
}

/// Fetches raw JSON bytes of `GET /api/v1/books/manifest`.
typedef FetchBookManifestBytesFn =
    Future<Uint8List> Function(String path, {String? serial});

/// Fetches raw NDJSON bytes of `GET /api/v1/books/chapter`.
typedef FetchBookChapterBytesFn =
    Future<Uint8List> Function(String path, int index, {String? serial});

/// Fetches raw image bytes of `GET /api/v1/books/part`.
typedef FetchBookPartBytesFn =
    Future<Uint8List> Function(String path, String part, {String? serial});

/// Opens a byte stream for `GET /api/v1/files/download` (PDF), starting at
/// [offset] bytes when resuming a partial download.
typedef FetchPdfStreamFn =
    Future<BookOfflineByteStream> Function(
      String path, {
      String? serial,
      int offset,
    });

/// Fetches raw JSON bytes of `GET /api/v1/books/comic`.
typedef FetchComicManifestBytesFn =
    Future<Uint8List> Function(String path, {String? serial});

/// Fetches raw image bytes of `GET /api/v1/books/comic/page`.
typedef FetchComicPageBytesFn =
    Future<Uint8List> Function(
      String path,
      int index, {
      String? serial,
      int maxBytes,
    });

/// Fetches cover thumbnail bytes for [book], or null when unavailable.
typedef FetchBookCoverBytesFn = Future<Uint8List?> Function(Book book);

/// Fetches the server's current reading state for a book before offline read.
typedef FetchInitialReadingStateFn =
    Future<ReadingState?> Function(String path, {String? serial});

/// Persists an initial local reading place when a book is downloaded.
typedef SeedLocalReadingPlaceFn =
    Future<void> Function(
      String path,
      LocalReadingPlace place, {
      String? serial,
    });

/// Reads available free bytes on the target storage volume, or null if
/// unavailable on the current platform.
typedef AvailableDiskBytesFn = Future<int?> Function();

/// Progress callback invoked while a book is downloading.
typedef BookOfflineProgressCallback = void Function(BookOfflineProgress p);

/// Pure-Dart resumable downloader for keeping books on this device (#4920).
///
/// Supports reflowable books (manifest + NDJSON chapters + unique image parts),
/// PDFs (streamed `book.pdf` with optional byte-range resume), and comics
/// (manifest + page images). Concurrency is bounded to
/// [maxConcurrentParts] (default 2) so the home server's decode semaphore
/// stays responsive.
///
/// Interrupted downloads keep their completed files inside `<bookId>.staging/`
/// so calling [download] again resumes without re-fetching completed units.
/// Low-disk errors (`BookOfflineLowDiskException`), server refusals
/// (`BookRefusal`), and user cancellations immediately delete `.staging/` and
/// leave every previously saved book untouched.
class BookOfflineDownloadManager {
  /// Creates a download manager with injected [storage] and fetch functions.
  BookOfflineDownloadManager({
    required this.storage,
    required this.fetchManifestBytes,
    required this.fetchChapterBytes,
    required this.fetchPartBytes,
    required this.fetchPdfStream,
    required this.fetchComicManifestBytes,
    required this.fetchComicPageBytes,
    this.fetchCoverBytes,
    this.fetchReadingState,
    this.seedLocalPlace,
    this.availableDiskBytes,
    this.storageLimitBytes = BookOfflineConfig.defaultStorageLimitBytes,
    this.minFreeDiskHeadroomBytes = BookOfflineConfig.minFreeDiskHeadroomBytes,
    this.maxConcurrentParts = BookOfflineConfig.maxConcurrentParts,
    this.now = DateTime.now,
  });

  /// Underlying offline book storage (IO on native, fake in unit tests).
  final BookOfflineStorage storage;

  /// Fetches reflowable `manifest.json` bytes.
  final FetchBookManifestBytesFn fetchManifestBytes;

  /// Fetches one reflowable chapter's NDJSON bytes.
  final FetchBookChapterBytesFn fetchChapterBytes;

  /// Fetches one reflowable picture part's bytes.
  final FetchBookPartBytesFn fetchPartBytes;

  /// Opens a stream for a PDF download.
  final FetchPdfStreamFn fetchPdfStream;

  /// Fetches `comic_manifest.json` bytes.
  final FetchComicManifestBytesFn fetchComicManifestBytes;

  /// Fetches one comic page's bytes.
  final FetchComicPageBytesFn fetchComicPageBytes;

  /// Optional cover thumbnail fetcher.
  final FetchBookCoverBytesFn? fetchCoverBytes;

  /// Optional reading-state fetcher to bring along existing progress.
  final FetchInitialReadingStateFn? fetchReadingState;

  /// Optional local reading-place writer for [fetchReadingState].
  final SeedLocalReadingPlaceFn? seedLocalPlace;

  /// Optional free-disk-space probe for pre-flight headroom checks.
  final AvailableDiskBytesFn? availableDiskBytes;

  /// Soft cap in bytes; null or <= 0 means no limit.
  int? storageLimitBytes;

  /// Minimum free space that must remain after downloading a book.
  final int minFreeDiskHeadroomBytes;

  /// Maximum parallel chapter/part/page fetches.
  final int maxConcurrentParts;

  /// Clock for [BookOfflineRecord.downloadedAt].
  final DateTime Function() now;

  final Map<String, _CancelToken> _activeTokens = {};
  final Set<String> _removedKeys = {};

  /// Whether [bookKey] currently has a download in progress.
  bool isDownloading(String bookKey) => _activeTokens.containsKey(bookKey);

  /// Cancels an active download for [bookKey]. The running [download] cleans
  /// its staging directory and throws [BookOfflineCanceledException].
  void cancel(String bookKey) {
    _activeTokens[bookKey]?.cancel();
  }

  /// Cancels any active download for [bookKey] and deletes both committed and
  /// staged files for it under [scope].
  Future<void> remove({required String scope, required String bookKey}) async {
    _removedKeys.add(bookKey);
    _activeTokens[bookKey]?.cancel();
    await storage.removeBook(scope, bookKey);
  }

  /// Downloads [book] under [scope] and commits it atomically.
  ///
  /// Throws:
  /// - [BookOfflineUnsupportedException] for audiobooks in v1.
  /// - [BookOfflineLimitExceededException] when saving would exceed
  ///   [storageLimitBytes].
  /// - [BookOfflineLowDiskException] when free space is below
  ///   [minFreeDiskHeadroomBytes] or storage raises disk full (`ENOSPC`).
  /// - [BookRefusal] when the Quark refuses the book as unreadable.
  /// - [BookOfflineCanceledException] if canceled or removed mid-download.
  Future<BookOfflineRecord> download({
    required String scope,
    required Book book,
    BookOfflineProgressCallback? onProgress,
  }) async {
    if (book.isAudiobook || book.isFolder) {
      throw BookOfflineUnsupportedException(book.format);
    }

    final bookKey = book.key;
    if (_activeTokens.containsKey(bookKey)) {
      throw StateError('Download already in progress for $bookKey');
    }

    await _checkCapacity(scope, book);

    _removedKeys.remove(bookKey);
    final token = _CancelToken();
    _activeTokens[bookKey] = token;

    try {
      final kind = BookOfflineBundleKind.forBook(book);
      var bytesWritten = 0;

      // Best-effort seed of cover and reading state so offline opens look and
      // resume cleanly. Failures here never block saving the book itself.
      final hasCover = await _stageCover(scope, book, token);
      await _seedReadingPlace(book, token);
      token.throwIfCanceled();

      switch (kind) {
        case BookOfflineBundleKind.reflowable:
          bytesWritten = await _downloadReflowable(
            scope: scope,
            book: book,
            token: token,
            onProgress: onProgress,
          );
        case BookOfflineBundleKind.pdf:
          bytesWritten = await _downloadPdf(
            scope: scope,
            book: book,
            token: token,
            onProgress: onProgress,
          );
        case BookOfflineBundleKind.comic:
          bytesWritten = await _downloadComic(
            scope: scope,
            book: book,
            token: token,
            onProgress: onProgress,
          );
      }

      token.throwIfCanceled();
      if (_removedKeys.contains(bookKey)) {
        throw const BookOfflineCanceledException();
      }

      final prelimRecord = BookOfflineRecord.fromBook(
        book,
        bundleBytes: bytesWritten,
        downloadedAt: now().toUtc(),
        bundleKind: kind,
        hasCover: hasCover || book.hasCover,
      );
      final committedBytes = await storage.commitStaging(scope, prelimRecord);
      final committed = BookOfflineRecord.fromBook(
        book,
        bundleBytes: committedBytes,
        downloadedAt: prelimRecord.downloadedAt,
        bundleKind: kind,
        hasCover: hasCover || book.hasCover,
      );
      onProgress?.call(
        BookOfflineProgress(
          completedUnits: 1,
          totalUnits: 1,
          bytesDownloaded: committedBytes,
          totalBytes: committedBytes,
        ),
      );
      return committed;
    } on BookOfflineCanceledException {
      await _safeClearStaging(scope, bookKey);
      rethrow;
    } on BookOfflineLowDiskException {
      await _safeClearStaging(scope, bookKey);
      throw BookOfflineLowDiskException(bookTitle: book.displayTitle);
    } on BookRefusal {
      await _safeClearStaging(scope, bookKey);
      rethrow;
    } finally {
      if (identical(_activeTokens[bookKey], token)) {
        _activeTokens.remove(bookKey);
      }
      _removedKeys.remove(bookKey);
    }
  }

  Future<void> _checkCapacity(String scope, Book book) async {
    final estimated = book.size > 0 ? book.size : 0;
    final limit = storageLimitBytes;
    if (limit != null && limit > 0) {
      final existing = await storage.listBooks(scope);
      var used = 0;
      for (final item in existing) {
        if (item.bookKey == book.key) continue;
        used += item.bundleBytes;
      }
      if (used + estimated > limit) {
        throw BookOfflineLimitExceededException(limitBytes: limit);
      }
    }

    final probe = availableDiskBytes;
    if (probe != null) {
      final free = await probe();
      if (free != null && free - estimated < minFreeDiskHeadroomBytes) {
        throw BookOfflineLowDiskException(bookTitle: book.displayTitle);
      }
    }
  }

  Future<bool> _stageCover(String scope, Book book, _CancelToken token) async {
    final fetcher = fetchCoverBytes;
    if (fetcher == null || !book.hasCover) return false;
    token.throwIfCanceled();
    if (await storage.hasStagingFile(scope, book.key, 'cover.jpg')) {
      return true;
    }
    try {
      final bytes = await fetcher(book);
      token.throwIfCanceled();
      if (bytes != null && bytes.isNotEmpty) {
        await storage.writeStagingBytes(scope, book.key, 'cover.jpg', bytes);
        return true;
      }
    } on BookOfflineLowDiskException {
      rethrow;
    } on BookOfflineCanceledException {
      rethrow;
    } catch (_) {
      // Cover fetch is best-effort; fallback placeholder still works offline.
    }
    return false;
  }

  Future<void> _seedReadingPlace(Book book, _CancelToken token) async {
    final fetchState = fetchReadingState;
    final seedLocal = seedLocalPlace;
    if (fetchState == null || seedLocal == null) return;
    token.throwIfCanceled();
    try {
      final serial = book.deviceSerial.isEmpty ? null : book.deviceSerial;
      final state = await fetchState(book.path, serial: serial);
      if (state == null || state.locator.isEmpty) return;
      await seedLocal(
        book.path,
        LocalReadingPlace(
          locator: state.locator,
          progress: state.progress,
          updatedAt: state.updatedAt ?? now().toUtc(),
          deviceName: state.deviceName,
          pendingSync: false,
        ),
        serial: serial,
      );
    } catch (_) {
      // Never block download on reading-state lookup.
    }
  }

  Future<int> _downloadReflowable({
    required String scope,
    required Book book,
    required _CancelToken token,
    BookOfflineProgressCallback? onProgress,
  }) async {
    final serial = book.deviceSerial.isEmpty ? null : book.deviceSerial;
    final bookKey = book.key;
    var totalBytes = 0;

    // 1. Manifest (reuse staged manifest when resuming).
    var manifestBytes = await storage.readStagingBytes(
      scope,
      bookKey,
      'manifest.json',
    );
    if (manifestBytes == null) {
      token.throwIfCanceled();
      manifestBytes = await fetchManifestBytes(book.path, serial: serial);
      token.throwIfCanceled();
      await storage.writeStagingBytes(
        scope,
        bookKey,
        'manifest.json',
        manifestBytes,
      );
    }
    totalBytes += manifestBytes.length;

    final decoded = jsonDecode(utf8.decode(manifestBytes));
    final manifestJson = decoded is Map<String, dynamic>
        ? decoded
        : const <String, dynamic>{};
    final manifest = BookManifest.fromJson(manifestJson);
    if (manifest.unreadable case final code?) {
      throw BookRefusal(code, 'book cannot be saved offline');
    }

    final chapterCount = manifest.chapterCount;
    var completedChapters = 0;
    final partIds = <String>{};
    final coverPart = manifestJson['coverPart'];
    if (coverPart is String && coverPart.trim().isNotEmpty) {
      partIds.add(coverPart.trim());
    }

    void report(int done, int total) {
      onProgress?.call(
        BookOfflineProgress(
          completedUnits: done,
          totalUnits: total,
          bytesDownloaded: totalBytes,
          totalBytes: book.size,
        ),
      );
    }

    // Reserve unit 1 for manifest so progress moves right away.
    report(1, chapterCount + 1);

    // 2. Chapters (bounded concurrency, resumable per chapter file).
    await _runBounded(
      items: [for (var i = 0; i < chapterCount; i++) i],
      concurrency: maxConcurrentParts,
      token: token,
      worker: (chapterIndex) async {
        final relPath = 'chapters/$chapterIndex.ndjson';
        var chapterBytes = await storage.readStagingBytes(
          scope,
          bookKey,
          relPath,
        );
        if (chapterBytes == null) {
          token.throwIfCanceled();
          chapterBytes = await fetchChapterBytes(
            book.path,
            chapterIndex,
            serial: serial,
          );
          token.throwIfCanceled();
          await storage.writeStagingBytes(
            scope,
            bookKey,
            relPath,
            chapterBytes,
          );
        }
        totalBytes += chapterBytes.length;
        for (final part in _extractImageParts(chapterBytes)) {
          partIds.add(part);
        }
        completedChapters++;
        report(1 + completedChapters, 1 + chapterCount + partIds.length);
      },
    );

    // 3. Referenced raster pictures (bounded concurrency, resumable per part).
    final partsList = partIds.toList(growable: false);
    var completedParts = 0;
    final totalUnits = 1 + chapterCount + partsList.length;
    await _runBounded(
      items: partsList,
      concurrency: maxConcurrentParts,
      token: token,
      worker: (part) async {
        final relPath = bookOfflinePartPath(part);
        final existingLen = await storage.stagingFileLength(
          scope,
          bookKey,
          relPath,
        );
        if (existingLen != null) {
          totalBytes += existingLen;
        } else {
          token.throwIfCanceled();
          final bytes = await fetchPartBytes(book.path, part, serial: serial);
          token.throwIfCanceled();
          await storage.writeStagingBytes(scope, bookKey, relPath, bytes);
          totalBytes += bytes.length;
        }
        completedParts++;
        report(1 + chapterCount + completedParts, totalUnits);
      },
    );

    return totalBytes;
  }

  Future<int> _downloadPdf({
    required String scope,
    required Book book,
    required _CancelToken token,
    BookOfflineProgressCallback? onProgress,
  }) async {
    final serial = book.deviceSerial.isEmpty ? null : book.deviceSerial;
    final bookKey = book.key;
    final existingLength =
        await storage.stagingFileLength(scope, bookKey, 'book.pdf') ?? 0;

    if (book.size > 0 && existingLength == book.size) {
      onProgress?.call(
        BookOfflineProgress(
          completedUnits: book.size,
          totalUnits: book.size,
          bytesDownloaded: book.size,
          totalBytes: book.size,
        ),
      );
      return existingLength;
    }

    token.throwIfCanceled();
    final response = await fetchPdfStream(
      book.path,
      serial: serial,
      offset: existingLength,
    );
    final total = response.totalBytes > 0 ? response.totalBytes : book.size;
    final written = await storage.writeStagingStream(
      scope,
      bookKey,
      'book.pdf',
      response.stream,
      append: response.resumed && existingLength > 0,
      isCanceled: () => token.isCanceled,
      onProgress: (bytes) {
        onProgress?.call(
          BookOfflineProgress(
            completedUnits: bytes,
            totalUnits: total,
            bytesDownloaded: bytes,
            totalBytes: total,
          ),
        );
      },
    );
    return written;
  }

  Future<int> _downloadComic({
    required String scope,
    required Book book,
    required _CancelToken token,
    BookOfflineProgressCallback? onProgress,
  }) async {
    final serial = book.deviceSerial.isEmpty ? null : book.deviceSerial;
    final bookKey = book.key;
    var totalBytes = 0;

    var manifestBytes = await storage.readStagingBytes(
      scope,
      bookKey,
      'comic_manifest.json',
    );
    if (manifestBytes == null) {
      token.throwIfCanceled();
      manifestBytes = await fetchComicManifestBytes(book.path, serial: serial);
      token.throwIfCanceled();
      await storage.writeStagingBytes(
        scope,
        bookKey,
        'comic_manifest.json',
        manifestBytes,
      );
    }
    totalBytes += manifestBytes.length;

    final decoded = jsonDecode(utf8.decode(manifestBytes));
    final manifest = ComicManifest.fromJson(
      decoded is Map<String, dynamic> ? decoded : const {},
    );
    final pageCount = manifest.pageCount;
    var completedPages = 0;
    final totalUnits = 1 + pageCount;
    onProgress?.call(
      BookOfflineProgress(
        completedUnits: 1,
        totalUnits: totalUnits,
        bytesDownloaded: totalBytes,
        totalBytes: book.size,
      ),
    );

    await _runBounded(
      items: [for (var i = 0; i < pageCount; i++) i],
      concurrency: maxConcurrentParts,
      token: token,
      worker: (pageIndex) async {
        final relPath = 'pages/$pageIndex.bin';
        final existingLen = await storage.stagingFileLength(
          scope,
          bookKey,
          relPath,
        );
        if (existingLen != null) {
          totalBytes += existingLen;
        } else {
          token.throwIfCanceled();
          final pageBytes = await fetchComicPageBytes(
            book.path,
            pageIndex,
            serial: serial,
            maxBytes: manifest.maxPageBytes,
          );
          token.throwIfCanceled();
          await storage.writeStagingBytes(scope, bookKey, relPath, pageBytes);
          totalBytes += pageBytes.length;
        }
        completedPages++;
        onProgress?.call(
          BookOfflineProgress(
            completedUnits: 1 + completedPages,
            totalUnits: totalUnits,
            bytesDownloaded: totalBytes,
            totalBytes: book.size,
          ),
        );
      },
    );

    return totalBytes;
  }

  static Iterable<String> _extractImageParts(Uint8List chapterBytes) sync* {
    try {
      final doc = QuarkDocument.parse(
        utf8.decode(chapterBytes, allowMalformed: true),
      );
      for (final block in doc.blocks) {
        if (block is QuarkDocumentImage && !block.external) {
          final part = block.part?.trim();
          if (part != null && part.isNotEmpty) {
            yield part;
          }
        }
      }
    } catch (_) {
      // Malformed chapter lines still leave the chapter stored as received.
    }
  }

  Future<void> _runBounded<T>({
    required List<T> items,
    required int concurrency,
    required _CancelToken token,
    required Future<void> Function(T item) worker,
  }) async {
    if (items.isEmpty) return;
    final limit = concurrency < 1 ? 1 : concurrency;
    var nextIndex = 0;
    Object? firstError;
    StackTrace? firstStack;

    Future<void> runWorker() async {
      while (true) {
        if (firstError != null || token.isCanceled) return;
        final i = nextIndex++;
        if (i >= items.length) return;
        try {
          await worker(items[i]);
        } catch (e, st) {
          firstError ??= e;
          firstStack ??= st;
          return;
        }
      }
    }

    final workerCount = limit < items.length ? limit : items.length;
    await Future.wait([for (var i = 0; i < workerCount; i++) runWorker()]);
    if (firstError != null) {
      Error.throwWithStackTrace(firstError!, firstStack!);
    }
    token.throwIfCanceled();
  }

  Future<void> _safeClearStaging(String scope, String bookKey) async {
    try {
      await storage.clearStaging(scope, bookKey);
    } catch (_) {}
  }
}

class _CancelToken {
  bool _canceled = false;

  bool get isCanceled => _canceled;

  void cancel() {
    _canceled = true;
  }

  void throwIfCanceled() {
    if (_canceled) throw const BookOfflineCanceledException();
  }
}
