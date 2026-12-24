import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart'
    show AppLifecycleState, WidgetsBinding, WidgetsBindingObserver;
import 'package:quark/controllers/connection_controller.dart';
import 'package:quark/models/book.dart';
import 'package:quark/models/book_manifest.dart';
import 'package:quark/models/book_offline_record.dart';
import 'package:quark/models/comic_manifest.dart';
import 'package:quark/models/local_reading_place.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/book_offline_download_manager.dart';
import 'package:quark/services/book_offline_fetcher.dart';
import 'package:quark/services/book_offline_store.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/services/reading_place_store.dart';
import 'package:quark/services/reading_state_service.dart';
import 'package:quark/utils/book_offline_config.dart';
import 'package:quark/utils/book_offline_sync.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';
import 'package:quark_widgets/quark_widgets.dart'
    show
        BookOfflineItemState,
        BookOfflineStatus,
        ConnectionMode,
        QuarkDocument,
        QuarkDocumentBlock;

/// Resolves the active account scope key (`host\u0000username`).
typedef BookOfflineScopeFn = String Function();

/// Lists all locally cached reading places for [scope] keyed by `Book.key`.
typedef ListLocalPlacesForScopeFn =
    Future<Map<String, LocalReadingPlace>> Function({String? scope});

/// Clears cached reading places for [host] (and only [account] when set).
typedef ClearLocalPlacesScopeFn =
    Future<void> Function({required String host, String? account});

/// App-level coordinator for books saved on this device (#4920): tracks which
/// books are saved, runs resumable downloads with progress, serves local
/// manifests/chapters/images/PDFs/comics for offline reading, enforces sign-out
/// cleanup, and syncs pending reading positions back when connection returns.
///
/// Every storage, network, and reading-place dependency is injectable so tests
/// pass pure fakes without touching disk or HTTP.
class BookOfflineController extends ChangeNotifier
    with SafeNotifier, WidgetsBindingObserver {
  /// Creates a controller with injectable storage, download, and sync hooks.
  BookOfflineController({
    BookOfflineStorage? storage,
    BookOfflineDownloadManager? downloadManager,
    BookOfflineSyncManager? syncManager,
    BookOfflineScopeFn? scope,
    ListLocalPlacesForScopeFn? listLocalPlaces,
    ClearLocalPlacesScopeFn? clearLocalPlaces,
    bool? isSupportedOverride,
    int? storageLimitBytes,
    this.syncRetryInterval = BookOfflineConfig.syncRetryInterval,
    DateTime Function()? now,
  }) : _storage = storage ?? bookOfflineStorage,
       _scope = scope ?? _defaultScope,
       _listLocalPlaces = listLocalPlaces ?? ReadingPlaceStore.listForScope,
       _clearLocalPlaces = clearLocalPlaces ?? ReadingPlaceStore.clearScope,
       _isSupportedOverride = isSupportedOverride,
       _storageLimitBytes =
           storageLimitBytes ?? BookOfflineConfig.defaultStorageLimitBytes {
    _downloader =
        downloadManager ??
        BookOfflineDownloadManager(
          storage: _storage,
          fetchManifestBytes: BookOfflineFetcher.manifestBytes,
          fetchChapterBytes: BookOfflineFetcher.chapterBytes,
          fetchPartBytes: BookOfflineFetcher.partBytes,
          fetchPdfStream: BookOfflineFetcher.pdfStream,
          fetchComicManifestBytes: BookOfflineFetcher.comicManifestBytes,
          fetchComicPageBytes: BookOfflineFetcher.comicPageBytes,
          fetchCoverBytes: BookOfflineFetcher.coverBytes,
          fetchReadingState: (path, {serial}) =>
              ReadingStateService.get(path, serial: serial),
          seedLocalPlace: (path, place, {serial}) => ReadingPlaceStore.write(
            path,
            place,
            serial: serial,
            scope: _scope(),
          ),
          storageLimitBytes: _storageLimitBytes,
          now: now ?? DateTime.now,
        );
    _sync =
        syncManager ??
        BookOfflineSyncManager(
          listPendingPlaces: ({scope}) =>
              ReadingPlaceStore.listPending(scope: scope ?? _scope()),
          pushReadingState: ReadingStateService.save,
          writeLocalPlace: ReadingPlaceStore.write,
          deleteLocalPlace: ReadingPlaceStore.delete,
          onBookRemovedOnServer: (relPath, {serial}) async {
            final key = _bookKey(relPath, serial);
            await removeBook(key);
          },
        );
  }

  /// Shared application-wide instance started from `main.dart` off the web.
  static final BookOfflineController instance = BookOfflineController();

  static String _defaultScope() => quarkAccountScope;

  static String _bookKey(String path, String? serial) {
    final cleanPath = path.trim().replaceAll(RegExp(r'^/+|/+$'), '');
    final cleanSerial = (serial ?? '').trim();
    return cleanSerial.isEmpty ? cleanPath : '${cleanSerial}_$cleanPath';
  }

  final BookOfflineStorage _storage;
  final BookOfflineScopeFn _scope;
  final ListLocalPlacesForScopeFn _listLocalPlaces;
  final ClearLocalPlacesScopeFn _clearLocalPlaces;
  final bool? _isSupportedOverride;
  late final BookOfflineDownloadManager _downloader;
  late final BookOfflineSyncManager _sync;

  /// Interval between background sync retries while pending places remain.
  final Duration syncRetryInterval;

  int? _storageLimitBytes;
  bool _started = false;
  bool _loaded = false;
  bool _syncing = false;
  String _loadedScope = '';

  final Map<String, BookOfflineRecord> _records = {};
  final Map<String, BookOfflineProgress> _progress = {};
  final Map<String, Object> _errors = {};
  final Map<String, String> _coverPaths = {};
  int _pendingSyncCount = 0;

  Timer? _syncRetryTimer;
  bool _watchingApp = false;
  StreamSubscription<void>? _eventsConnectedSub;

  /// Whether offline book storage is available on this platform (false on web).
  bool get isSupported =>
      _isSupportedOverride ?? (!kIsWeb && _storage.isSupported);

  /// Whether [start] has been called to attach app-level listeners and retry
  /// timers.
  bool get started => _started;

  /// Whether the current scope's saved book catalog has been loaded.
  bool get loaded => _loaded;

  /// Soft storage limit in bytes, or null for no limit.
  int? get storageLimitBytes => _storageLimitBytes;

  /// Updates the soft storage limit in bytes (never evicts existing books).
  void setStorageLimitBytes(int? bytes) {
    _storageLimitBytes = bytes;
    _downloader.storageLimitBytes = bytes;
    notifyListeners();
  }

  /// All books saved on this device for the active account, newest first.
  List<BookOfflineRecord> get savedBooks {
    final list = _records.values.toList(growable: false)
      ..sort((a, b) => b.downloadedAt.compareTo(a.downloadedAt));
    return list;
  }

  /// Exact total bytes used by saved books for the active account.
  int get totalBytes {
    var sum = 0;
    for (final record in _records.values) {
      sum += record.bundleBytes;
    }
    return sum;
  }

  /// Number of books saved on this device for the active account.
  int get savedCount => _records.length;

  /// Number of local reading positions waiting to sync back to the Quark.
  int get pendingSyncCount => _pendingSyncCount;

  /// Whether a reading-position sync pass is currently running.
  bool get isSyncing => _syncing;

  /// Whether the book at [path] on [serial] is saved locally.
  bool isSaved(String path, {String? serial}) =>
      _records.containsKey(_bookKey(path, serial));

  /// The saved record for [path] on [serial], or null.
  BookOfflineRecord? recordFor(String path, {String? serial}) =>
      _records[_bookKey(path, serial)];

  /// Synchronous cached local cover file path for [path] on [serial], or null.
  String? coverPathFor(String path, {String? serial}) =>
      _coverPaths[_bookKey(path, serial)];

  /// Presentational [BookOfflineItemState] for the book with [bookKey].
  BookOfflineItemState stateFor(String bookKey) {
    final progress = _progress[bookKey];
    if (progress != null) {
      return BookOfflineItemState(
        status: BookOfflineStatus.downloading,
        progress: progress.fraction,
        bytes: progress.bytesDownloaded,
      );
    }
    final record = _records[bookKey];
    if (record != null) {
      return BookOfflineItemState(
        status: BookOfflineStatus.saved,
        progress: 1.0,
        bytes: record.bundleBytes,
      );
    }
    final err = _errors[bookKey];
    if (err != null) {
      return BookOfflineItemState(
        status: BookOfflineStatus.failed,
        error: Errors.message(err, 'save the book'),
      );
    }
    return BookOfflineItemState.notSaved;
  }

  /// Starts app-level listeners (session scope, connection reachability,
  /// events reconnect, app foreground resume) and loads the active catalog.
  Future<void> start() async {
    if (_started || !isSupported) return;
    _started = true;
    _watchingApp = true;
    WidgetsBinding.instance.addObserver(this);
    AppSettings.instance.sessionTokenNotifier.addListener(_onScopeChanged);
    ConnectionController.instance.addListener(_onConnectionChanged);
    _eventsConnectedSub = EventsService.instance.reconnects.listen((_) {
      unawaited(syncPendingPositions());
    });
    await reload();
    if (ConnectionController.instance.mode != ConnectionMode.offline) {
      unawaited(syncPendingPositions());
    }
  }

  /// Reloads the saved books index and pending sync count for the active scope.
  Future<void> reload() async {
    if (!isSupported) {
      _records.clear();
      _coverPaths.clear();
      _loaded = true;
      notifyListeners();
      return;
    }
    final scope = _scope();
    final books = await _storage.listBooks(scope);
    final pending = await _sync.listPendingPlaces(scope: scope);
    if (isDisposed) return;

    _loadedScope = scope;
    _records
      ..clear()
      ..addEntries([for (final b in books) MapEntry(b.bookKey, b)]);
    _coverPaths.clear();
    for (final b in books) {
      final cover = await _storage.resolveBundleFilePath(
        scope,
        b.bookKey,
        'cover.jpg',
      );
      if (cover != null) {
        _coverPaths[b.bookKey] = cover;
      }
    }
    _pendingSyncCount = pending.length;
    _loaded = true;
    _updateRetryTimer();
    notifyListeners();
  }

  /// Returns saved books converted into [Book] models with the latest cached
  /// local reading progress merged from [ReadingPlaceStore], for offline
  /// library browsing.
  Future<List<Book>> offlineLibraryBooks() async {
    if (!isSupported) return const [];
    final scope = _scope();
    if (!_loaded || _loadedScope != scope) {
      await reload();
    }
    final places = await _listLocalPlaces(scope: scope);
    return [
      for (final record in savedBooks)
        () {
          final place = places[record.bookKey];
          return record.toBook(
            progress: place?.progress ?? 0,
            finished: (place?.progress ?? 0) >= 1.0,
            lastRead: place?.updatedAt,
          );
        }(),
    ];
  }

  /// Downloads [book] into private app storage (resuming any partial staging
  /// from an interrupted attempt). Rethrows failures so callers can display
  /// `Errors.message` feedback.
  Future<BookOfflineRecord> saveBook(Book book) async {
    if (!isSupported) {
      throw const BookOfflineUnsupportedException();
    }
    final scope = _scope();
    final key = book.key;
    _errors.remove(key);
    _progress[key] = BookOfflineProgress(
      completedUnits: 0,
      totalUnits: 0,
      bytesDownloaded: 0,
      totalBytes: book.size,
    );
    notifyListeners();

    try {
      final record = await _downloader.download(
        scope: scope,
        book: book,
        onProgress: (p) {
          if (isDisposed) return;
          _progress[key] = p;
          notifyListeners();
        },
      );
      if (isDisposed) return record;
      _progress.remove(key);
      _errors.remove(key);
      _records[key] = record;
      final cover = await _storage.resolveBundleFilePath(
        scope,
        key,
        'cover.jpg',
      );
      if (cover != null) {
        _coverPaths[key] = cover;
      }
      notifyListeners();
      return record;
    } on BookOfflineCanceledException {
      _progress.remove(key);
      notifyListeners();
      rethrow;
    } catch (e) {
      _progress.remove(key);
      _errors[key] = e;
      notifyListeners();
      rethrow;
    }
  }

  /// Cancels an active download for [bookKey] and cleans its staging directory.
  void cancelDownload(String bookKey) {
    _downloader.cancel(bookKey);
    if (_progress.remove(bookKey) != null) {
      notifyListeners();
    }
  }

  /// Removes the saved book (or active download) [bookKey] from this device.
  ///
  /// Any unsynced reading place in `ReadingPlaceStore` is intentionally kept
  /// so reading progress still syncs when reconnected (Decision 4).
  Future<void> removeBook(String bookKey) async {
    final scope = _scope();
    _progress.remove(bookKey);
    _errors.remove(bookKey);
    _records.remove(bookKey);
    _coverPaths.remove(bookKey);
    notifyListeners();
    await _downloader.remove(scope: scope, bookKey: bookKey);
  }

  /// Removes every saved book for the active account.
  Future<void> removeAll() async {
    final scope = _scope();
    for (final key in _progress.keys.toList()) {
      _downloader.cancel(key);
    }
    _progress.clear();
    _errors.clear();
    _records.clear();
    _coverPaths.clear();
    notifyListeners();
    await _storage.removeAll(scope);
  }

  /// Flushes all pending local reading positions for the active account back
  /// to the Quark using Last-Write-Wins conflict resolution.
  Future<BookOfflineSyncReport> syncPendingPositions() async {
    if (_syncing) {
      return const BookOfflineSyncReport(outcomes: {});
    }
    _syncing = true;
    try {
      final scope = _scope();
      final report = await _sync.syncPending(scope: scope);
      final remaining = await _sync.listPendingPlaces(scope: scope);
      if (!isDisposed) {
        _pendingSyncCount = remaining.length;
        _updateRetryTimer();
        notifyListeners();
      }
      return report;
    } finally {
      _syncing = false;
    }
  }

  /// Refreshes [pendingSyncCount] after a reader writes an offline place.
  Future<void> refreshPendingCount() async {
    final pending = await _sync.listPendingPlaces(scope: _scope());
    if (isDisposed) return;
    if (_pendingSyncCount != pending.length) {
      _pendingSyncCount = pending.length;
      _updateRetryTimer();
      notifyListeners();
    }
  }

  /// Reads the saved reflowable `BookManifest` from disk, or null if not saved.
  Future<BookManifest?> readManifest(String path, {String? serial}) async {
    if (!isSupported) return null;
    final bytes = await _storage.readBundleBytes(
      _scope(),
      _bookKey(path, serial),
      'manifest.json',
    );
    if (bytes == null) return null;
    final decoded = jsonDecode(utf8.decode(bytes));
    return decoded is Map<String, dynamic>
        ? BookManifest.fromJson(decoded)
        : null;
  }

  /// Reads one saved reflowable chapter's blocks from disk, or null if absent.
  Future<List<QuarkDocumentBlock>?> readChapter(
    String path,
    int index, {
    String? serial,
  }) async {
    if (!isSupported) return null;
    final bytes = await _storage.readBundleBytes(
      _scope(),
      _bookKey(path, serial),
      'chapters/$index.ndjson',
    );
    if (bytes == null) return null;
    return QuarkDocument.parse(utf8.decode(bytes, allowMalformed: true)).blocks;
  }

  /// Resolves the local file path of a saved reflowable image [part], or null.
  Future<String?> resolvePartPath(
    String path,
    String part, {
    String? serial,
  }) async {
    if (!isSupported || part.trim().isEmpty) return null;
    return _storage.resolveBundleFilePath(
      _scope(),
      _bookKey(path, serial),
      bookOfflinePartPath(part.trim()),
    );
  }

  /// Resolves the local `book.pdf` file path for a saved PDF, or null.
  Future<String?> resolvePdfPath(String path, {String? serial}) async {
    if (!isSupported) return null;
    return _storage.resolveBundleFilePath(
      _scope(),
      _bookKey(path, serial),
      'book.pdf',
    );
  }

  /// Reads the saved `ComicManifest` from disk, or null if not saved.
  Future<ComicManifest?> readComicManifest(
    String path, {
    String? serial,
  }) async {
    if (!isSupported) return null;
    final bytes = await _storage.readBundleBytes(
      _scope(),
      _bookKey(path, serial),
      'comic_manifest.json',
    );
    if (bytes == null) return null;
    final decoded = jsonDecode(utf8.decode(bytes));
    return decoded is Map<String, dynamic>
        ? ComicManifest.fromJson(decoded)
        : null;
  }

  /// Reads one saved comic page's bytes from disk, or null if absent.
  Future<Uint8List?> readComicPageBytes(
    String path,
    int index, {
    String? serial,
  }) async {
    if (!isSupported) return null;
    return _storage.readBundleBytes(
      _scope(),
      _bookKey(path, serial),
      'pages/$index.bin',
    );
  }

  /// Resolves the local `cover.jpg` path for a saved book, or null.
  Future<String?> resolveCoverPath(String path, {String? serial}) async {
    if (!isSupported) return null;
    return _storage.resolveBundleFilePath(
      _scope(),
      _bookKey(path, serial),
      'cover.jpg',
    );
  }

  /// Wipes an account's downloaded books and cached reading places on sign-out
  /// (Decision 8).
  Future<void> forgetAccount({
    required String host,
    required String account,
  }) async {
    for (final key in _progress.keys.toList()) {
      _downloader.cancel(key);
    }
    _progress.clear();
    _errors.clear();
    await _storage.forget(host: host, account: account);
    await _clearLocalPlaces(host: host, account: account);
    await reload();
  }

  /// Wipes every account's downloaded books and cached reading places for a
  /// removed Quark host (Decision 8).
  Future<void> forgetHost(String host) async {
    for (final key in _progress.keys.toList()) {
      _downloader.cancel(key);
    }
    _progress.clear();
    _errors.clear();
    await _storage.forget(host: host);
    await _clearLocalPlaces(host: host);
    await reload();
  }

  void _onScopeChanged() {
    unawaited(reload());
  }

  void _onConnectionChanged() {
    if (ConnectionController.instance.mode != ConnectionMode.offline) {
      unawaited(syncPendingPositions());
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(syncPendingPositions());
    }
  }

  void _updateRetryTimer() {
    _syncRetryTimer?.cancel();
    _syncRetryTimer = null;
    if (!_started ||
        _pendingSyncCount <= 0 ||
        isDisposed ||
        syncRetryInterval <= Duration.zero) {
      return;
    }
    _syncRetryTimer = Timer(syncRetryInterval, () {
      if (!isDisposed && _pendingSyncCount > 0) {
        unawaited(syncPendingPositions());
      }
    });
  }

  @override
  void dispose() {
    _syncRetryTimer?.cancel();
    _syncRetryTimer = null;
    unawaited(_eventsConnectedSub?.cancel());
    _eventsConnectedSub = null;
    if (_watchingApp) {
      WidgetsBinding.instance.removeObserver(this);
      AppSettings.instance.sessionTokenNotifier.removeListener(_onScopeChanged);
      ConnectionController.instance.removeListener(_onConnectionChanged);
      _watchingApp = false;
    }
    super.dispose();
  }
}
