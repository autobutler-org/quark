import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:quark/controllers/book_offline_controller.dart';
import 'package:quark/controllers/book_reader_controller.dart'
    show
        DeleteLocalReadingPlaceFn,
        LoadLocalReadingPlaceFn,
        SaveLocalReadingPlaceFn;
import 'package:quark/models/book_manifest.dart';
import 'package:quark/models/comic_manifest.dart';
import 'package:quark/models/local_reading_place.dart';
import 'package:quark/models/reading_state.dart';
import 'package:quark/services/comic_reader_service.dart';
import 'package:quark/services/reading_place_store.dart';
import 'package:quark/services/reading_state_service.dart';
import 'package:quark/utils/book_offline_sync.dart';
import 'package:quark/utils/book_reader_config.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Loads a CBZ comic's manifest; [ComicReaderService.manifest] by default.
typedef LoadComicManifestFn =
    Future<ComicManifest> Function(String path, {String? serial});

/// Fetches a single comic page's raw image bytes with a byte limit;
/// [ComicReaderService.pageBytes] by default.
typedef LoadComicPageBytesFn =
    Future<Uint8List> Function(
      String path,
      int index, {
      String? serial,
      int maxBytes,
    });

/// Reads the reader's saved place; [ReadingStateService.get] by default.
typedef LoadComicReadingStateFn =
    Future<ReadingState> Function(String relPath, {String? serial});

/// Saves the reader's place; [ReadingStateService.save] by default.
typedef SaveComicReadingStateFn =
    Future<ReadingState> Function(
      String relPath, {
      String? serial,
      required String locator,
      required double progress,
    });

/// State behind the CBZ comic reader at `/read/<path>` (#4909): the comic's
/// manifest, layout mode, right-to-left toggle, bounded in-memory page cache
/// with look-ahead preloading, and debounced reading-position persistence.
class ComicReaderController extends ChangeNotifier with SafeNotifier {
  /// Creates a controller for the `.cbz` file at [path] on [serial].
  ComicReaderController({
    required this.path,
    this.serial,
    this.loadManifest = _defaultLoadManifest,
    this.loadPageBytes = _defaultLoadPageBytes,
    LoadComicReadingStateFn? loadReadingState,
    this.saveReadingState = ReadingStateService.save,
    LoadLocalReadingPlaceFn? loadLocalPlace,
    SaveLocalReadingPlaceFn? saveLocalPlace,
    DeleteLocalReadingPlaceFn? deleteLocalPlace,
    this.clock = DateTime.now,
    this.saveDelay = BookReaderConfig.saveDelay,
    this.maxCachedPages = 8,
  }) : loadReadingState = loadReadingState ?? ReadingStateService.get,
       loadLocalPlace =
           loadLocalPlace ??
           (loadReadingState == null ? _readLocalPlace : _noLocalPlace),
       saveLocalPlace =
           saveLocalPlace ??
           (loadReadingState == null ? _writeLocalPlace : _noopSaveLocalPlace),
       deleteLocalPlace =
           deleteLocalPlace ??
           (loadReadingState == null
               ? _deleteLocalPlace
               : _noopDeleteLocalPlace);

  static Future<ComicManifest> _defaultLoadManifest(
    String path, {
    String? serial,
  }) async {
    final local = await BookOfflineController.instance.readComicManifest(
      path,
      serial: serial,
    );
    if (local != null) return local;
    return ComicReaderService.manifest(path, serial: serial);
  }

  static Future<Uint8List> _defaultLoadPageBytes(
    String path,
    int index, {
    String? serial,
    int maxBytes = ComicManifest.defaultMaxPageBytes,
  }) async {
    final local = await BookOfflineController.instance.readComicPageBytes(
      path,
      index,
      serial: serial,
    );
    if (local != null) return local;
    return ComicReaderService.pageBytes(
      path,
      index,
      serial: serial,
      maxBytes: maxBytes,
    );
  }

  static Future<LocalReadingPlace?> _readLocalPlace(
    String relPath, {
    String? serial,
  }) => ReadingPlaceStore.read(relPath, serial: serial);

  static Future<void> _writeLocalPlace(
    String relPath,
    LocalReadingPlace place, {
    String? serial,
  }) => ReadingPlaceStore.write(relPath, place, serial: serial);

  static Future<void> _deleteLocalPlace(String relPath, {String? serial}) =>
      ReadingPlaceStore.delete(relPath, serial: serial);

  static Future<LocalReadingPlace?> _noLocalPlace(
    String relPath, {
    String? serial,
  }) async => null;

  static Future<void> _noopSaveLocalPlace(
    String relPath,
    LocalReadingPlace place, {
    String? serial,
  }) async {}

  static Future<void> _noopDeleteLocalPlace(
    String relPath, {
    String? serial,
  }) async {}

  /// The comic's files-relative path.
  final String path;

  /// The drive serial, or null for the internal drive.
  final String? serial;

  final LoadComicManifestFn loadManifest;
  final LoadComicPageBytesFn loadPageBytes;
  final LoadComicReadingStateFn loadReadingState;
  final SaveComicReadingStateFn saveReadingState;
  final LoadLocalReadingPlaceFn loadLocalPlace;
  final SaveLocalReadingPlaceFn saveLocalPlace;
  final DeleteLocalReadingPlaceFn deleteLocalPlace;
  final DateTime Function() clock;

  /// Debounce delay before persisting the current page to the Quark.
  final Duration saveDelay;

  /// Maximum number of decoded page byte buffers kept in memory at once.
  final int maxCachedPages;

  ComicManifest? _manifest;
  bool _isLoading = true;
  Object? _error;
  int _generation = 0;

  int _startPage = 0;
  int _currentPage = 0;
  ComicLayoutMode _layoutMode = ComicLayoutMode.singlePage;
  bool _rightToLeft = false;

  final _pages = <int, Uint8List>{};
  final _pageErrors = <int, Object>{};
  final _fetching = <int>{};

  Timer? _saveTimer;
  int? _pendingPage;
  int? _savedPage;

  /// Loaded comic manifest, or null before [load] succeeds.
  ComicManifest? get manifest => _manifest;

  /// Whether the comic manifest is still loading.
  bool get isLoading => _isLoading;

  /// Error encountered opening the comic, or null.
  Object? get error => _error;

  /// Refusal code if the Quark refused the comic as malformed or too large.
  BookRefusalCode? get refusal => switch (_error) {
    final BookRefusal refused => refused.code,
    _ => null,
  };

  /// Display title: ComicInfo.xml title when present, else file stem.
  String get title {
    final own = _manifest?.title ?? '';
    if (own.isNotEmpty) return own;
    final name = path.split('/').last;
    final dot = name.lastIndexOf('.');
    return dot > 0 ? name.substring(0, dot) : name;
  }

  /// Total number of comic pages.
  int get pageCount => _manifest?.pageCount ?? 0;

  /// Per-page byte limit enforced before client decode.
  int get maxImageBytes =>
      _manifest?.maxPageBytes ?? ComicManifest.defaultMaxPageBytes;

  /// Starting page restored from [ReadingStateService], 0 if unread.
  int get startPage => _startPage;

  /// Current active 0-based page index.
  int get currentPage => _currentPage;

  /// Active comic viewer layout mode.
  ComicLayoutMode get layoutMode => _layoutMode;

  /// Whether reading direction is right to left (manga mode).
  bool get rightToLeft => _rightToLeft;

  /// Declared byte length of [page] from the manifest, or null if unknown.
  int? pageSizeBytes(int page) {
    final pages = _manifest?.pages;
    if (pages == null || page < 0 || page >= pages.length) return null;
    return pages[page].size;
  }

  /// Cached image bytes for [page], or null if not yet loaded.
  Uint8List? bytesOf(int page) => _pages[page];

  /// Fetch error for [page], or null.
  Object? pageError(int page) => _pageErrors[page];

  /// Opens the comic manifest and saved reading position together.
  Future<void> load() async {
    final generation = ++_generation;
    _isLoading = true;
    _error = null;
    _pages.clear();
    _pageErrors.clear();
    _fetching.clear();
    notifyListeners();

    final placeFuture = loadReadingState(
      path,
      serial: serial,
    ).then<ReadingState?>((s) => s, onError: (Object _) => null);
    final localFuture = loadLocalPlace(
      path,
      serial: serial,
    ).then<LocalReadingPlace?>((p) => p, onError: (Object _) => null);

    try {
      final manifest = await loadManifest(path, serial: serial);
      final remoteState = await placeFuture;
      final localEntry = await localFuture;
      if (generation != _generation) return;
      _manifest = manifest;
      _rightToLeft = manifest.rightToLeft;

      final merge = resolveBookOfflinePosition(
        local: localEntry,
        remote: remoteState,
        remoteReachable: remoteState != null,
      );
      final savedPage = ReadingState(locator: merge.winningLocator).comicPage;
      _startPage =
          savedPage != null && savedPage >= 0 && savedPage < manifest.pageCount
          ? savedPage
          : 0;
      _currentPage = _startPage;
      if (merge.resolution == BookOfflinePositionResolution.pushLocal) {
        _savedPage = null;
        _pendingPage = _startPage;
        unawaited(flush());
      } else if (merge.resolution == BookOfflinePositionResolution.clearLocal) {
        _savedPage = null;
        unawaited(
          deleteLocalPlace(path, serial: serial).catchError((Object _) {}),
        );
      } else {
        _savedPage = _startPage;
        if (merge.resolution == BookOfflinePositionResolution.adoptRemote &&
            remoteState != null &&
            remoteState.locator.isNotEmpty) {
          unawaited(
            saveLocalPlace(
              path,
              LocalReadingPlace(
                locator: remoteState.locator,
                progress: remoteState.progress,
                updatedAt: remoteState.updatedAt?.toUtc() ?? clock().toUtc(),
                deviceName: remoteState.deviceName,
                pendingSync: false,
              ),
              serial: serial,
            ).catchError((Object _) {}),
          );
        }
      }
      if (manifest.pageCount > 0) {
        ensurePage(_startPage);
        if (_startPage + 1 < manifest.pageCount) {
          preloadPage(_startPage + 1);
        }
      }
    } catch (e) {
      if (generation != _generation) return;
      _error = e;
    }
    _isLoading = false;
    notifyListeners();
  }

  /// Switches the comic viewer layout mode.
  void setLayoutMode(ComicLayoutMode mode) {
    if (_layoutMode == mode) return;
    _layoutMode = mode;
    notifyListeners();
  }

  /// Toggles right-to-left (manga) reading order.
  void toggleRightToLeft() => setRightToLeft(!_rightToLeft);

  /// Explicitly sets right-to-left (manga) reading order.
  void setRightToLeft(bool value) {
    if (_rightToLeft == value) return;
    _rightToLeft = value;
    notifyListeners();
  }

  /// Records the active page change, starts loading it, and schedules a
  /// debounced reading-position save.
  void onPageChanged(int page) {
    if (pageCount <= 0) return;
    final clamped = page.clamp(0, pageCount - 1);
    _currentPage = clamped;
    ensurePage(clamped);
    _scheduleSave(clamped);
    notifyListeners();
  }

  /// Ensures [page] is loaded into the bounded in-memory cache.
  void ensurePage(int page) {
    if (page < 0 || page >= pageCount) return;
    final existing = _pages.remove(page);
    if (existing != null) {
      _pages[page] = existing;
      return;
    }
    if (_pageErrors.containsKey(page)) return;
    unawaited(_fetchPage(page));
  }

  /// Preloads an upcoming [page] ahead of time.
  void preloadPage(int page) => ensurePage(page);

  /// Retries fetching [page] after an error.
  void retryPage(int page) {
    _pageErrors.remove(page);
    notifyListeners();
    unawaited(_fetchPage(page));
  }

  Future<void> _fetchPage(int page) async {
    final declared = pageSizeBytes(page);
    if (declared != null && declared > maxImageBytes) {
      return;
    }
    if (_pages.containsKey(page) || !_fetching.add(page)) return;
    final generation = _generation;
    try {
      final bytes = await loadPageBytes(
        path,
        page,
        serial: serial,
        maxBytes: maxImageBytes,
      );
      if (generation != _generation) return;
      _pages.remove(page);
      _pages[page] = bytes;
      _evictOldPages();
    } catch (e) {
      if (generation != _generation) return;
      _pageErrors[page] = e;
    } finally {
      if (generation == _generation) _fetching.remove(page);
    }
    notifyListeners();
  }

  void _evictOldPages() {
    while (_pages.length > maxCachedPages) {
      final oldest = _pages.keys.firstWhere(
        (p) => (p - _currentPage).abs() > 2,
        orElse: () => _pages.keys.first,
      );
      _pages.remove(oldest);
    }
  }

  /// Progress through the comic at [page], from 0 to 1.
  double progressAt(int page) {
    if (pageCount <= 1) return pageCount == 1 ? 1.0 : 0.0;
    return (page / (pageCount - 1)).clamp(0.0, 1.0);
  }

  void _scheduleSave(int page) {
    _saveTimer?.cancel();
    _pendingPage = page == _savedPage ? null : page;
    if (_pendingPage != null) {
      _saveTimer = Timer(saveDelay, () => unawaited(flush()));
    }
  }

  /// Persists any pending page position immediately: caches locally with
  /// `pendingSync: true` first so offline reading syncs back on reconnect
  /// (#4920).
  Future<void> flush() async {
    _saveTimer?.cancel();
    final page = _pendingPage;
    _pendingPage = null;
    if (page == null) return;
    final locator = ReadingState.encodeComicPage(page);
    final progress = progressAt(page);
    final updatedAt = clock().toUtc();
    final localEntry = LocalReadingPlace(
      locator: locator,
      progress: progress,
      updatedAt: updatedAt,
      pendingSync: true,
    );
    try {
      await saveLocalPlace(path, localEntry, serial: serial);
      if (BookOfflineController.instance.started) {
        unawaited(BookOfflineController.instance.refreshPendingCount());
      }
    } catch (e) {
      debugPrint('Caching the comic reading place failed: $e');
    }
    try {
      final stored = identical(saveReadingState, ReadingStateService.save)
          ? await ReadingStateService.save(
              path,
              serial: serial,
              locator: locator,
              progress: progress,
              clientUpdatedAt: updatedAt,
            )
          : await saveReadingState(
              path,
              serial: serial,
              locator: locator,
              progress: progress,
            );
      final remoteTime = stored.updatedAt?.toUtc();
      final remoteWon =
          remoteTime != null &&
          remoteTime.isAfter(updatedAt) &&
          stored.locator.isNotEmpty &&
          (stored.locator != locator || stored.progress != progress);
      if (remoteWon) {
        _savedPage = stored.comicPage ?? page;
        await saveLocalPlace(
          path,
          LocalReadingPlace(
            locator: stored.locator,
            progress: stored.progress,
            updatedAt: remoteTime,
            deviceName: stored.deviceName,
            pendingSync: false,
          ),
          serial: serial,
        ).catchError((Object _) {});
      } else {
        _savedPage = page;
        await saveLocalPlace(
          path,
          localEntry.copyWith(
            updatedAt: remoteTime ?? updatedAt,
            pendingSync: false,
          ),
          serial: serial,
        ).catchError((Object _) {});
      }
      if (BookOfflineController.instance.started) {
        unawaited(BookOfflineController.instance.refreshPendingCount());
      }
    } catch (e) {
      debugPrint('Saving the comic reading place failed: $e');
    }
  }

  @override
  void dispose() {
    unawaited(flush());
    _generation++;
    super.dispose();
  }
}
