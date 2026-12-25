import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart'
    show
        DeviceOrientation,
        KeyDownEvent,
        KeyEvent,
        LogicalKeyboardKey,
        SystemChrome;
import 'package:flutter/widgets.dart' show AppLifecycleState;
import 'package:quark/controllers/book_offline_controller.dart';
import 'package:quark/controllers/books_controller.dart';
import 'package:quark/controllers/connection_controller.dart';
import 'package:quark/controllers/reading_annotations_mixin.dart';
import 'package:quark/controllers/reading_time_tracker.dart';
import 'package:quark/models/book.dart';
import 'package:quark/models/book_filters.dart';
import 'package:material_ui/material_ui.dart' show Brightness, Color, TimeOfDay;
import 'package:quark/models/book_manifest.dart';
import 'package:quark/models/book_percent_locator.dart';
import 'package:quark/models/book_search_page.dart';
import 'package:quark/models/file_node.dart';
import 'package:quark/models/local_reading_place.dart';
import 'package:quark/models/reader_settings.dart';
import 'package:quark/models/reader_style.dart';
import 'package:quark/models/book_sort.dart';
import 'package:quark/models/reading_annotation.dart';
import 'package:quark/models/reading_state.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/book_reader_service.dart';
import 'package:quark/services/books_service.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/services/reading_annotations_service.dart';
import 'package:quark/services/reading_place_store.dart';
import 'package:quark/services/reading_state_service.dart';
import 'package:quark/services/settings_service.dart';
import 'package:quark/utils/book_annotation_anchoring.dart';
import 'package:quark/utils/book_hyphenation_loader.dart';
import 'package:quark/utils/book_notebook_export.dart';
import 'package:quark/utils/book_reader_config.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/reader_config.dart';
import 'package:quark/utils/reading_device_name.dart';
import 'package:quark/utils/reading_pace_estimator.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

/// Turns the device's screen stay-awake lock on or off; [WakelockPlus.toggle]
/// by default (#4915).
typedef KeepScreenOnFn = void Function(bool on);

/// Holds the screen to [orientations], or lets it turn freely when empty;
/// [SystemChrome.setPreferredOrientations] by default (#4864).
typedef SetOrientationsFn =
    Future<void> Function(List<DeviceOrientation> orientations);

/// Whether hands-free automatic page turning or scrolling is idle, running, or
/// paused (#4915).
enum BookAutoAdvanceState {
  /// Auto-advance is off.
  idle,

  /// Auto-advance is actively turning pages or scrolling.
  running,

  /// Auto-advance is active on screen but temporarily paused.
  paused,
}

/// Reads a book's manifest; [BookReaderService.manifest] by default.
typedef LoadBookManifestFn =
    Future<BookManifest> Function(String path, {String? serial});

/// Reads one chapter's blocks; [BookReaderService.chapter] by default.
typedef LoadBookChapterFn =
    Future<List<QuarkDocumentBlock>> Function(
      String path,
      int index, {
      String? serial,
    });

/// Reads the reader's place in a book; [ReadingStateService.get] by default.
typedef LoadReadingStateFn =
    Future<ReadingState> Function(String relPath, {String? serial});

/// Saves the reader's place in a book; [ReadingStateService.save] by
/// default.
typedef SaveReadingStateFn =
    Future<ReadingState> Function(
      String relPath, {
      String? serial,
      required String locator,
      required double progress,
      String? deviceName,
    });

/// Reads the device-local cached place for a book; [ReadingPlaceStore.read]
/// by default.
typedef LoadLocalReadingPlaceFn =
    Future<LocalReadingPlace?> Function(String relPath, {String? serial});

/// Writes the device-local cached place for a book; [ReadingPlaceStore.write]
/// by default.
typedef SaveLocalReadingPlaceFn =
    Future<void> Function(
      String relPath,
      LocalReadingPlace place, {
      String? serial,
    });

/// Deletes the device-local cached place for a book; [ReadingPlaceStore.delete]
/// by default.
typedef DeleteLocalReadingPlaceFn =
    Future<void> Function(String relPath, {String? serial});

/// Resolves this device's human-readable name; [readingDeviceName] by default.
typedef LoadDeviceNameFn = Future<String> Function();

/// Resolves this install's stable device id; [ReadingPlaceStore.deviceId] by
/// default.
typedef LoadDeviceIdFn = Future<String> Function();

/// Reads the person's reader settings; [AppSettings.readerSettings] by
/// default.
typedef LoadReaderSettingsFn = ReaderSettings? Function();

/// Keeps the person's reader settings, null to forget them;
/// [AppSettings.setReaderSettings] by default.
typedef SaveReaderSettingsFn = Future<void> Function(ReaderSettings? settings);

/// Reads whether the person has already seen the first-time reading tips on
/// this device; [AppSettings.readerTipsSeen] by default.
typedef LoadReaderTipsSeenFn = bool Function();

/// Records whether the person has seen the first-time reading tips on this
/// device; [AppSettings.setReaderTipsSeen] by default.
typedef SaveReaderTipsSeenFn = Future<void> Function(bool seen);

/// Loads a bundled book font's faces, or only its upright regular when
/// `regularOnly`; [BookFonts.load] by default.
typedef LoadBookFontFn =
    Future<void> Function(BookFont font, {bool regularOnly});

/// Reads the signed-in account's saved reading styles (#4863);
/// [SettingsService.getMyReaderStyles] by default when signed in.
typedef LoadReaderStylesFn = Future<List<ReaderStyle>> Function();

/// Replaces the signed-in account's saved reading styles (#4863);
/// [SettingsService.setMyReaderStyles] by default.
typedef SaveReaderStylesFn =
    Future<List<ReaderStyle>> Function(List<ReaderStyle> styles);

/// Searches inside a book; [BookReaderService.search] by default.
typedef SearchBookFn =
    Future<BookSearchPage> Function(
      String path,
      String query, {
      String? serial,
      String? cursor,
    });

/// Lists the reader's bookmarks and highlights in a book;
/// [ReadingAnnotationsService.list] by default.
typedef ListAnnotationsFn =
    Future<List<ReadingAnnotation>> Function(String relPath, {String? serial});

/// Creates or replaces a bookmark or highlight;
/// [ReadingAnnotationsService.upsert] by default.
typedef SaveAnnotationFn =
    Future<ReadingAnnotation> Function(ReadingAnnotation annotation);

/// Deletes one of the reader's bookmarks or highlights;
/// [ReadingAnnotationsService.delete] by default.
typedef DeleteAnnotationFn = Future<void> Function(String id);

/// Generates a client UUID for a new bookmark or highlight;
/// [generateAnnotationId] by default.
typedef GenerateAnnotationIdFn = String Function();

/// Lists entries in a Quark Files folder; [FilesService.getFiles] by default.
typedef ListBookExportFilesFn = Future<List<FileNode>> Function(String path);

/// Writes bytes as a new file in a Quark Files folder;
/// [FilesService.uploadBytes] by default.
typedef UploadBookNotesFn =
    Future<List<String>> Function(
      String folder,
      String name,
      List<int> bytes, {
      String? serial,
      bool overwrite,
      bool keepBoth,
    });

/// Quiet, non-blocking notice shown when a book opens at a newer place saved
/// on a different device (#4849), with [previousLocator] for **Go back**.
@immutable
class ReadingResumeNotice {
  /// Creates a resume notice for [deviceName] and [previousLocator].
  const ReadingResumeNotice({
    required this.deviceName,
    required this.previousLocator,
  });

  /// Name of the device that saved the newer place; empty when unnamed.
  final String deviceName;

  /// Where this device last was in the book, for the **Go back** action.
  final BookLocator previousLocator;

  /// The plain-words notice text shown to the reader.
  String get message {
    final name = deviceName.trim();
    return name.isEmpty
        ? 'Picked up where you left off on another device'
        : 'Picked up where you left off on $name';
  }
}

/// A footnote or endnote open over the page (#4877): where it lives in the
/// book and the blocks of its body.
@immutable
class BookNote {
  /// Creates an open note at [locator] with [blocks].
  const BookNote({required this.locator, required this.blocks});

  /// Where the note sits in the book, for "Go to note".
  final QuarkDocumentLocator locator;

  /// The note's body blocks, emitted with `note == locator.anchor`.
  final List<QuarkDocumentBlock> blocks;
}

/// State behind the book reader for the EPUB at [path] (#4842, #4849): the
/// manifest, the chapters on or near the screen, where the reader opened,
/// whether it is loading or failed, and device-local plus Quark place sync.
///
/// [load] reads the manifest, the Quark's saved place, and this device's
/// cached place together before showing the first page. When both places exist
/// the newer timestamp wins: a newer local place is pushed to the Quark, and a
/// newer place from another device opens there with [resumeNotice] offering
/// [goBackToPreviousPlace].
/// A place KOReader's progress sync left is a share of the whole book
/// ([BookPercentLocator]); [load] finds the chapter and block it falls in and
/// treats it as any other device's place (#4922).
///
/// Chapters are fetched when [keepChapters] says the view needs them and kept
/// in a small cache: those on or next to the screen and up to
/// [BookReaderConfig.keptChapters] more, the least recently needed released
/// first.
///
/// [savePosition] updates the device-local cache at once and saves to the
/// Quark once the reader rests for [saveDelay]; [flush] saves immediately on
/// close ([dispose]) or when the app goes to the background
/// ([onAppLifecycleStateChanged]). A failed save keeps the unsynced place
/// locally and retries with backoff and whenever the Quark becomes reachable.
/// Every service call is a parameter, so a test passes fakes.
///
/// The "Text and page" panel (#4853) is here too: whether it is open, and
/// the person's [readerSettings], which turn into the page's [readerStyle].
/// Until they pick something, the text size follows [systemTextScale].
///
/// Once the last chapter is needed, the library is asked once for [next]:
/// the next book in this one's series (#4893), which the end of the book
/// offers. A library that cannot be read leaves [next] null; the book
/// still ends.
///
/// The page color (#4859) is [readerPalette]. With Dark at night on, a timer
/// wakes the page when the night starts or ends by [clock].
///
/// How pages turn (#4864) is part of [readerSettings]: [readingMode], the
/// animation, the tap areas, and three things about the device in hand.
/// While a book is open and **Keep the screen on** is set, the screen stays
/// awake through [keepScreenOn] until [keepScreenOnIdleTimeout] passes with
/// no page turn or scroll, and is let go when the book closes. Hands-free
/// reading keeps it awake while it runs whatever the setting. On a phone or
/// tablet ([canLockRotation]) the screen is held as [ReaderRotationLock] says
/// and freed again on close. Where the device has volume buttons the app can
/// use ([hasVolumeKeys], Android), [handleVolumeKey] turns pages with them.
///
/// Moving around the book (#4846) goes through [view]: the table of
/// [contents], the scrubber's [goToFraction] and [goToChapter], and a link
/// inside the book. Each jump remembers where the reader was, so [goBack]
/// returns there. The way back is forgotten when it is dismissed or once the
/// reader reads on [BookReaderConfig.readOnCharacters] from where they
/// landed.
///
/// Book fonts (#4854) load on first use: the chosen one before the book
/// first shows, so it does not open in a stand-in font, and every font's
/// regular face when the panel opens, so the Font section can draw each name
/// in its own face.
///
/// Footnotes (#4877) open through [openNote] into [openNoteData] without
/// moving the page underneath; a missing note falls back to [followLink].
/// [goToOpenNote] closes the sheet and jumps to the note's full place via
/// [followLink].
///
/// In-book search (#4876) is ephemeral: nothing is saved to settings or the
/// Quark. [setSearchQuery] debounces queries, [submitSearch] and
/// [searchForSelection] run immediately, a newer query cancels any in-flight
/// request, [loadMoreSearchResults] fetches subsequent pages via `nextCursor`,
/// [selectSearchHit] jumps with a highlighted match and "Back to…" history,
/// and [nextSearchMatch] / [previousSearchMatch] step through matches with
/// wrap-around.
///
/// Reaching the end of the last chapter saves `progress: 1.0` through the
/// reading API, which marks the book finished (#4978). [finished] tracks
/// whether the book is already marked finished, and [markFinished] marks it
/// finished explicitly through [setFinished].
class BookReaderController extends ChangeNotifier
    with SafeNotifier, ReadingAnnotationsMixin {
  BookReaderController({
    required this.path,
    this.serial,
    this.loadManifest = _defaultLoadManifest,
    this.loadChapter = _defaultLoadChapter,
    this.searchBook = BookReaderService.search,
    this.loadReadingState = ReadingStateService.get,
    this.saveReadingState = ReadingStateService.save,
    this.loadLocalPlace = _readLocalPlace,
    this.saveLocalPlace = _writeLocalPlace,
    this.deleteLocalPlace = _deleteLocalPlace,
    this.loadDeviceName = readingDeviceName,
    this.loadDeviceId = ReadingPlaceStore.deviceId,
    this.loadReaderSettings = _storedReaderSettings,
    this.saveReaderSettings = _storeReaderSettings,
    this.loadReaderTipsSeen = _storedReaderTipsSeen,
    this.saveReaderTipsSeen = _storeReaderTipsSeen,
    this.loadReaderStyles = _defaultLoadReaderStyles,
    this.saveReaderStyles = SettingsService.setMyReaderStyles,
    this.generateStyleId,
    this.listBooks = BooksService.list,
    this.loadFont = BookFonts.load,
    this.loadHyphenator = loadBookHyphenator,
    bool? supportsSoftHyphenRendering,
    String? deviceCountryCode,
    this.listAnnotations = ReadingAnnotationsService.list,
    this.saveAnnotation = ReadingAnnotationsService.upsert,
    this.deleteAnnotation = ReadingAnnotationsService.delete,
    this.generateId = generateAnnotationId,
    this.listFiles = _defaultListFiles,
    this.uploadBytes = FilesService.uploadBytes,
    this.setFinished = BooksService.setFinished,
    this.saveDelay = BookReaderConfig.saveDelay,
    this.searchDebounce = BookReaderConfig.searchDebounce,
    this.annotationRetryDelay = BookReaderConfig.annotationRetryDelay,
    this.annotationRetryAttempts = BookReaderConfig.annotationRetryAttempts,
    this.clock = DateTime.now,
    this.keepScreenOn = _defaultKeepScreenOn,
    this.keepScreenOnIdleTimeout = ReaderConfig.keepScreenOnIdleTimeout,
    this.setOrientations = _defaultSetOrientations,
    bool? canLockRotation,
    bool? hasVolumeKeys,
    QuarkBookViewController? view,
    this.retryBase = BookReaderConfig.saveRetryBase,
    this.retryCap = BookReaderConfig.saveRetryCap,
    this.now = DateTime.now,
    Stream<void>? onReachable,
    ReadingPaceEstimator? paceEstimator,
    ReadingTimeTracker? readingTime,
  }) : canLockRotation = canLockRotation ?? _isPhoneOrTablet,
       hasVolumeKeys = hasVolumeKeys ?? _isAndroid,
       supportsSoftHyphenRendering = supportsSoftHyphenRendering ?? !kIsWeb,
       _deviceCountryCode =
           deviceCountryCode ?? PlatformDispatcher.instance.locale.countryCode,
       view = view ?? QuarkBookViewController(),
       _onReachable = onReachable,
       paceEstimator = paceEstimator ?? ReadingPaceEstimator() {
    _readingTime =
        readingTime ??
        ReadingTimeTracker(
          relPath: path,
          serial: serial,
          title: () => title,
          recordTime: ReadingStateService.recordTime,
          loadHistoryEnabled: _defaultReadingHistoryEnabled,
          persistPending: _hasSignedInSession,
        );
    _listenForReachability();
  }

  static Future<BookManifest> _defaultLoadManifest(
    String path, {
    String? serial,
  }) async {
    final local = await BookOfflineController.instance.readManifest(
      path,
      serial: serial,
    );
    if (local != null) return local;
    return BookReaderService.manifest(path, serial: serial);
  }

  static Future<List<QuarkDocumentBlock>> _defaultLoadChapter(
    String path,
    int index, {
    String? serial,
  }) async {
    final local = await BookOfflineController.instance.readChapter(
      path,
      index,
      serial: serial,
    );
    if (local != null) return local;
    return BookReaderService.chapter(path, index, serial: serial);
  }

  static bool get _isAndroid =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  static bool get _isPhoneOrTablet =>
      _isAndroid || (!kIsWeb && defaultTargetPlatform == TargetPlatform.iOS);

  static bool get _hasSignedInSession =>
      AppSettings.instance.activeHost != null &&
      AppSettings.instance.sessionToken != null;

  static Future<bool> _defaultReadingHistoryEnabled() {
    if (!_hasSignedInSession) {
      return Future.value(false);
    }
    return SettingsService.getMyReadingHistoryEnabled();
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

  static void _defaultKeepScreenOn(bool on) {
    unawaited(
      WakelockPlus.toggle(enable: on).catchError((Object e) {
        debugPrint('[book_reader_controller.dart] wakelock error: $e');
      }),
    );
  }

  // A screen that cannot be held one way still reads, so a failure goes no
  // further than the log.
  static Future<void> _defaultSetOrientations(
    List<DeviceOrientation> orientations,
  ) async {
    try {
      await SystemChrome.setPreferredOrientations(orientations);
    } catch (e) {
      debugPrint('[book_reader_controller.dart] orientation error: $e');
    }
  }

  static ReaderSettings? _storedReaderSettings() =>
      AppSettings.instance.readerSettings;

  static Future<void> _storeReaderSettings(ReaderSettings? settings) =>
      AppSettings.instance.setReaderSettings(settings);

  static bool _storedReaderTipsSeen() => AppSettings.instance.readerTipsSeen;

  static Future<void> _storeReaderTipsSeen(bool seen) =>
      AppSettings.instance.setReaderTipsSeen(seen);

  static Future<List<ReaderStyle>> _defaultLoadReaderStyles() {
    if (AppSettings.instance.sessionToken == null) {
      return Future.value(const []);
    }
    return SettingsService.getMyReaderStyles();
  }

  static Future<List<FileNode>> _defaultListFiles(String path) =>
      FilesService.getFiles(path);

  /// The book's files-relative path.
  @override
  final String path;

  /// The drive the book is on, null for the internal drive.
  @override
  final String? serial;

  final LoadBookManifestFn loadManifest;
  final LoadBookChapterFn loadChapter;
  final SearchBookFn searchBook;
  final LoadReadingStateFn loadReadingState;
  final SaveReadingStateFn saveReadingState;
  final LoadLocalReadingPlaceFn loadLocalPlace;
  final SaveLocalReadingPlaceFn saveLocalPlace;
  final DeleteLocalReadingPlaceFn deleteLocalPlace;
  final LoadDeviceNameFn loadDeviceName;
  final LoadDeviceIdFn loadDeviceId;
  final LoadReaderSettingsFn loadReaderSettings;
  final SaveReaderSettingsFn saveReaderSettings;
  final LoadReaderTipsSeenFn loadReaderTipsSeen;
  final SaveReaderTipsSeenFn saveReaderTipsSeen;
  final LoadReaderStylesFn loadReaderStyles;
  final SaveReaderStylesFn saveReaderStyles;
  final String Function()? generateStyleId;
  final ListBooksFn listBooks;
  final LoadBookFontFn loadFont;
  @override
  final ListAnnotationsFn listAnnotations;
  @override
  final SaveAnnotationFn saveAnnotation;
  @override
  final DeleteAnnotationFn deleteAnnotation;
  final GenerateAnnotationIdFn generateId;
  final ListBookExportFilesFn listFiles;
  @override
  final UploadBookNotesFn uploadBytes;
  final SetBookFinishedFn setFinished;

  /// How long the reader rests on a place before it is saved.
  final Duration saveDelay;

  /// How long typing pauses before an in-book search request runs.
  final Duration searchDebounce;

  /// How long to wait before retrying a failed annotation save or delete.
  @override
  final Duration annotationRetryDelay;

  /// How many automatic retries run after a failed annotation save or delete.
  @override
  final int annotationRetryAttempts;

  /// The device's clock, which Dark at night, the footer clock, and
  /// auto-advance timing follow; a test passes its own.
  @override
  final DateTime Function() clock;

  /// Keeps the screen awake while reading (#4864) and while hands-free
  /// auto-advance is running (#4915); a test passes a fake to avoid platform
  /// channels.
  final KeepScreenOnFn keepScreenOn;

  /// How long the screen stays on with no page turn or scroll (#4864).
  final Duration keepScreenOnIdleTimeout;

  /// Holds the screen upright or sideways; a test passes a fake (#4864).
  final SetOrientationsFn setOrientations;

  /// Whether this device can hold the screen one way: a phone or tablet.
  final bool canLockRotation;

  /// Whether this device's volume buttons reach the app: Android.
  final bool hasVolumeKeys;

  /// Lazily loads a layout-time hyphenator for the book's metadata language;
  /// [loadBookHyphenator] by default (#4858).
  final LoadBookHyphenatorFn loadHyphenator;

  /// Whether the current platform draws a visible `-` glyph when lines break
  /// on `U+00AD`. False on Flutter Web until the pinned SDK includes web
  /// soft-hyphen rendering parity (#4858).
  final bool supportsSoftHyphenRendering;

  final String? _deviceCountryCode;

  /// Moves the book's view; the page hands it to `QuarkBookView`.
  final QuarkBookViewController view;

  /// Initial backoff before retrying a failed network save.
  final Duration retryBase;

  /// Maximum backoff between automatic retries of a failed network save.
  final Duration retryCap;

  /// Clock used for local timestamps; defaults to [DateTime.now].
  final DateTime Function() now;

  /// Whether the reader lays out pages or a continuous vertical scroll, as
  /// the person picked (#4864).
  BookReadingMode get readingMode => readerSettings.readingMode;

  /// On-device reading pace estimator driving time-left estimates (#4851).
  final ReadingPaceEstimator paceEstimator;

  final Stream<void>? _onReachable;
  StreamSubscription<void>? _reachabilitySub;
  bool _watchingConnection = false;
  ConnectionMode? _lastConnectionMode;

  BookManifest? _manifest;
  BookLocator? _startLocator;
  ReadingResumeNotice? _resumeNotice;
  BookLocator _currentLocator = const BookLocator(chapter: 0);
  BookLocator? _lastPaceLocator;
  DateTime? _lastPaceAt;
  BookPageMetrics? _pageMetrics;
  bool _isLoading = true;
  Object? _error;
  int _generation = 0;

  // Loaded chapters, least recently needed first.
  // A map literal is a LinkedHashMap, so its keys run in insertion order.
  final _chapters = <int, List<QuarkDocumentBlock>>{};
  final _knownChapterCharacters = <int, int>{};
  final _failed = <int, Object>{};
  final _fetching = <int>{};
  (int, int)? _window;

  Timer? _saveTimer;
  Timer? _retryTimer;
  int _retryAttempt = 0;
  int _saveSeq = 0;
  bool _saving = false;
  bool _flushAfterSave = false;
  BookLocator? _pending;
  LocalReadingPlace? _pendingLocal;
  BookLocator? _saved;
  double _savedProgress = 0;
  bool _finished = false;
  bool _markingFinished = false;
  bool _askedNext = false;
  Book? _book;
  Book? _next;
  String? _deviceName;
  String? _deviceId;
  late final ReadingTimeTracker _readingTime;

  late ReaderSettings? _chosen = loadReaderSettings();
  late bool _tipsSeen = loadReaderTipsSeen();
  bool _tipsVisible = false;
  List<ReaderStyle> _savedStyles = const [];
  String? _activeStyleId;
  bool _savingStyle = false;
  Object? _styleError;
  Timer? _nightTimer;
  _Panel _panel = _Panel.none;

  // Where the reader is, as the view last said or a jump put them.
  BookLocator? _here;
  // Where each jump left from, the latest last, and where the latest landed.
  final _history = <BookLocator>[];
  BookLocator? _landing;
  List<String>? _chapterNames;
  Timer? _clockTimer;
  int _announcementSeq = 0;
  ({int id, String message})? _announcement;

  // The footnote open over the page, if any, and a sequence guarding async
  // fetches for cross-chapter notes.
  BookNote? _openNote;
  int _noteRequest = 0;

  // Ephemeral in-book search state (#4876).
  String _searchQuery = '';
  List<BookSearchHit> _searchHits = const [];
  String? _searchNextCursor;
  bool _isSearching = false;
  bool _isLoadingMoreSearch = false;
  bool _hasSearched = false;
  Object? _searchError;
  int? _activeSearchIndex;
  BookLocatorRange? _highlightedRange;
  int _searchGeneration = 0;
  Timer? _searchDebounceTimer;

  // Bookmarks and highlights (#4870), with re-anchoring and optimistic retries.
  final _anchors = <String, ResolvedHighlightAnchor>{};
  BookLocatorRange? _visibleRange;

  BookAutoAdvanceState _autoAdvanceState = BookAutoAdvanceState.idle;
  BookHyphenator? _hyphenator;
  String? _hyphenatorRequestedId;
  int _hyphenatorGeneration = 0;
  int? _autoAdvanceWpm;
  bool _autoAdvanceSpeedCustomized = false;
  bool _reducedMotion = false;
  Timer? _autoAdvanceTimer;
  DateTime? _autoAdvanceLastTickAt;
  Duration _turnDuration = Duration.zero;
  Duration _turnElapsed = Duration.zero;
  double _scrollStepAccumulatorPx = 0;
  bool _wakelockHeld = false;
  bool _readAloudAwake = false;
  // Whether a recent page turn keeps the screen awake (#4864).
  bool _screenAwake = false;
  Timer? _screenIdleTimer;
  ReaderRotationLock? _heldRotation;

  /// The device's own text size, as a multiple of the standard size. The
  /// page keeps it current; it sets where the text size starts until the
  /// person picks one.
  double systemTextScale = 1;

  /// The app's brightness, used to resolve High contrast's black-on-white or
  /// white-on-black page colors. The page keeps it current.
  Brightness appBrightness = Brightness.dark;

  /// The five shipped reading styles for [appBrightness].
  List<ReaderStyle> get builtInStyles =>
      ReaderStyle.builtIns(brightness: appBrightness);

  /// The account's saved reading styles (#4863).
  List<ReaderStyle> get savedStyles => List.unmodifiable(_savedStyles);

  /// Built-in reading styles followed by the account's saved styles.
  List<ReaderStyle> get allStyles => [...builtInStyles, ..._savedStyles];

  /// Whether another style can be saved under [ReaderStyle.maxSavedStyles].
  bool get canSaveMoreStyles =>
      _savedStyles.length < ReaderStyle.maxSavedStyles;

  /// Whether a style save, update, rename, or delete is currently in flight.
  bool get isSavingStyle => _savingStyle;

  /// The last error from updating or deleting a saved style, or null.
  Object? get styleError => _styleError;

  /// The picked style (even if edited), or a style that currently matches
  /// [readerSettings], or null when none does.
  ReaderStyle? get activeStyle {
    final styles = allStyles;
    final picked = _activeStyleId;
    if (picked != null) {
      for (final style in styles) {
        if (style.id == picked) return style;
      }
    }
    final current = readerSettings;
    for (final style in styles) {
      if (style.matches(current)) return style;
    }
    return null;
  }

  /// The id of [activeStyle], or null.
  String? get selectedStyleId => activeStyle?.id;

  /// Whether a control was changed since picking [activeStyle].
  bool get isActiveStyleEdited {
    final active = activeStyle;
    return active != null && !active.matches(readerSettings);
  }

  /// Whether [activeStyle] is a saved style with unsaved edits.
  bool get canUpdateActiveStyle {
    final active = activeStyle;
    return active != null && !active.isBuiltIn && isActiveStyleEdited;
  }

  /// Whether the "Text and page" panel is open.
  bool get settingsOpen => _panel == _Panel.settings;

  /// Whether the table of contents is open.
  bool get contentsOpen => _panel == _Panel.contents;

  /// The footnote or endnote open over the page, or null when none is.
  BookNote? get openNoteData => _openNote;

  /// Whether the first-time reading tips overlay is shown (#4916).
  bool get tipsVisible => _tipsVisible;

  /// Whether the in-book search panel is open.
  bool get searchOpen => _panel == _Panel.search;

  /// The current in-book search query.
  String get searchQuery => _searchQuery;

  /// Matches loaded so far for [searchQuery], in reading order.
  List<BookSearchHit> get searchHits => List.unmodifiable(_searchHits);

  /// Whether the initial page of in-book search results is loading.
  bool get isSearching => _isSearching;

  /// Whether an additional page of in-book search results is loading.
  bool get isLoadingMoreSearch => _isLoadingMoreSearch;

  /// Whether more search result pages remain on the server.
  bool get hasMoreSearch => _searchNextCursor != null;

  /// Whether a search has completed for the current query.
  bool get hasSearched => _hasSearched;

  /// What the latest search request failed with, or null.
  Object? get searchError => _searchError;

  /// Zero-based index of the currently active match in [searchHits], or null.
  int? get activeSearchIndex => _activeSearchIndex;

  /// Locator range of the active search match highlighted on the page, or null.
  BookLocatorRange? get highlightedRange => _highlightedRange;

  /// Whether the notebook panel is open (#4871).
  bool get notebookOpen => _panel == _Panel.notebook;

  /// How the person likes their books to look: what they picked, or the
  /// starting settings for [systemTextScale].
  ReaderSettings get readerSettings =>
      _chosen ?? ReaderSettings.startingAt(systemTextScale);

  /// Whether automatic hyphenation can run for this book and platform (#4858).
  BookHyphenationAvailability get hyphenationAvailability {
    if (!supportsSoftHyphenRendering) {
      return BookHyphenationAvailability.unsupportedPlatform;
    }
    final manifest = _manifest;
    if (manifest == null) return BookHyphenationAvailability.available;
    final resolved = resolveBookHyphenationLanguageId(
      manifest.language,
      deviceCountryCode: _deviceCountryCode,
    );
    return resolved == null
        ? BookHyphenationAvailability.unsupportedLanguage
        : BookHyphenationAvailability.available;
  }

  /// The active layout-time hyphenator when justified text, user preference,
  /// book language, and platform support are all satisfied; null otherwise.
  BookHyphenator? get activeHyphenator {
    if (!supportsSoftHyphenRendering) return null;
    if (readerSettings.textAlign != BookTextAlign.justify ||
        !readerSettings.hyphenate) {
      return null;
    }
    return _hyphenator;
  }

  /// The page style for [readerSettings].
  BookReaderStyle get readerStyle =>
      bookReaderStyleFor(readerSettings, hyphenator: activeHyphenator);

  /// The palette the page is drawn in now, out of [palettes]; null to match
  /// the app.
  QuarkReaderPalette? readerPalette(QuarkReaderPalettes palettes) =>
      readerSettings.paletteAt(clock(), palettes);

  /// Opens the "Text and page" panel, or closes it when it is open. Opening
  /// it loads every font's regular face for the Font section and refreshes
  /// the account's saved reading styles.
  void toggleSettings() {
    _toggle(_Panel.settings);
    if (!settingsOpen) return;
    for (final font in ReaderConfig.fonts) {
      unawaited(_loadFont(font, regularOnly: true));
    }
    unawaited(_fetchReaderStyles());
  }

  /// Closes the "Text and page" panel.
  void closeSettings() => _close(_Panel.settings);

  /// Opens the table of contents, or closes it when it is open.
  void toggleContents() => _toggle(_Panel.contents);

  /// Closes the table of contents.
  void closeContents() => _close(_Panel.contents);

  /// Shows the reading tips overlay again (for example from the Aa panel),
  /// closing any open panel or note so the whole reading surface is visible
  /// (#4916).
  void showReadingTips() {
    _panel = _Panel.none;
    _openNote = null;
    _noteRequest++;
    _tipsVisible = true;
    notifyListeners();
  }

  /// Dismisses the reading tips overlay and remembers on this device that they
  /// have been seen (#4916).
  void dismissReadingTips() {
    final changed = _tipsVisible || !_tipsSeen;
    _tipsVisible = false;
    _tipsSeen = true;
    if (changed) notifyListeners();
    unawaited(saveReaderTipsSeen(true));
  }

  /// Opens the in-book search panel, or closes it when it is open.
  void toggleSearch() => _toggle(_Panel.search);

  /// Opens the in-book search panel without toggling it closed.
  void openSearch() {
    if (_panel == _Panel.search) return;
    _panel = _Panel.search;
    _openNote = null;
    _noteRequest++;
    notifyListeners();
  }

  /// Closes the in-book search panel without forgetting loaded results or the
  /// active match.
  void closeSearch() => _close(_Panel.search);

  /// Updates the in-book search query and schedules a debounced search.
  ///
  /// Clearing or shortening the query below [BookReaderConfig.minSearchQuery]
  /// cancels any in-flight search and clears previous results.
  void setSearchQuery(String query) {
    _searchQuery = query;
    _searchDebounceTimer?.cancel();
    final trimmed = query.trim();
    if (trimmed.runes.length < BookReaderConfig.minSearchQuery) {
      _searchGeneration++;
      _resetSearchResults();
      notifyListeners();
      return;
    }
    notifyListeners();
    _searchDebounceTimer = Timer(
      searchDebounce,
      () => unawaited(_runSearch(trimmed)),
    );
  }

  /// Immediately searches for [query] (or the current [searchQuery]), canceling
  /// any pending debounce or in-flight search.
  Future<void> submitSearch([String? query]) {
    _searchDebounceTimer?.cancel();
    if (query != null) _searchQuery = query;
    return _runSearch(_searchQuery.trim());
  }

  /// Opens the in-book search panel pre-populated with [selectedText] and runs
  /// the search immediately (#4866, #4876).
  Future<void> searchForSelection(String selectedText) {
    _searchDebounceTimer?.cancel();
    var normalized = selectedText.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (normalized.runes.length > BookReaderConfig.maxSearchQuery) {
      normalized = String.fromCharCodes(
        normalized.runes.take(BookReaderConfig.maxSearchQuery),
      );
    }
    _panel = _Panel.search;
    _searchQuery = normalized;
    return _runSearch(normalized);
  }

  /// Loads the next page of search results when [hasMoreSearch] is true.
  Future<void> loadMoreSearchResults() async {
    final cursor = _searchNextCursor;
    if (cursor == null || _isSearching || _isLoadingMoreSearch) return;
    final searchGen = _searchGeneration;
    final bookGen = _generation;
    final trimmed = _clampedSearchQuery(_searchQuery);
    _isLoadingMoreSearch = true;
    _searchError = null;
    notifyListeners();
    try {
      String? next = cursor;
      List<BookSearchHit> added = const [];
      do {
        final page = await searchBook(
          path,
          trimmed,
          serial: serial,
          cursor: next,
        );
        if (searchGen != _searchGeneration || bookGen != _generation) return;
        added = _resolveHitChapters(page.hits);
        next = _nonEmptyCursor(page.nextCursor);
      } while (added.isEmpty && next != null);
      _searchHits = [..._searchHits, ...added];
      _searchNextCursor = next;
    } catch (e) {
      if (searchGen != _searchGeneration || bookGen != _generation) return;
      _searchError = e;
    } finally {
      if (searchGen == _searchGeneration && bookGen == _generation) {
        _isLoadingMoreSearch = false;
        notifyListeners();
      }
    }
  }

  /// Retries the failed search or pagination request.
  Future<void> retrySearch() => _searchHits.isNotEmpty && hasMoreSearch
      ? loadMoreSearchResults()
      : submitSearch();

  /// Closes the search panel, jumps to match [index], highlights it on the
  /// page, and records the reader's prior place for the "Back to…" chip.
  Future<void> selectSearchHit(int index) async {
    if (index < 0 || index >= _searchHits.length) return;
    _panel = _Panel.none;
    await _goToSearchHit(index);
  }

  /// Steps to the next match without reopening the search results panel,
  /// loading the next page if needed and wrapping from the last match to the
  /// first.
  Future<void> nextSearchMatch() async {
    if (_searchHits.isEmpty) return;
    final current = _activeSearchIndex;
    if (current == null) {
      await _goToSearchHit(0);
      return;
    }
    var next = current + 1;
    if (next >= _searchHits.length) {
      if (hasMoreSearch) {
        await loadMoreSearchResults();
        if (next >= _searchHits.length) next = 0;
      } else {
        next = 0;
      }
    }
    await _goToSearchHit(next);
  }

  /// Steps to the previous match without reopening the search results panel,
  /// wrapping from the first match to the last loaded match.
  Future<void> previousSearchMatch() async {
    if (_searchHits.isEmpty) return;
    final current = _activeSearchIndex;
    final prev = current == null || current <= 0
        ? _searchHits.length - 1
        : current - 1;
    await _goToSearchHit(prev);
  }

  /// Clears the search query, results, active highlight, and closes the search
  /// panel if open.
  void clearSearch() {
    _searchDebounceTimer?.cancel();
    _searchGeneration++;
    _searchQuery = '';
    _resetSearchResults();
    if (_panel == _Panel.search) _panel = _Panel.none;
    notifyListeners();
  }

  void _resetSearchResults() {
    _searchHits = const [];
    _searchNextCursor = null;
    _isSearching = false;
    _isLoadingMoreSearch = false;
    _hasSearched = false;
    _searchError = null;
    _activeSearchIndex = null;
    _highlightedRange = null;
  }

  Future<void> _runSearch(String trimmed) async {
    final searchGen = ++_searchGeneration;
    final bookGen = _generation;
    if (trimmed.runes.length < BookReaderConfig.minSearchQuery) {
      _resetSearchResults();
      notifyListeners();
      return;
    }
    final query = _clampedSearchQuery(trimmed);
    _resetSearchResults();
    _isSearching = true;
    notifyListeners();
    try {
      String? cursor;
      List<BookSearchHit> hits = const [];
      do {
        final page = await searchBook(
          path,
          query,
          serial: serial,
          cursor: cursor,
        );
        if (searchGen != _searchGeneration || bookGen != _generation) return;
        hits = _resolveHitChapters(page.hits);
        cursor = _nonEmptyCursor(page.nextCursor);
      } while (hits.isEmpty && cursor != null);
      _searchHits = hits;
      _searchNextCursor = cursor;
      _hasSearched = true;
    } catch (e) {
      if (searchGen != _searchGeneration || bookGen != _generation) return;
      _searchError = e;
    } finally {
      if (searchGen == _searchGeneration && bookGen == _generation) {
        _isSearching = false;
        notifyListeners();
      }
    }
  }

  Future<void> _goToSearchHit(int index) async {
    if (index < 0 || index >= _searchHits.length) return;
    final hit = _searchHits[index];
    if (hit.locator.chapter < 0 || hit.locator.chapter >= chapterCount) return;
    final generation = _generation;
    final searchGen = _searchGeneration;
    final recordOrigin = _activeSearchIndex == null || _history.isEmpty;
    final from = _here ?? _startLocator ?? _bookStart;
    final blocks = await _blocksFor(hit.locator.chapter);
    if (generation != _generation || searchGen != _searchGeneration) return;
    final range = _rangeForHit(hit, blocks);
    if (recordOrigin) {
      _history.add(from);
      if (_history.length > BookReaderConfig.keptJumps) _history.removeAt(0);
    }
    _activeSearchIndex = index;
    _highlightedRange = range;
    _landing = range.start;
    _here = range.start;
    view.jumpTo(range.start);
    notifyListeners();
  }

  List<BookSearchHit> _resolveHitChapters(List<BookSearchHit> hits) {
    final names = chapterNames;
    return [
      for (final hit in hits)
        if (hit.chapter.isEmpty && hit.locator.chapter < names.length)
          hit.copyWith(chapter: names[hit.locator.chapter])
        else
          hit,
    ];
  }

  static String? _nonEmptyCursor(String? cursor) =>
      cursor != null && cursor.isNotEmpty ? cursor : null;

  static String _clampedSearchQuery(String query) {
    final trimmed = query.trim();
    if (trimmed.runes.length <= BookReaderConfig.maxSearchQuery) return trimmed;
    return String.fromCharCodes(
      trimmed.runes.take(BookReaderConfig.maxSearchQuery),
    );
  }

  static BookLocatorRange _rangeForHit(
    BookSearchHit hit,
    List<QuarkDocumentBlock>? blocks,
  ) {
    final chapter = hit.locator.chapter;
    final blockIndex = hit.locator.block;
    var startOffset = hit.locator.offset;
    var endOffset = hit.locator.offset + math.max<int>(1, hit.length);
    if (blocks != null && blockIndex >= 0 && blockIndex < blocks.length) {
      final plain = _blockPlainText(blocks[blockIndex]);
      if (plain.isNotEmpty) {
        startOffset = BookSearchHit.utf16OffsetForRune(
          plain,
          hit.locator.offset,
        );
        endOffset = BookSearchHit.utf16OffsetForRune(
          plain,
          hit.locator.offset + hit.length,
        );
        if (endOffset < startOffset) endOffset = startOffset;
      }
    }
    return BookLocatorRange(
      start: BookLocator(
        chapter: chapter,
        block: blockIndex,
        offset: startOffset,
      ),
      end: BookLocator(chapter: chapter, block: blockIndex, offset: endOffset),
    );
  }

  static String _blockPlainText(QuarkDocumentBlock block) {
    final runs = switch (block) {
      QuarkDocumentParagraph(:final runs) ||
      QuarkDocumentHeading(:final runs) ||
      QuarkDocumentListItem(:final runs) => runs,
      _ => null,
    };
    if (runs == null || runs.isEmpty) return '';
    if (runs.length == 1) return runs.first.text;
    final buffer = StringBuffer();
    for (final run in runs) {
      buffer.write(run.text);
    }
    return buffer.toString();
  }

  /// Opens the notebook panel, or closes it when it is open (#4871).
  void toggleNotebook() => _toggle(_Panel.notebook);

  /// Closes the notebook panel (#4871).
  void closeNotebook() => _close(_Panel.notebook);

  // One panel at a time: opening one closes the other, and any open note.
  void _toggle(_Panel panel) {
    _panel = _panel == panel ? _Panel.none : panel;
    if (_panel != _Panel.none) {
      _openNote = null;
      _noteRequest++;
    }
    notifyListeners();
  }

  void _close(_Panel panel) {
    if (_panel != panel) return;
    _panel = _Panel.none;
    notifyListeners();
  }

  /// Sets the text size to step [step] of [ReaderConfig.textSizes].
  void setTextSizeStep(int step) => _choose(
    readerSettings.copyWith(
      textSize: ReaderConfig
          .textSizes[step.clamp(0, ReaderConfig.textSizes.length - 1)],
    ),
  );

  /// Sets the boldness to step [step] of [ReaderConfig.weights].
  void setWeightStep(int step) => _choose(
    readerSettings.copyWith(
      weight:
          ReaderConfig.weights[step.clamp(0, ReaderConfig.weights.length - 1)],
    ),
  );

  /// Sets the warm-light filter to step [step] of [ReaderConfig.warmthSteps]
  /// (#4861).
  void setWarmthStep(int step) => _choose(
    readerSettings.copyWith(
      warmth: ReaderConfig
          .warmthSteps[step.clamp(0, ReaderConfig.warmthSteps.length - 1)],
    ),
  );

  /// Sets the page color to the palette [id], [QuarkReaderPalette.customId],
  /// or null to match the app. Dark or Black also becomes the night color.
  void setPageColor(String? id) => _choose(
    readerSettings.copyWith(
      pageColor: () => id,
      nightColor: ReaderConfig.nightColors.contains(id) ? id : null,
    ),
  );

  /// Sets the page color of the person's own palette.
  void setCustomPage(Color color) =>
      _choose(readerSettings.copyWith(customPage: color));

  /// Sets the text color of the person's own palette.
  void setCustomText(Color color) =>
      _choose(readerSettings.copyWith(customText: color));

  /// Turns Dark at night on or off.
  void setDarkAtNight(bool on) =>
      _choose(readerSettings.copyWith(darkAtNight: on));

  /// Sets when the night starts.
  void setNightStart(TimeOfDay time) => _choose(
    readerSettings.copyWith(nightStart: time.hour * 60 + time.minute),
  );

  /// Sets when the night ends.
  void setNightEnd(TimeOfDay time) =>
      _choose(readerSettings.copyWith(nightEnd: time.hour * 60 + time.minute));

  /// Turns dimming pictures on dark pages on or off.
  void setDimPictures(bool on) =>
      _choose(readerSettings.copyWith(dimPictures: on));

  /// Sets the font books are drawn in. The page shows it at once and its
  /// bold and italic faces arrive as they load.
  void setFont(BookFont font) => _choose(readerSettings.copyWith(font: font));

  /// Updates the reading ruler settings (#4913).
  void setReadingRuler(ReadingRulerSettings readingRuler) =>
      _choose(readerSettings.copyWith(readingRuler: readingRuler));

  /// Sets the line height to step [step] of [ReaderConfig.lineHeights].
  void setLineHeightStep(int step) => _choose(
    readerSettings.copyWith(
      lineHeight: ReaderConfig
          .lineHeights[step.clamp(0, ReaderConfig.lineHeights.length - 1)],
    ),
  );

  /// Sets the side margin to step [step] of [ReaderConfig.sideMargins].
  void setSideMarginStep(int step) => _choose(
    readerSettings.copyWith(
      sideMargin: ReaderConfig
          .sideMargins[step.clamp(0, ReaderConfig.sideMargins.length - 1)],
    ),
  );

  /// Sets how paragraphs are separated: a gap or an indented first line.
  void setParagraphStyle(BookParagraphStyle style) =>
      _choose(readerSettings.copyWith(paragraphStyle: style));

  /// Sets the body text alignment: left or justified.
  void setTextAlign(BookTextAlign align) =>
      _choose(readerSettings.copyWith(textAlign: align));

  /// Turns automatic hyphenation of justified text on or off (#4858).
  void setHyphenate(bool value) =>
      _choose(readerSettings.copyWith(hyphenate: value));

  /// Sets the letter spacing to step [step] of [ReaderConfig.letterSpacings].
  void setLetterSpacingStep(int step) => _choose(
    readerSettings.copyWith(
      letterSpacing:
          ReaderConfig.letterSpacings[step.clamp(
            0,
            ReaderConfig.letterSpacings.length - 1,
          )],
    ),
  );

  /// Sets the word spacing to step [step] of [ReaderConfig.wordSpacings].
  void setWordSpacingStep(int step) => _choose(
    readerSettings.copyWith(
      wordSpacing: ReaderConfig
          .wordSpacings[step.clamp(0, ReaderConfig.wordSpacings.length - 1)],
    ),
  );

  /// Applies the built-in or saved style with [id] to this device's local
  /// [readerSettings].
  void applyStyle(String id) {
    final style = allStyles.where((s) => s.id == id).firstOrNull;
    if (style == null) return;
    _activeStyleId = style.id;
    _styleError = null;
    final next = style.applyTo(readerSettings);
    if (_chosen == next) {
      notifyListeners();
      return;
    }
    _choose(next);
  }

  /// Saves this device's current [readerSettings] as a new style on the
  /// account under [name]. Throws on duplicate name, limit reached, or save
  /// failure so the name dialog can show the message.
  Future<void> saveCurrentAsStyle(String name) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty) {
      throw const MessageException('Give this style a name.');
    }
    if (!canSaveMoreStyles) {
      throw const MessageException(
        'You can keep up to ${ReaderStyle.maxSavedStyles} saved styles.',
      );
    }
    if (_hasSavedStyleNamed(trimmed)) {
      throw const MessageException('A style with that name already exists.');
    }
    final created = ReaderStyle.fromSettings(
      id: _nextStyleId(),
      name: trimmed,
      settings: readerSettings,
    );
    _savingStyle = true;
    _styleError = null;
    notifyListeners();
    try {
      final saved = await saveReaderStyles([..._savedStyles, created]);
      if (isDisposed) return;
      _savedStyles = saved;
      _activeStyleId = created.id;
      _savingStyle = false;
      notifyListeners();
    } catch (_) {
      if (!isDisposed) {
        _savingStyle = false;
        notifyListeners();
      }
      rethrow;
    }
  }

  /// Updates the currently selected saved style on the account with this
  /// device's current [readerSettings].
  Future<void> updateActiveStyle() async {
    final active = activeStyle;
    if (active == null || active.isBuiltIn || !isActiveStyleEdited) return;
    final updated = ReaderStyle.fromSettings(
      id: active.id,
      name: active.name,
      settings: readerSettings,
    );
    final next = [
      for (final style in _savedStyles) style.id == active.id ? updated : style,
    ];
    _savingStyle = true;
    _styleError = null;
    notifyListeners();
    try {
      final saved = await saveReaderStyles(next);
      if (isDisposed) return;
      _savedStyles = saved;
      _savingStyle = false;
      notifyListeners();
    } catch (e) {
      if (isDisposed) return;
      _styleError = e;
      _savingStyle = false;
      notifyListeners();
    }
  }

  /// Renames the saved style [id] to [name] on the account. Throws on
  /// duplicate name or save failure so the name dialog can show the message.
  Future<void> renameStyle(String id, String name) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty) {
      throw const MessageException('Give this style a name.');
    }
    final existing = _savedStyles.where((s) => s.id == id).firstOrNull;
    if (existing == null || existing.name == trimmed) return;
    if (_hasSavedStyleNamed(trimmed, excludingId: id)) {
      throw const MessageException('A style with that name already exists.');
    }
    final next = [
      for (final style in _savedStyles)
        style.id == id ? style.renamed(trimmed) : style,
    ];
    _savingStyle = true;
    _styleError = null;
    notifyListeners();
    try {
      final saved = await saveReaderStyles(next);
      if (isDisposed) return;
      _savedStyles = saved;
      _savingStyle = false;
      notifyListeners();
    } catch (_) {
      if (!isDisposed) {
        _savingStyle = false;
        notifyListeners();
      }
      rethrow;
    }
  }

  /// Deletes the saved style [id] from the account, leaving this device's
  /// active [readerSettings] unchanged.
  Future<void> deleteStyle(String id) async {
    if (!_savedStyles.any((s) => s.id == id)) return;
    final next = [
      for (final style in _savedStyles)
        if (style.id != id) style,
    ];
    _savingStyle = true;
    _styleError = null;
    notifyListeners();
    try {
      final saved = await saveReaderStyles(next);
      if (isDisposed) return;
      _savedStyles = saved;
      if (_activeStyleId == id) _activeStyleId = null;
      _savingStyle = false;
      notifyListeners();
    } catch (e) {
      if (isDisposed) return;
      _styleError = e;
      _savingStyle = false;
      notifyListeners();
    }
  }

  bool _hasSavedStyleNamed(String trimmed, {String? excludingId}) {
    final target = trimmed.toLowerCase();
    return _savedStyles.any(
      (s) => s.id != excludingId && s.name.trim().toLowerCase() == target,
    );
  }

  String _nextStyleId() {
    final custom = generateStyleId?.call();
    if (custom != null && custom.isNotEmpty) return custom;
    var candidate = 'style-${clock().microsecondsSinceEpoch}';
    var suffix = 1;
    final used = {for (final s in allStyles) s.id};
    while (used.contains(candidate)) {
      candidate = 'style-${clock().microsecondsSinceEpoch}-${suffix++}';
    }
    return candidate;
  }

  Future<void> _fetchReaderStyles() async {
    try {
      final styles = await loadReaderStyles();
      if (isDisposed) return;
      _savedStyles = styles;
      notifyListeners();
    } catch (e) {
      debugPrint('Loading saved reading styles failed: $e');
    }
  }

  /// Chooses what the quiet reading progress footer shows (#4851).
  void setProgressDisplay(BookProgressDisplay display) =>
      _choose(readerSettings.copyWith(progressDisplay: display));

  /// Steps the reading progress footer to the next choice (#4851).
  void cycleProgressDisplay() =>
      setProgressDisplay(readerSettings.progressDisplay.next);

  /// Turns stopping hands-free auto-advance at chapter boundaries on or off
  /// (#4915).
  void setStopAtChapterEnd(bool stop) =>
      _choose(readerSettings.copyWith(stopAtChapterEnd: stop));

  /// Reads in pages or one long scroll (#4864). The view keeps the place;
  /// hands-free reading stops, since it moves differently in each.
  void setReadingMode(BookReadingMode mode) {
    if (mode == readingMode) return;
    stopAutoAdvance();
    _choose(readerSettings.copyWith(readingMode: mode));
  }

  /// Sets how pages move when they turn (#4864).
  void setPageAnimation(BookPageAnimation animation) =>
      _choose(readerSettings.copyWith(pageAnimation: animation));

  /// Sets which way a tap on each side of the page turns it (#4864).
  void setTapLayout(ReaderTapLayout layout) =>
      _choose(readerSettings.copyWith(tapLayout: layout));

  /// Turns paging with the volume buttons on or off (#4864).
  void setVolumeKeysTurnPages(bool on) =>
      _choose(readerSettings.copyWith(volumeKeysTurnPages: on));

  /// Turns keeping the screen on while reading on or off (#4864).
  void setKeepScreenOn(bool on) =>
      _choose(readerSettings.copyWith(keepScreenOn: on));

  /// Holds the screen upright, sideways, or lets it turn (#4864).
  void setRotationLock(ReaderRotationLock lock) =>
      _choose(readerSettings.copyWith(rotationLock: lock));

  /// Turns a page for a volume button when the person asked for it (#4864):
  /// volume down goes forward and volume up goes back. Returns whether the
  /// event was used, so the volume does not change as well; a held button
  /// turns one page.
  bool handleVolumeKey(KeyEvent event) {
    final key = event.logicalKey;
    final bool forward;
    if (key == LogicalKeyboardKey.audioVolumeDown) {
      forward = true;
    } else if (key == LogicalKeyboardKey.audioVolumeUp) {
      forward = false;
    } else {
      return false;
    }
    if (!hasVolumeKeys ||
        !readerSettings.volumeKeysTurnPages ||
        readingMode != BookReadingMode.paged ||
        _manifest == null ||
        _error != null) {
      return false;
    }
    if (event is KeyDownEvent) {
      forward ? view.nextPage() : view.previousPage();
    }
    return true;
  }

  /// Takes the screen's stay-awake lock and, with no page turn or scroll for
  /// [keepScreenOnIdleTimeout], lets it go (#4864).
  void _wakeScreen() {
    if (isDisposed || _manifest == null || !readerSettings.keepScreenOn) {
      return;
    }
    _screenAwake = true;
    _screenIdleTimer?.cancel();
    _screenIdleTimer = Timer(keepScreenOnIdleTimeout, () {
      _screenAwake = false;
      _updateWakelock();
    });
    _updateWakelock();
  }

  /// Applies what [readerSettings] asks of the device: the screen held one
  /// way, and the screen kept on or not (#4864).
  void _applyDeviceSettings() {
    if (_manifest == null) return;
    final lock = readerSettings.rotationLock;
    if (canLockRotation && lock != _heldRotation) {
      _heldRotation = lock;
      unawaited(
        setOrientations(switch (lock) {
          ReaderRotationLock.followDevice => const [],
          ReaderRotationLock.portrait => const [
            DeviceOrientation.portraitUp,
            DeviceOrientation.portraitDown,
          ],
          ReaderRotationLock.landscape => const [
            DeviceOrientation.landscapeLeft,
            DeviceOrientation.landscapeRight,
          ],
        }),
      );
    }
    if (readerSettings.keepScreenOn) {
      _wakeScreen();
    } else {
      _screenAwake = false;
      _screenIdleTimer?.cancel();
      _updateWakelock();
    }
  }

  /// Updates whether reduced motion is active on this device (#4915). Under
  /// reduced motion, scrolling mode steps one line at a time rather than
  /// gliding.
  void setReducedMotion(bool reduced) {
    if (_reducedMotion == reduced) return;
    _reducedMotion = reduced;
    if (!reduced) _scrollStepAccumulatorPx = 0;
  }

  /// Whether reduced motion is active for auto-advance behavior (#4915).
  bool get reducedMotion => _reducedMotion;

  /// Current state of hands-free auto-advance (#4915).
  BookAutoAdvanceState get autoAdvanceState => _autoAdvanceState;

  /// Whether hands-free auto-advance is active (running or paused) (#4915).
  bool get autoAdvanceActive => _autoAdvanceState != BookAutoAdvanceState.idle;

  /// Whether hands-free auto-advance is actively advancing (#4915).
  bool get autoAdvanceRunning =>
      _autoAdvanceState == BookAutoAdvanceState.running;

  /// Whether hands-free auto-advance is currently paused (#4915).
  bool get autoAdvancePaused =>
      _autoAdvanceState == BookAutoAdvanceState.paused;

  /// Active reading speed for hands-free auto-advance in words per minute
  /// (#4915). Starts from [paceEstimator] when enough samples exist, otherwise
  /// [BookReaderConfig.defaultAutoAdvanceWpm].
  int get autoAdvanceWpm => _autoAdvanceWpm ?? _initialAutoAdvanceWpm();

  /// Whether auto-advance speed can be decreased further (#4915).
  bool get canSlowDownAutoAdvance =>
      autoAdvanceWpm > BookReaderConfig.minAutoAdvanceWpm;

  /// Whether auto-advance speed can be increased further (#4915).
  bool get canSpeedUpAutoAdvance =>
      autoAdvanceWpm < BookReaderConfig.maxAutoAdvanceWpm;

  /// Total reading time computed for the current page in paged mode (#4915).
  Duration get autoAdvanceTurnDuration =>
      autoAdvanceActive ? _turnDuration : turnDurationForCurrentPage();

  /// Time remaining before the current page turns automatically (#4915).
  Duration get autoAdvanceRemaining {
    final remaining = autoAdvanceTurnDuration - _turnElapsed;
    return remaining.isNegative ? Duration.zero : remaining;
  }

  /// Fraction of the current page's auto-turn countdown elapsed, from 0 to 1
  /// (#4915).
  double get autoAdvanceProgress {
    if (!autoAdvanceActive || _turnDuration <= Duration.zero) return 0;
    return (_turnElapsed.inMicroseconds / _turnDuration.inMicroseconds).clamp(
      0.0,
      1.0,
    );
  }

  /// Vertical height of one line of text in logical pixels for the current
  /// reader style, used for reduced-motion line stepping in scrolling mode
  /// (#4915).
  double get scrollLineHeight => readerStyle.fontSize * readerStyle.lineHeight;

  /// Smooth vertical scroll speed in logical pixels per second at
  /// [wordsPerMinute] for the current reader style (#4915).
  double scrollPixelsPerSecondFor(int wordsPerMinute) {
    final wpm = wordsPerMinute.clamp(
      BookReaderConfig.minAutoAdvanceWpm,
      BookReaderConfig.maxAutoAdvanceWpm,
    );
    final charsPerSecond = (wpm * BookReaderConfig.charactersPerWord) / 60.0;
    final linesPerSecond =
        charsPerSecond / BookReaderConfig.scrollCharactersPerLine;
    return linesPerSecond * scrollLineHeight;
  }

  /// Computes how long to wait on a page of [wordCount] words at
  /// [wordsPerMinute] words per minute before turning (#4915).
  static Duration turnDurationForWords({
    required int wordCount,
    required int wordsPerMinute,
  }) {
    final wpm = wordsPerMinute.clamp(
      BookReaderConfig.minAutoAdvanceWpm,
      BookReaderConfig.maxAutoAdvanceWpm,
    );
    if (wordCount <= 0) return BookReaderConfig.minAutoAdvanceTurnDuration;
    final millis = ((wordCount / wpm) * Duration.millisecondsPerMinute).round();
    final computed = Duration(milliseconds: millis);
    return computed < BookReaderConfig.minAutoAdvanceTurnDuration
        ? BookReaderConfig.minAutoAdvanceTurnDuration
        : computed;
  }

  /// Computes the turn duration for the currently visible page at
  /// [autoAdvanceWpm] (#4915).
  Duration turnDurationForCurrentPage() => turnDurationForWords(
    wordCount:
        _pageMetrics?.currentPageWords ?? BookReaderConfig.defaultWordsPerPage,
    wordsPerMinute: autoAdvanceWpm,
  );

  int _initialAutoAdvanceWpm() {
    if (!paceEstimator.hasEnoughData) {
      return BookReaderConfig.defaultAutoAdvanceWpm;
    }
    final measured =
        (paceEstimator.charactersPerMinute / BookReaderConfig.charactersPerWord)
            .round();
    return measured.clamp(
      BookReaderConfig.minAutoAdvanceWpm,
      BookReaderConfig.maxAutoAdvanceWpm,
    );
  }

  bool get _isAtChapterEnd => _pageMetrics?.isLastPageInChapter ?? false;

  bool get _isAtBookEnd {
    final metrics = _pageMetrics;
    if (_manifest == null || chapterCount <= 0 || metrics == null) return false;
    return metrics.chapter >= chapterCount - 1 && metrics.isLastPageInChapter;
  }

  /// Holds the stay-awake lock while hands-free reading or Read Aloud runs, or
  /// a recent page turn keeps the screen on.
  void _updateWakelock() =>
      _setWakelock(autoAdvanceRunning || _readAloudAwake || _screenAwake);

  /// Updates whether Read Aloud holds the stay-awake screen wakelock (#4912).
  void setReadAloudAwake(bool awake) {
    if (_readAloudAwake == awake) return;
    _readAloudAwake = awake;
    _updateWakelock();
  }

  /// The book's BCP-47 language tag from its manifest metadata, or empty.
  String get bookLanguage => _manifest?.language ?? '';

  /// Records a spoken Read Aloud place and optionally flushes it immediately
  /// (on pause, stop, sleep timer end, or app background) (#4912).
  void saveReadAloudPosition(BookLocator locator, {bool flushNow = false}) {
    savePosition(locator);
    if (flushNow) unawaited(flush());
  }

  void _setWakelock(bool enable) {
    if (_wakelockHeld == enable) return;
    _wakelockHeld = enable;
    keepScreenOn(enable);
  }

  void _startAutoAdvanceTimer() {
    _autoAdvanceTimer?.cancel();
    _autoAdvanceTimer = Timer.periodic(
      BookReaderConfig.autoAdvanceTickInterval,
      (_) => _onAutoAdvanceTick(),
    );
  }

  void _stopAutoAdvanceTimer() {
    _autoAdvanceTimer?.cancel();
    _autoAdvanceTimer = null;
  }

  /// Starts hands-free auto-advance (auto page turn in paged mode, auto-scroll
  /// in scrolling mode) and acquires the screen wakelock (#4915).
  void startAutoAdvance() {
    if (_manifest == null ||
        chapterCount <= 0 ||
        refusal != null ||
        _error != null) {
      return;
    }
    if (_autoAdvanceState == BookAutoAdvanceState.running) return;
    if (_autoAdvanceState == BookAutoAdvanceState.paused) {
      resumeAutoAdvance();
      return;
    }
    _panel = _Panel.none;
    if (!_autoAdvanceSpeedCustomized) {
      _autoAdvanceWpm = _initialAutoAdvanceWpm();
    }
    _autoAdvanceState = BookAutoAdvanceState.running;
    _turnDuration = turnDurationForCurrentPage();
    _turnElapsed = Duration.zero;
    _scrollStepAccumulatorPx = 0;
    _autoAdvanceLastTickAt = clock();
    _updateWakelock();
    _startAutoAdvanceTimer();
    notifyListeners();
  }

  /// Pauses active auto-advance without leaving hands-free mode, releasing the
  /// screen wakelock (#4915).
  void pauseAutoAdvance() {
    if (_autoAdvanceState != BookAutoAdvanceState.running) return;
    final now = clock();
    final last = _autoAdvanceLastTickAt;
    if (last != null) {
      final delta = now.difference(last);
      if (delta > Duration.zero) {
        if (readingMode == BookReadingMode.paged) {
          _turnElapsed += delta;
          if (_turnDuration > Duration.zero && _turnElapsed > _turnDuration) {
            _turnElapsed = _turnDuration;
          }
        } else if (_reducedMotion) {
          final dtSeconds =
              delta.inMicroseconds / Duration.microsecondsPerSecond;
          _scrollStepAccumulatorPx +=
              scrollPixelsPerSecondFor(autoAdvanceWpm) * dtSeconds;
        }
      }
    }
    _stopAutoAdvanceTimer();
    _autoAdvanceLastTickAt = null;
    _autoAdvanceState = BookAutoAdvanceState.paused;
    _updateWakelock();
    notifyListeners();
  }

  /// Resumes paused auto-advance and re-acquires the screen wakelock (#4915).
  void resumeAutoAdvance() {
    if (_autoAdvanceState != BookAutoAdvanceState.paused) return;
    _autoAdvanceState = BookAutoAdvanceState.running;
    _autoAdvanceLastTickAt = clock();
    _updateWakelock();
    _startAutoAdvanceTimer();
    notifyListeners();
  }

  /// Toggles between running and paused while auto-advance is active (#4915).
  void toggleAutoAdvancePause() {
    if (_autoAdvanceState == BookAutoAdvanceState.running) {
      pauseAutoAdvance();
    } else if (_autoAdvanceState == BookAutoAdvanceState.paused) {
      resumeAutoAdvance();
    }
  }

  /// Starts auto-advance when idle, or stops it when running or paused (#4915).
  void toggleAutoAdvance() {
    if (autoAdvanceActive) {
      stopAutoAdvance();
    } else {
      startAutoAdvance();
    }
  }

  /// Stops auto-advance completely, clears countdown state, and releases the
  /// screen wakelock (#4915).
  void stopAutoAdvance() {
    if (_autoAdvanceState == BookAutoAdvanceState.idle) return;
    _stopAutoAdvanceTimer();
    _autoAdvanceLastTickAt = null;
    _autoAdvanceState = BookAutoAdvanceState.idle;
    _turnDuration = Duration.zero;
    _turnElapsed = Duration.zero;
    _scrollStepAccumulatorPx = 0;
    _updateWakelock();
    notifyListeners();
  }

  /// Increases auto-advance speed by [BookReaderConfig.autoAdvanceWpmStep],
  /// clamped to [BookReaderConfig.maxAutoAdvanceWpm] (#4915).
  void fasterAutoAdvance() =>
      setAutoAdvanceWpm(autoAdvanceWpm + BookReaderConfig.autoAdvanceWpmStep);

  /// Decreases auto-advance speed by [BookReaderConfig.autoAdvanceWpmStep],
  /// clamped to [BookReaderConfig.minAutoAdvanceWpm] (#4915).
  void slowerAutoAdvance() =>
      setAutoAdvanceWpm(autoAdvanceWpm - BookReaderConfig.autoAdvanceWpmStep);

  /// Sets auto-advance reading speed to [wpm], clamped within the configured
  /// range (#4915).
  void setAutoAdvanceWpm(int wpm) {
    final clamped = wpm.clamp(
      BookReaderConfig.minAutoAdvanceWpm,
      BookReaderConfig.maxAutoAdvanceWpm,
    );
    if (_autoAdvanceWpm == clamped && _autoAdvanceSpeedCustomized) return;
    final prevFraction = autoAdvanceProgress;
    _autoAdvanceWpm = clamped;
    _autoAdvanceSpeedCustomized = true;
    if (autoAdvanceActive && readingMode == BookReadingMode.paged) {
      _turnDuration = turnDurationForCurrentPage();
      _turnElapsed = Duration(
        microseconds: (_turnDuration.inMicroseconds * prevFraction).round(),
      );
      if (_autoAdvanceState == BookAutoAdvanceState.running) {
        _autoAdvanceLastTickAt = clock();
      }
    }
    notifyListeners();
  }

  void _onAutoAdvanceTick() {
    if (_autoAdvanceState != BookAutoAdvanceState.running) return;
    final now = clock();
    final last = _autoAdvanceLastTickAt ?? now;
    _autoAdvanceLastTickAt = now;
    final delta = now.difference(last);
    if (delta <= Duration.zero) return;

    if (readingMode == BookReadingMode.paged) {
      _tickPaged(delta);
    } else {
      _tickScroll(delta);
    }
  }

  void _tickPaged(Duration delta) {
    if (_turnDuration <= Duration.zero) {
      _turnDuration = turnDurationForCurrentPage();
    }
    _turnElapsed += delta;
    if (_turnElapsed < _turnDuration) {
      notifyListeners();
      return;
    }

    if (_isAtBookEnd) {
      stopAutoAdvance();
      return;
    }
    if (readerSettings.stopAtChapterEnd && _isAtChapterEnd) {
      stopAutoAdvance();
      return;
    }

    _turnElapsed = Duration.zero;
    view.nextPage();
    _turnDuration = turnDurationForCurrentPage();
    _autoAdvanceLastTickAt = clock();
    notifyListeners();
  }

  void _tickScroll(Duration delta) {
    final dtSeconds = delta.inMicroseconds / Duration.microsecondsPerSecond;
    final deltaPx = scrollPixelsPerSecondFor(autoAdvanceWpm) * dtSeconds;
    if (deltaPx <= 0) return;

    final double stepPx;
    if (_reducedMotion) {
      _scrollStepAccumulatorPx += deltaPx;
      final lineHeight = scrollLineHeight;
      if (lineHeight <= 0 || _scrollStepAccumulatorPx < lineHeight) return;
      final lines = (_scrollStepAccumulatorPx / lineHeight).floor();
      _scrollStepAccumulatorPx -= lines * lineHeight;
      stepPx = lines * lineHeight;
    } else {
      stepPx = deltaPx;
    }

    final status = view.scrollBy(stepPx);
    if (status == BookScrollStepStatus.reachedBookEnd) {
      stopAutoAdvance();
    } else if (status == BookScrollStepStatus.reachedChapterEnd &&
        readerSettings.stopAtChapterEnd) {
      stopAutoAdvance();
    }
  }

  /// Forgets what the person picked, so the page looks as it did the first
  /// time: the default font and boldness, and the text size of
  /// [systemTextScale].
  void resetReaderSettings() {
    final mode = readingMode;
    _chosen = null;
    if (readingMode != mode) stopAutoAdvance();
    _applyDeviceSettings();
    _activeStyleId = null;
    _styleError = null;
    _autoAdvanceSpeedCustomized = false;
    if (!autoAdvanceActive) {
      _autoAdvanceWpm = null;
    }
    _scheduleNight();
    _scheduleClock();
    _syncHyphenator();
    notifyListeners();
    unawaited(saveReaderSettings(null));
    unawaited(_loadFont(readerSettings.font));
  }

  void _choose(ReaderSettings settings) {
    if (_chosen == settings) return;
    _chosen = settings;
    _applyDeviceSettings();
    _scheduleNight();
    _scheduleClock();
    _syncHyphenator();
    notifyListeners();
    unawaited(saveReaderSettings(settings));
    unawaited(_loadFont(settings.font));
  }

  /// Lazily loads the book's hyphenation dictionary only when automatic
  /// hyphenation is active (justified text + switch on + supported language +
  /// supported platform), leaving startup and left-aligned reading at zero
  /// asset cost (#4858).
  void _syncHyphenator() {
    if (!supportsSoftHyphenRendering) return;
    if (readerSettings.textAlign != BookTextAlign.justify ||
        !readerSettings.hyphenate) {
      return;
    }
    final tag = _manifest?.language ?? '';
    final resolvedId = resolveBookHyphenationLanguageId(
      tag,
      deviceCountryCode: _deviceCountryCode,
    );
    if (resolvedId == null) {
      _hyphenator = null;
      _hyphenatorRequestedId = null;
      return;
    }
    if (_hyphenator?.languageId == resolvedId ||
        _hyphenatorRequestedId == resolvedId) {
      return;
    }
    _hyphenatorRequestedId = resolvedId;
    final gen = ++_hyphenatorGeneration;
    unawaited(_loadHyphenatorFor(tag, resolvedId, gen));
  }

  Future<void> _loadHyphenatorFor(
    String tag,
    String resolvedId,
    int gen,
  ) async {
    try {
      final loaded = await loadHyphenator(
        tag,
        deviceCountryCode: _deviceCountryCode,
      );
      if (gen != _hyphenatorGeneration || isDisposed) return;
      _hyphenator = loaded;
      notifyListeners();
    } catch (e) {
      if (gen == _hyphenatorGeneration) {
        _hyphenatorRequestedId = null;
      }
      debugPrint(
        '[book_reader_controller.dart] hyphenation load ($resolvedId) error: $e',
      );
    }
  }

  /// Wakes the page when the night next starts or ends, then again after.
  void _scheduleNight() {
    _nightTimer?.cancel();
    final now = clock();
    final next = readerSettings.nextChangeAfter(now);
    if (next == null) return;
    _nightTimer = Timer(next.difference(now), () {
      _scheduleNight();
      notifyListeners();
    });
  }

  // A font that will not load leaves its text in a stand-in font, which is
  // still readable, so the failure goes no further.
  Future<void> _loadFont(BookFont font, {bool regularOnly = false}) =>
      loadFont(font, regularOnly: regularOnly).catchError((Object _) {});

  /// Wakes the footer at the next whole minute while the clock choice is
  /// active, then again each minute after.
  void _scheduleClock() {
    _clockTimer?.cancel();
    _clockTimer = null;
    if (readerSettings.progressDisplay != BookProgressDisplay.clock) return;
    final now = clock();
    final nextMinute = DateTime(
      now.year,
      now.month,
      now.day,
      now.hour,
      now.minute + 1,
    );
    final delay = nextMinute.difference(now);
    _clockTimer = Timer(
      delay.isNegative || delay == Duration.zero
          ? const Duration(minutes: 1)
          : delay,
      () {
        _scheduleClock();
        notifyListeners();
      },
    );
  }

  /// The book's manifest, once read.
  BookManifest? get manifest => _manifest;

  /// The title to show: the book's own, or its file name without the
  /// extension when it names none.
  String get title {
    final own = _manifest?.title ?? '';
    if (own.isNotEmpty) return own;
    final name = path.split('/').last;
    final dot = name.lastIndexOf('.');
    return dot > 0 ? name.substring(0, dot) : name;
  }

  /// The book's authors from its manifest or library metadata.
  List<String> get authors {
    final fromManifest = _manifest?.authors ?? const <String>[];
    if (fromManifest.isNotEmpty) return fromManifest;
    return _book?.authors ?? const <String>[];
  }

  /// Why the book's pages cannot be shown, or null when they can: what the
  /// manifest says, or a book the Quark would not open at all, such as a
  /// damaged one.
  BookRefusalCode? get refusal => switch (_error) {
    final BookRefusal refused => refused.code,
    _ => _manifest?.unreadable,
  };

  /// Where the reader opens: their saved place, or null for the start.
  BookLocator? get startLocator => _startLocator;

  /// Quiet notice when the book opened at a newer place saved on a different
  /// device, or null otherwise.
  ReadingResumeNotice? get resumeNotice => _resumeNotice;

  /// Whether a locally recorded reading place is still waiting to sync to the
  /// Quark.
  bool get hasPendingSync => _pending != null;

  /// Whether this book is marked finished for the signed-in reader (#4978).
  bool get finished => _finished;

  /// Whether a manual **Mark as finished** call is currently in flight.
  bool get isMarkingFinished => _markingFinished;

  /// Whether the book is still being opened.
  bool get isLoading => _isLoading;

  /// What opening the book failed with, null once it has worked. The page
  /// turns it into a sentence.
  Object? get error => _error;

  /// This book as the library lists it, once the end of the book asked for
  /// [next]; null before, or when the library does not have it.
  Book? get book => _book;

  /// The next book in this one's series, once the reader is near the end;
  /// null when there is none.
  Book? get next => _next;

  /// The number of chapters in reading order; 0 until the manifest is read.
  int get chapterCount => _manifest?.chapterCount ?? 0;

  /// The blocks of the chapter at [index], or null while it is not loaded.
  List<QuarkDocumentBlock>? blocksOf(int index) => _chapters[index];

  /// What loading the chapter at [index] failed with, or null.
  Object? chapterError(int index) => _failed[index];

  /// The book's table of contents; empty when it has none.
  List<BookContentsEntry> get contents => _manifest?.contents ?? const [];

  /// The chapter the reader is in.
  int get currentChapter => (_here ?? _startLocator)?.chapter ?? 0;

  /// Where the reader currently sits in the book.
  BookLocator get currentLocator => _here ?? _startLocator ?? _currentLocator;

  /// How far through the book the reader is, from 0 to 1.
  double get progress => progressAt(currentLocator);

  static const _bookStart = BookLocator(chapter: 0);

  /// The last highlight color the reader chose, defaulting to yellow.
  BookHighlightColor get lastHighlightColor => readerSettings.highlightColor;

  /// Marks formatted for `QuarkBookNotebook` and Markdown export (#4871), in
  /// reading order with chapter headings and unanchored notices.
  List<BookNotebookEntry> get notebookEntries {
    final names = chapterNames;
    return [
      for (final annotation in annotations)
        _notebookEntryFor(annotation, names),
    ];
  }

  @override
  String get notebookMarkdown => buildBookNotebookMarkdown(
    title: title,
    authors: authors,
    entries: notebookEntries,
  );

  /// The filename `<book title> - notes.md` used when saving to Files (#4871).
  @override
  String get notebookFileName => bookNotebookFileName(title);

  /// Highlights ready to be drawn by `QuarkBookView` (anchored, re-anchored,
  /// or pending chapter load).
  List<BookHighlight> get highlights => [
    for (final annotation in annotations)
      if (annotation.kind == ReadingAnnotationKind.highlight)
        ?_highlightFor(annotation),
  ];

  /// Bookmark locators ready to be drawn by `QuarkBookView`, each where its
  /// text is in this edition of the book (#5447). One whose text is gone from
  /// the edition is left out.
  List<BookLocator> get bookmarks => [
    for (final annotation in annotations)
      if (annotation.kind == ReadingAnnotationKind.bookmark)
        ?_bookmarkLocator(annotation),
  ];

  /// Bookmarks and highlights whose excerpts could not be found in this
  /// edition of the book, kept rather than silently dropped so the notebook
  /// can list them.
  List<ReadingAnnotation> get unanchoredAnnotations => [
    for (final annotation in annotations)
      if (anchorStatusOf(annotation.id) == AnnotationAnchorStatus.unanchored)
        annotation,
  ];

  /// Anchor resolution state for the annotation with [id].
  AnnotationAnchorStatus anchorStatusOf(String id) =>
      _anchors[id]?.status ?? AnnotationAnchorStatus.pending;

  /// The visible locator range last reported by `QuarkBookView`, or null before
  /// the first layout.
  BookLocatorRange? get visibleRange => _visibleRange;

  /// The bookmark on the currently visible page, or null if the current page is
  /// not bookmarked.
  ReadingAnnotation? get currentPageBookmark {
    final range = _visibleRange;
    final here = currentLocator;
    for (final annotation in annotations) {
      if (annotation.kind != ReadingAnnotationKind.bookmark) continue;
      final loc = _bookmarkLocator(annotation);
      if (loc == null) continue;
      if (range != null) {
        if (range.contains(loc)) return annotation;
      } else if (loc.chapter == here.chapter && loc.block == here.block) {
        return annotation;
      }
    }
    return null;
  }

  /// Whether the currently visible page carries a bookmark.
  bool get isCurrentPageBookmarked => currentPageBookmark != null;

  /// Records the locator range currently visible on screen so
  /// [isCurrentPageBookmarked] matches the rendered page.
  void setVisibleRange(BookLocatorRange range) {
    if (_visibleRange == range) return;
    final wasBookmarked = isCurrentPageBookmarked;
    _visibleRange = range;
    if (isCurrentPageBookmarked != wasBookmarked) notifyListeners();
  }

  /// Where the bookmark [annotation] is drawn, or null when its locator is
  /// unreadable or its text is gone from this edition.
  BookLocator? _bookmarkLocator(ReadingAnnotation annotation) =>
      _isUnanchored(annotation) ? null : _effectiveStartLocator(annotation);

  BookHighlight? _highlightFor(ReadingAnnotation annotation) {
    final anchor = _anchors[annotation.id];
    if (anchor != null) {
      if (anchor.status == AnnotationAnchorStatus.unanchored) return null;
      final range = anchor.range;
      if (range == null) return null;
      return BookHighlight(
        id: annotation.id,
        range: range,
        color: annotation.color,
        note: annotation.note,
        text: annotation.excerpt,
      );
    }
    final range = annotation.bookLocatorRange;
    if (range == null) return null;
    return BookHighlight(
      id: annotation.id,
      range: range,
      color: annotation.color,
      note: annotation.note,
      text: annotation.excerpt,
    );
  }

  /// Bookmarks the current page, or removes the mark if this page is already
  /// bookmarked (#4870).
  Future<void> toggleBookmark() async {
    final existing = currentPageBookmark;
    if (existing != null) {
      await removeAnnotation(existing.id);
      return;
    }
    final loc = _visibleRange?.start ?? currentLocator;
    final excerpt = bookmarkExcerptAt(_chapters[loc.chapter], loc);
    final now = clock().toUtc();
    final created = ReadingAnnotation(
      id: generateId(),
      deviceSerial: serial ?? '',
      relPath: path,
      kind: ReadingAnnotationKind.bookmark,
      startLocator: ReadingState.encodeBookLocator(loc),
      progress: progressAt(loc),
      excerpt: excerpt,
      createdAt: now,
      updatedAt: now,
    );
    await saveAnnotationOptimistic(
      created,
      previous: null,
      failureAction: 'save your bookmark',
    );
  }

  /// Highlights [selection] immediately in [color] (or [lastHighlightColor])
  /// with an optional [note], retrying automatically if saving fails (#4870).
  Future<ReadingAnnotation?> addHighlight(
    BookSelection selection, {
    BookHighlightColor? color,
    String note = '',
  }) async {
    final picked = color ?? lastHighlightColor;
    if (color != null && color != readerSettings.highlightColor) {
      _choose(readerSettings.copyWith(highlightColor: color));
    }
    final trimmedNote = clampAnnotationRunes(
      note.trim(),
      ReadingAnnotation.maxNoteChars,
    );
    final now = clock().toUtc();
    final created = ReadingAnnotation(
      id: generateId(),
      deviceSerial: serial ?? '',
      relPath: path,
      kind: ReadingAnnotationKind.highlight,
      startLocator: ReadingState.encodeBookLocator(selection.range.start),
      endLocator: ReadingState.encodeBookLocator(selection.range.end),
      progress: progressAt(selection.range.start),
      excerpt: clampAnnotationRunes(
        selection.text,
        ReadingAnnotation.maxExcerptChars,
      ),
      note: trimmedNote,
      color: picked,
      createdAt: now,
      updatedAt: now,
    );
    final ok = await saveAnnotationOptimistic(
      created,
      previous: null,
      failureAction: trimmedNote.isNotEmpty
          ? 'save your note'
          : 'save your highlight',
    );
    return ok ? findAnnotation(created.id) ?? created : null;
  }

  /// Changes the color of highlight [id] to [color] and remembers [color] for
  /// future highlights (#4870).
  Future<void> recolorHighlight(String id, BookHighlightColor color) async {
    if (color != readerSettings.highlightColor) {
      _choose(readerSettings.copyWith(highlightColor: color));
    }
    await saveHighlightColor(id, color);
  }

  /// Sets or clears the note on highlight [id] (#4870).
  Future<void> updateHighlightNote(String id, String note) =>
      updateAnnotationNote(id, note);

  /// Jumps to annotation [id] from the notebook, closing the panel and pushing
  /// the current location onto the back-chip history (#4871).
  ///
  /// Does nothing if [id] is unknown or unanchored in this edition.
  Future<void> goToAnnotation(String id) async {
    final annotation = findAnnotation(id);
    if (annotation == null) return;
    if (_isUnanchored(annotation)) return;
    final target = _effectiveStartLocator(annotation);
    if (target == null ||
        target.chapter < 0 ||
        target.chapter >= chapterCount) {
      return;
    }
    _close(_Panel.notebook);
    await _jump(() async {
      await _blocksFor(target.chapter);
      return _anchors[id]?.range?.start ?? target;
    });
  }

  @override
  int compareAnnotations(ReadingAnnotation a, ReadingAnnotation b) {
    final aLoc = a.startBookLocator;
    final bLoc = b.startBookLocator;
    if (aLoc != null && bLoc != null) {
      final byLoc = aLoc.compareTo(bLoc);
      if (byLoc != 0) return byLoc;
    }
    final byProgress = a.progress.compareTo(b.progress);
    if (byProgress != 0) return byProgress;
    final aTime = a.createdAt;
    final bTime = b.createdAt;
    if (aTime != null && bTime != null) return aTime.compareTo(bTime);
    return a.id.compareTo(b.id);
  }

  BookLocator? _effectiveStartLocator(ReadingAnnotation annotation) =>
      _anchors[annotation.id]?.range?.start ?? annotation.startBookLocator;

  bool _isUnanchored(ReadingAnnotation annotation) {
    if (anchorStatusOf(annotation.id) == AnnotationAnchorStatus.unanchored) {
      return true;
    }
    if (annotation.kind == ReadingAnnotationKind.highlight) return false;
    final loc = annotation.startBookLocator;
    if (loc == null) return true;
    final count = _manifest?.chapterCount;
    return count != null && (loc.chapter < 0 || loc.chapter >= count);
  }

  BookNotebookEntry _notebookEntryFor(
    ReadingAnnotation annotation,
    List<String> names,
  ) {
    final loc = _effectiveStartLocator(annotation);
    final chapterTitle =
        loc != null && loc.chapter >= 0 && loc.chapter < names.length
        ? names[loc.chapter]
        : loc != null && loc.chapter >= 0
        ? 'Chapter ${loc.chapter + 1}'
        : 'Marks';
    final unanchored = _isUnanchored(annotation);
    return BookNotebookEntry(
      id: annotation.id,
      kind: annotation.kind == ReadingAnnotationKind.bookmark
          ? BookNotebookEntryKind.bookmark
          : BookNotebookEntryKind.highlight,
      chapterTitle: chapterTitle,
      excerpt: annotation.excerpt,
      note: annotation.note,
      color: annotation.kind == ReadingAnnotationKind.highlight
          ? annotation.color
          : null,
      locationLabel: unanchored
          ? null
          : '${(annotation.progress * 100).round()}%',
      unanchoredLabel: unanchored
          ? ResolvedHighlightAnchor.notFoundLabel
          : null,
    );
  }

  @override
  int get annotationGeneration => _generation;

  @override
  void onAnnotationStored(ReadingAnnotation annotation) =>
      _resolveAnchorFor(annotation);

  @override
  void onAnnotationRemoved(String id) => _anchors.remove(id);

  @override
  void onAnnotationsReplaced() => _resolveAllAnchors();

  void _resolveAllAnchors() {
    _anchors.clear();
    for (final annotation in annotations) {
      _resolveAnchorFor(annotation);
    }
  }

  void _resolveAnchorFor(ReadingAnnotation annotation) {
    final resolve = annotation.kind == ReadingAnnotationKind.bookmark
        ? resolveBookmarkAnchor
        : resolveHighlightAnchor;
    _anchors[annotation.id] = resolve(
      annotation,
      _chapters,
      chapterCount: _manifest?.chapterCount,
    );
  }

  /// Where each chapter starts, from 0 to 1, measured in the chapters'
  /// sizes; evenly spaced when the book gives no sizes.
  List<double> get chapterStarts {
    final sizes = _manifest?.chapterSizes ?? const <int>[];
    final total = sizes.fold<int>(0, (sum, size) => sum + size);
    final starts = <double>[];
    var before = 0;
    for (final (index, size) in sizes.indexed) {
      starts.add(total <= 0 ? index / sizes.length : before / total);
      before += size;
    }
    return starts;
  }

  /// A name for each chapter, for the scrubber and the way back: the title
  /// of the contents entry it falls under, "Beginning" before the first
  /// entry, and "Chapter n" in a book without contents.
  List<String> get chapterNames => _chapterNames ??= () {
    final flat = BookContentsEntry.flatten(contents);
    return [
      for (var chapter = 0; chapter < chapterCount; chapter++)
        switch (BookContentsEntry.currentIn(flat, chapter)) {
          final index? when flat[index].entry.title.isNotEmpty =>
            flat[index].entry.title,
          null when flat.isNotEmpty => 'Beginning',
          _ => 'Chapter ${chapter + 1}',
        },
    ];
  }();

  /// The name of the chapter a jump would return to, or null when there is
  /// no way back.
  String? get backChapterName {
    final back = _history.lastOrNull;
    if (back == null) return null;
    final names = chapterNames;
    return back.chapter < names.length ? names[back.chapter] : null;
  }

  /// The latest status message to announce to a screen reader (when a book
  /// opens or a jump lands), paired with a monotonic [id] so repeated moves to
  /// the same place still announce.
  ({int id, String message})? get announcement => _announcement;

  /// Where the reader is now in plain words, such as "Chapter 2, 43%", for
  /// screen-reader announcements.
  String get currentPlaceLabel {
    final percent = '${(progress * 100).round()}%';
    final names = chapterNames;
    if (currentChapter >= 0 && currentChapter < names.length) {
      return '${names[currentChapter]}, $percent';
    }
    return percent;
  }

  void _announce(String message) {
    _announcement = (id: ++_announcementSeq, message: message);
  }

  /// Whether a jump can be undone with [goBack].
  bool get canGoBack => _history.isNotEmpty;

  /// Goes to [entry] of the table of contents and closes it.
  Future<void> goToEntry(BookContentsEntry entry) async {
    _close(_Panel.contents);
    if (entry.chapter < 0 || entry.chapter >= chapterCount) return;
    await _jump(() => _locate(entry.chapter, entry.anchor));
  }

  /// Follows a link inside the book to the place it points at.
  Future<void> followLink(QuarkDocumentLocator target) async {
    if (target.spine < 0 || target.spine >= chapterCount) return;
    await _jump(() => _locate(target.spine, target.anchor));
  }

  /// Opens the footnote or endnote [target] points at in a sheet over the
  /// page (#4877), without moving the page underneath.
  ///
  /// The note's body is every block in [target]'s chapter whose `note`
  /// matches [target]'s anchor. When no such blocks exist, the anchor is
  /// empty, or the chapter cannot be read, falls back to [followLink] so a
  /// missing note behaves as a plain link.
  Future<void> openNote(QuarkDocumentLocator target) async {
    if (target.spine < 0 || target.spine >= chapterCount) return;
    if (target.anchor.isEmpty) {
      await followLink(target);
      return;
    }
    final generation = _generation;
    final request = ++_noteRequest;
    final blocks = await _blocksFor(target.spine);
    if (generation != _generation || request != _noteRequest) return;
    final noteBlocks = blocks == null
        ? const <QuarkDocumentBlock>[]
        : [
            for (final block in blocks)
              if (block.note == target.anchor) block,
          ];
    if (noteBlocks.isEmpty) {
      await followLink(target);
      return;
    }
    _openNote = BookNote(locator: target, blocks: noteBlocks);
    notifyListeners();
  }

  /// Closes the open note sheet without moving the page.
  void closeNote() {
    _noteRequest++;
    if (_openNote == null) return;
    _openNote = null;
    notifyListeners();
  }

  /// Closes the open note sheet and navigates to the note's full place in the
  /// book, recording a jump so [goBack] returns to where the reader was.
  Future<void> goToOpenNote() async {
    final note = _openNote;
    if (note == null) return;
    closeNote();
    await followLink(note.locator);
  }

  /// Goes to the start of the chapter at [index].
  Future<void> goToChapter(int index) async {
    if (index < 0 || index >= chapterCount) return;
    await _jump(() async => BookLocator(chapter: index));
  }

  /// Goes to [fraction] of the way through the book, from 0 to 1: the
  /// chapter it falls in, and the block that far into that chapter's text.
  Future<void> goToFraction(double fraction) async {
    final place = BookPercentLocator.chapterAt(chapterStarts, fraction);
    if (place == null) return;
    await _jump(() => _locateShare(place.chapter, place.share));
  }

  /// The block [share] (0 to 1) of the way through [chapter], measured in
  /// its blocks' characters; the chapter's start when it cannot be fetched.
  Future<BookLocator> _locateShare(int chapter, double share) async {
    final blocks = await _blocksFor(chapter) ?? const <QuarkDocumentBlock>[];
    return BookLocator(
      chapter: chapter,
      block: BookPercentLocator.blockAt([
        for (final block in blocks) block.characters,
      ], share),
    );
  }

  /// Returns to where the reader was before the latest jump.
  void goBack() {
    if (_history.isEmpty) return;
    _openNote = null;
    _noteRequest++;
    final back = _history.removeLast();
    _landing = _history.isEmpty ? null : back;
    _here = back;
    view.jumpTo(back);
    _announce('Back to $currentPlaceLabel');
    notifyListeners();
  }

  /// Forgets every jump, so there is no way back to offer.
  void forgetJumps() {
    if (_history.isEmpty) return;
    _history.clear();
    _landing = null;
    notifyListeners();
  }

  /// Moves the view to where [target] resolves, remembering where the reader
  /// was so [goBack] can return there.
  Future<void> _jump(Future<BookLocator> Function() target) async {
    final generation = _generation;
    final from = _here ?? _startLocator ?? _bookStart;
    final to = await target();
    if (generation != _generation) return;
    _openNote = null;
    _noteRequest++;
    _history.add(from);
    if (_history.length > BookReaderConfig.keptJumps) _history.removeAt(0);
    _landing = to;
    _here = to;
    view.jumpTo(to);
    _announce('Moved to $currentPlaceLabel');
    notifyListeners();
  }

  /// The block of [chapter] holding the element [anchor], or the chapter's
  /// start when there is no anchor or it cannot be found.
  Future<BookLocator> _locate(int chapter, String anchor) async {
    if (anchor.isEmpty) return BookLocator(chapter: chapter);
    final blocks = await _blocksFor(chapter) ?? const <QuarkDocumentBlock>[];
    final block = blocks.indexWhere((b) => b.anchors.contains(anchor));
    return BookLocator(chapter: chapter, block: math.max(0, block));
  }

  /// The blocks of [chapter], fetched if they are not loaded; null when
  /// fetching fails.
  Future<List<QuarkDocumentBlock>?> _blocksFor(int chapter) async {
    final loaded = _chapters[chapter];
    if (loaded != null) return loaded;
    final generation = _generation;
    try {
      final blocks = await loadChapter(path, chapter, serial: serial);
      // Kept, so the view finds the chapter it is about to show loaded.
      if (generation == _generation) {
        _chapters[chapter] = blocks;
        _release();
        _resolveAllAnchors();
      }
      return blocks;
    } catch (_) {
      return null;
    }
  }

  /// How many characters lie between [a] and [b], or null when a chapter
  /// between them is not loaded.
  int? _charactersBetween(BookLocator a, BookLocator b) {
    if (a.chapter == b.chapter && a.block == b.block) return 0;
    final (
      from,
      to,
    ) = a.chapter < b.chapter || (a.chapter == b.chapter && a.block <= b.block)
        ? (a, b)
        : (b, a);
    var total = 0;
    for (var chapter = from.chapter; chapter <= to.chapter; chapter++) {
      final blocks = _chapters[chapter];
      if (blocks == null) return null;
      final first = chapter == from.chapter ? from.block : 0;
      final last = chapter == to.chapter ? to.block : blocks.length;
      for (var block = first; block < last && block < blocks.length; block++) {
        total += blocks[block].characters;
      }
    }
    return total;
  }

  void _listenForReachability() {
    final custom = _onReachable;
    if (custom != null) {
      _reachabilitySub = custom.listen((_) => unawaited(retryPendingSync()));
      return;
    }
    _reachabilitySub = EventsService.instance.reconnects.listen(
      (_) => unawaited(retryPendingSync()),
    );
    _lastConnectionMode = ConnectionController.instance.mode;
    ConnectionController.instance.addListener(_onConnectionChanged);
    _watchingConnection = true;
  }

  void _onConnectionChanged() {
    final mode = ConnectionController.instance.mode;
    final wasReachable = _isReachableMode(_lastConnectionMode);
    final isReachable = _isReachableMode(mode);
    _lastConnectionMode = mode;
    if (!wasReachable && isReachable) {
      unawaited(retryPendingSync());
    }
  }

  static bool _isReachableMode(ConnectionMode? mode) =>
      mode == ConnectionMode.local || mode == ConnectionMode.remote;

  Future<String> _ensureDeviceName() async {
    final cached = _deviceName;
    if (cached != null) return cached;
    try {
      final name = trimReadingDeviceName(await loadDeviceName());
      _deviceName = name;
      return name;
    } catch (_) {
      _deviceName = '';
      return '';
    }
  }

  Future<String> _ensureDeviceId() async {
    final cached = _deviceId;
    if (cached != null) return cached;
    try {
      final id = await loadDeviceId();
      _deviceId = id;
      return id;
    } catch (_) {
      _deviceId = '';
      return '';
    }
  }

  BookLocator? _validLocator(BookLocator? locator, int chapters) =>
      locator != null && locator.chapter < chapters ? locator : null;

  static bool _isSameDevice(
    String serverDeviceName, {
    required String localDeviceName,
    required String currentDeviceName,
  }) {
    final server = serverDeviceName.trim();
    if (server.isEmpty) return false;
    final current = currentDeviceName.trim();
    final local = localDeviceName.trim();
    return (current.isNotEmpty && server == current) ||
        (local.isNotEmpty && server == local);
  }

  /// Opens the book: its manifest, the Quark's saved place, and this device's
  /// cached place. A place that cannot be read from the Quark falls back to
  /// the local cache or the start of the book rather than failing open.
  Future<void> load() async {
    stopAutoAdvance();
    _scheduleNight();
    _scheduleClock();
    final generation = ++_generation;
    _saveTimer?.cancel();
    _saveTimer = null;
    _retryTimer?.cancel();
    _retryTimer = null;
    _retryAttempt = 0;
    _isLoading = true;
    _error = null;
    _resumeNotice = null;
    _chapters.clear();
    _knownChapterCharacters.clear();
    _pageMetrics = null;
    _failed.clear();
    _fetching.clear();
    _window = null;
    _askedNext = false;
    _openNote = null;
    _noteRequest++;
    _searchDebounceTimer?.cancel();
    _searchGeneration++;
    _searchQuery = '';
    _resetSearchResults();
    resetAnnotations();
    _anchors.clear();
    _visibleRange = null;
    _finished = false;
    _markingFinished = false;
    _savedProgress = 0;
    notifyListeners();
    // Fetch server state, local cache, annotations, and device identity beside
    // the manifest so the first page shown is already reconciled; a place or
    // mark list that cannot be read never blocks opening the book.
    final serverFuture = loadReadingState(
      path,
      serial: serial,
    ).then<ReadingState?>((state) => state, onError: (Object _) => null);
    final localFuture = loadLocalPlace(
      path,
      serial: serial,
    ).then<LocalReadingPlace?>((place) => place, onError: (Object _) => null);
    Object? marksError;
    final marks = listAnnotations(path, serial: serial)
        .then<List<ReadingAnnotation>>(
          (list) => list,
          onError: (Object e) {
            marksError = e;
            return const <ReadingAnnotation>[];
          },
        );
    final deviceNameFuture = _ensureDeviceName();
    final deviceIdFuture = _ensureDeviceId();
    final font = _loadFont(readerSettings.font);
    unawaited(_fetchReaderStyles());

    var pushLocalNow = false;
    var scheduleLocalRetry = false;
    try {
      final manifest = await loadManifest(path, serial: serial);
      final serverState = await serverFuture;
      final localEntry = await localFuture;
      final loadedMarks = await marks;
      final deviceName = await deviceNameFuture;
      final deviceId = await deviceIdFuture;
      await font;
      if (generation != _generation || isDisposed) return;
      _manifest = manifest;
      _hyphenator = null;
      _hyphenatorRequestedId = null;
      _syncHyphenator();
      _applyDeviceSettings();
      _chapterNames = null;
      _here = null;
      _history.clear();
      _landing = null;
      _finished = serverState?.finished ?? false;
      _savedProgress = serverState?.progress ?? 0;
      if (serverState == null &&
          localEntry != null &&
          !localEntry.pendingSync &&
          localEntry.progress >= 1.0) {
        _finished = true;
        _savedProgress = localEntry.progress;
      }
      var serverLocator = _validLocator(
        serverState?.bookLocator,
        manifest.chapterCount,
      );
      var serverPlace = serverState?.locator ?? '';
      // A place KOReader left is only a share of the book (#4922): find the
      // chapter and block it falls in, so it opens like any other device's.
      final percentPlace = serverLocator == null
          ? BookPercentLocator.parse(serverPlace)?.chapterIn(chapterStarts)
          : null;
      if (percentPlace != null) {
        final resolved = await _locateShare(
          percentPlace.chapter,
          percentPlace.share,
        );
        if (generation != _generation || isDisposed) return;
        serverLocator = resolved;
        serverPlace = ReadingState.encodeBookLocator(resolved);
      }
      final localLocator = _validLocator(
        localEntry?.bookLocator,
        manifest.chapterCount,
      );

      if (serverLocator != null && localLocator != null) {
        final serverTime = serverState!.updatedAt?.toUtc();
        final localTime = localEntry!.updatedAt.toUtc();
        final bool localWins;
        if (serverTime != null) {
          if (localTime.isAfter(serverTime)) {
            localWins = true;
          } else if (serverTime.isAfter(localTime)) {
            localWins = false;
          } else {
            localWins = localEntry.pendingSync;
          }
        } else {
          localWins = localEntry.pendingSync;
        }

        if (localWins) {
          _startLocator = localLocator;
          _saved = null;
          _saveSeq++;
          _pending = localLocator;
          _pendingLocal = localEntry.copyWith(pendingSync: true);
          pushLocalNow = true;
        } else {
          _startLocator = serverLocator;
          _saved = serverLocator;
          _pending = null;
          _pendingLocal = null;
          final sameDevice = _isSameDevice(
            serverState.deviceName,
            localDeviceName: localEntry.deviceName,
            currentDeviceName: deviceName,
          );
          if (!sameDevice && serverLocator != localLocator) {
            _resumeNotice = ReadingResumeNotice(
              deviceName: serverState.deviceName.trim(),
              previousLocator: localLocator,
            );
          }
          unawaited(
            _safeSaveLocal(
              LocalReadingPlace(
                locator: serverPlace,
                progress: serverState.progress,
                updatedAt: serverTime ?? now().toUtc(),
                deviceId: sameDevice ? deviceId : '',
                deviceName: serverState.deviceName,
                pendingSync: false,
              ),
            ),
          );
        }
      } else if (localLocator != null) {
        if (serverState != null && !localEntry!.pendingSync) {
          // The Quark answered unread and there are no unsynced local reads
          // (for example, the book was marked unread): start at the beginning.
          _startLocator = null;
          _saved = null;
          _pending = null;
          _pendingLocal = null;
          unawaited(_safeDeleteLocal());
        } else {
          _startLocator = localLocator;
          if (localEntry!.pendingSync) {
            _saved = null;
            _saveSeq++;
            _pending = localLocator;
            _pendingLocal = localEntry;
            if (serverState != null) {
              pushLocalNow = true;
            } else {
              scheduleLocalRetry = true;
            }
          } else {
            _saved = localLocator;
            _pending = null;
            _pendingLocal = null;
          }
        }
      } else if (serverLocator != null) {
        _startLocator = serverLocator;
        _saved = serverLocator;
        _pending = null;
        _pendingLocal = null;
        final sameDevice = _isSameDevice(
          serverState!.deviceName,
          localDeviceName: '',
          currentDeviceName: deviceName,
        );
        unawaited(
          _safeSaveLocal(
            LocalReadingPlace(
              locator: serverPlace,
              progress: serverState.progress,
              updatedAt: serverState.updatedAt?.toUtc() ?? now().toUtc(),
              deviceId: sameDevice ? deviceId : '',
              deviceName: serverState.deviceName,
              pendingSync: false,
            ),
          ),
        );
      } else {
        _startLocator = null;
        _saved = null;
        _pending = null;
        _pendingLocal = null;
      }
      setLoadedAnnotations(loadedMarks, marksError);
      _currentLocator = _startLocator ?? const BookLocator(chapter: 0);
      _lastPaceLocator = _currentLocator;
      _lastPaceAt = clock();
      if (refusal == null && chapterCount > 0) {
        _announce('$title, $currentPlaceLabel');
      }
      if (manifest.unreadable == null) {
        unawaited(_readingTime.start());
      }
    } catch (e) {
      if (generation != _generation || isDisposed) return;
      _error = e;
      setLoadedAnnotations(const [], null);
    }
    _isLoading = false;
    if (_error == null && refusal == null && chapterCount > 0 && !_tipsSeen) {
      _tipsVisible = true;
    }
    notifyListeners();

    if (pushLocalNow) {
      unawaited(flush());
    } else if (scheduleLocalRetry) {
      _scheduleRetry();
    }
  }

  /// Jumps back to this device's previous place from [resumeNotice], clears
  /// the notice, and queues saving that place as the reader's current spot.
  /// Returns the target locator for the view to jump to, or null when no
  /// notice is active.
  BookLocator? goBackToPreviousPlace() {
    final notice = _resumeNotice;
    if (notice == null) return null;
    final target = notice.previousLocator;
    _resumeNotice = null;
    _saved = null;
    savePosition(target);
    notifyListeners();
    return target;
  }

  /// Dismisses [resumeNotice] without moving from the current place.
  void dismissResumeNotice() {
    if (_resumeNotice == null) return;
    _resumeNotice = null;
    notifyListeners();
  }

  /// The view needs chapters [first] to [last], inclusive: fetches those not
  /// loaded and releases the least recently needed beyond the cache.
  void keepChapters(int first, int last) {
    _window = (first, last);
    for (var index = first; index <= last; index++) {
      final blocks = _chapters.remove(index);
      if (blocks != null) {
        _chapters[index] = blocks;
      } else if (!_failed.containsKey(index)) {
        unawaited(_fetch(index));
      }
    }
    if (_release()) notifyListeners();
    if (chapterCount > 0 && last >= chapterCount - 1) unawaited(_findNext());
  }

  /// Asks the library, once, for this book and the next in its series.
  Future<void> _findNext() async {
    if (_askedNext) return;
    _askedNext = true;
    final generation = _generation;
    try {
      final library = await listBooks(BookSort.title, const BookFilters());
      if (generation != _generation) return;
      final here = serial ?? '';
      _book = library
          .where((b) => b.path == path && b.deviceSerial == here)
          .firstOrNull;
      final book = _book;
      if (book != null && book.finished) _finished = true;
      _next = book == null ? null : BooksController.nextInSeries(book, library);
    } catch (e) {
      debugPrint('Finding the next book in the series failed: $e');
      return;
    }
    notifyListeners();
  }

  /// Fetches the chapter at [index] again after it failed.
  void retryChapter(int index) {
    _failed.remove(index);
    notifyListeners();
    unawaited(_fetch(index));
  }

  Future<void> _fetch(int index) async {
    if (_chapters.containsKey(index) || !_fetching.add(index)) return;
    final generation = _generation;
    try {
      final blocks = await loadChapter(path, index, serial: serial);
      if (generation != _generation) return;
      _chapters[index] = blocks;
      _knownChapterCharacters[index] = _sumCharacters(blocks);
      _release();
      _resolveAllAnchors();
    } catch (e) {
      if (generation != _generation) return;
      _failed[index] = e;
    } finally {
      if (generation == _generation) _fetching.remove(index);
    }
    notifyListeners();
  }

  /// Drops the least recently needed chapters outside the view's window
  /// past [BookReaderConfig.keptChapters]; whether any went.
  bool _release() {
    final window = _window;
    final outside = [
      for (final index in _chapters.keys)
        if (window == null || index < window.$1 || index > window.$2) index,
    ];
    final excess = outside.length - BookReaderConfig.keptChapters;
    outside.take(math.max(0, excess)).forEach(_chapters.remove);
    return excess > 0;
  }

  /// Progress through the book at [currentLocator], from 0 to 1.
  double get currentProgress => progressAt(currentLocator);

  /// Updates the real paginated page metrics reported by `QuarkBookView` in
  /// paged mode (#4851).
  void updatePageMetrics(BookPageMetrics metrics) {
    if (_pageMetrics == metrics) return;
    final pageChanged =
        _pageMetrics == null ||
        _pageMetrics!.chapter != metrics.chapter ||
        _pageMetrics!.pageInChapter != metrics.pageInChapter;
    _pageMetrics = metrics;
    if (autoAdvanceActive && readingMode == BookReadingMode.paged) {
      _turnDuration = turnDurationForCurrentPage();
      if (pageChanged) {
        _turnElapsed = Duration.zero;
        if (_autoAdvanceState == BookAutoAdvanceState.running) {
          _autoAdvanceLastTickAt = clock();
        }
      }
    }
    notifyListeners();
  }

  /// Current 1-based page and total page count in the book (#4851).
  ///
  /// In paged mode this uses the real paginated pages at the current text size
  /// (estimating unloaded chapters from the observed bytes-per-page ratio of
  /// paginated chapters). In scrolling mode each page is a fixed
  /// [BookReaderConfig.charactersPerScrollPage] characters so the total does
  /// not jump as the reader scrolls.
  ({int current, int total})? get pageNumbers {
    final manifest = _manifest;
    if (manifest == null || manifest.chapterCount <= 0) return null;
    if (readingMode == BookReadingMode.paged) {
      final metrics = _pageMetrics;
      if (metrics != null) return _pagedPageNumbers(manifest, metrics);
    }
    return _scrollPageNumbers(manifest);
  }

  ({int current, int total}) _scrollPageNumbers(BookManifest manifest) {
    final sizes = manifest.chapterSizes;
    final manifestTotal = sizes.fold<int>(0, (sum, size) => sum + size);
    final effectiveTotal = manifestTotal > 0
        ? manifestTotal
        : _knownChapterCharacters.values.fold<int>(
            0,
            (sum, count) => sum + count,
          );
    final perPage = BookReaderConfig.charactersPerScrollPage;
    final totalPages = math.max(1, (effectiveTotal / perPage).ceil());
    final charsBefore = (progressAt(_currentLocator) * effectiveTotal).floor();
    final currentPage = ((charsBefore ~/ perPage) + 1).clamp(1, totalPages);
    return (current: currentPage, total: totalPages);
  }

  ({int current, int total}) _pagedPageNumbers(
    BookManifest manifest,
    BookPageMetrics metrics,
  ) {
    final sizes = manifest.chapterSizes;
    final known = metrics.knownChapterPages;
    var knownBytes = 0;
    var knownPages = 0;
    for (final entry in known.entries) {
      final idx = entry.key;
      if (idx >= 0 && idx < sizes.length && sizes[idx] > 0 && entry.value > 0) {
        knownBytes += sizes[idx];
        knownPages += entry.value;
      }
    }
    final bytesPerPage = knownPages > 0 ? knownBytes / knownPages : null;

    int pagesForChapter(int index) {
      final exact = known[index];
      if (exact != null && exact > 0) return exact;
      if (index == metrics.chapter) {
        return math.max(1, metrics.chapterPageCount);
      }
      if (bytesPerPage != null && bytesPerPage > 0) {
        final size = sizes[index];
        return size > 0 ? math.max(1, (size / bytesPerPage).round()) : 1;
      }
      return math.max(
        1,
        (sizes[index] / BookReaderConfig.charactersPerScrollPage).ceil(),
      );
    }

    var pagesBefore = 0;
    var totalPages = 0;
    for (var i = 0; i < sizes.length; i++) {
      final count = pagesForChapter(i);
      if (i < metrics.chapter) pagesBefore += count;
      totalPages += count;
    }
    totalPages = math.max(1, totalPages);
    final currentPage = (pagesBefore + metrics.pageInChapter + 1).clamp(
      1,
      totalPages,
    );
    return (current: currentPage, total: totalPages);
  }

  /// Estimated characters remaining in the current chapter from
  /// [currentLocator], or null before the manifest loads.
  int? get chapterRemainingCharacters {
    final manifest = _manifest;
    if (manifest == null || manifest.chapterCount <= 0) return null;
    final chapter = _currentLocator.chapter;
    if (chapter < 0 || chapter >= manifest.chapterCount) return 0;
    final blocks = _chapters[chapter];
    if (blocks != null) {
      final total = _sumCharacters(blocks);
      final before = _charactersBefore(chapter, _currentLocator);
      return math.max(0, total - before);
    }
    return (manifest.chapterSizes[chapter] * _estimatedCharsPerByte).round();
  }

  /// Estimated characters remaining in the book from [currentLocator], or null
  /// before the manifest loads.
  int? get bookRemainingCharacters {
    final chapterRemaining = chapterRemainingCharacters;
    final manifest = _manifest;
    if (chapterRemaining == null || manifest == null) return null;
    final sizes = manifest.chapterSizes;
    final ratio = _estimatedCharsPerByte;
    var remaining = chapterRemaining;
    for (var i = _currentLocator.chapter + 1; i < sizes.length; i++) {
      final known = _knownChapterCharacters[i];
      remaining += known ?? (sizes[i] * ratio).round();
    }
    return remaining;
  }

  /// Estimated time left in the current chapter at [paceEstimator]'s pace.
  Duration? get chapterTimeLeft {
    final remaining = chapterRemainingCharacters;
    return remaining == null ? null : paceEstimator.timeLeft(remaining);
  }

  /// Estimated time left in the book at [paceEstimator]'s pace.
  Duration? get bookTimeLeft {
    final remaining = bookRemainingCharacters;
    return remaining == null ? null : paceEstimator.timeLeft(remaining);
  }

  double get _estimatedCharsPerByte {
    final sizes = _manifest?.chapterSizes ?? const <int>[];
    var totalBytes = 0;
    var totalChars = 0;
    for (final entry in _knownChapterCharacters.entries) {
      final idx = entry.key;
      if (idx >= 0 && idx < sizes.length && sizes[idx] > 0) {
        totalBytes += sizes[idx];
        totalChars += entry.value;
      }
    }
    if (totalBytes > 0 && totalChars > 0) return totalChars / totalBytes;
    return 1.0;
  }

  static int _sumCharacters(List<QuarkDocumentBlock> blocks) {
    var total = 0;
    for (final block in blocks) {
      total += block.characters;
    }
    return total;
  }

  int _charactersBefore(int chapter, BookLocator locator) {
    final blocks = _chapters[chapter];
    if (blocks == null || blocks.isEmpty) return 0;
    final blockIndex = locator.block.clamp(0, blocks.length);
    var total = 0;
    for (var i = 0; i < blockIndex; i++) {
      total += blocks[i].characters;
    }
    if (blockIndex < blocks.length) {
      total += _charactersInto(blocks[blockIndex], locator.offset);
    }
    return total;
  }

  /// How many of [block]'s characters lie before [offset] (#5447). An offset
  /// counts UTF-16 code units, as Flutter's text positions do, and the Quark
  /// counts a block's characters in code points with line breaks left out, so
  /// the text before the offset is counted the Quark's way. Without that a
  /// block of emoji or rare CJK characters, each two code units and one code
  /// point, reads as finished halfway through.
  int _charactersInto(QuarkDocumentBlock block, int offset) {
    final text = annotationBlockPlainText(block);
    // The two counts agree, or the block has no prose to count.
    if (text.isEmpty || text.length == block.characters) {
      return offset.clamp(0, block.characters);
    }
    var before = 0;
    for (final rune in text.substring(0, offset.clamp(0, text.length)).runes) {
      if (rune != 0x0A) before++;
    }
    return before.clamp(0, block.characters);
  }

  int? _charactersAdvanced(BookLocator from, BookLocator to) {
    if (to.chapter == from.chapter) {
      if (!_chapters.containsKey(from.chapter)) return null;
      return _charactersBefore(from.chapter, to) -
          _charactersBefore(from.chapter, from);
    }
    if (to.chapter == from.chapter + 1) {
      final fromBlocks = _chapters[from.chapter];
      if (fromBlocks == null) return null;
      final fromRemaining = math.max(
        0,
        _sumCharacters(fromBlocks) - _charactersBefore(from.chapter, from),
      );
      final intoNext = _chapters.containsKey(to.chapter)
          ? _charactersBefore(to.chapter, to)
          : 0;
      return fromRemaining + intoNext;
    }
    return null;
  }

  double _fractionWithinChapter(BookLocator locator) {
    final blocks = _chapters[locator.chapter];
    if (blocks == null || blocks.isEmpty) return 0.0;
    final totalChars = _sumCharacters(blocks);
    if (totalChars > 0) {
      return (_charactersBefore(locator.chapter, locator) / totalChars).clamp(
        0.0,
        1.0,
      );
    }
    return (locator.block / blocks.length).clamp(0.0, 1.0);
  }

  /// Whether [locator] is at the end of the book's last chapter.
  bool _isAtEnd(BookLocator locator) {
    final count = chapterCount;
    if (count <= 0 || locator.chapter < count - 1) return false;
    final blocks = _chapters[locator.chapter];
    if (blocks == null) return false;
    return blocks.isEmpty || locator.block >= blocks.length - 1;
  }

  /// How far through the book [locator] is, from 0 to 1, measured in the
  /// chapters' sizes: whole chapters before it, and its share of its own
  /// chapter's content. The end of the last chapter is 1.0 (#4978).
  double progressAt(BookLocator locator) {
    final sizes = _manifest?.chapterSizes ?? const <int>[];
    if (sizes.isEmpty || locator.chapter >= sizes.length) return 0;
    if (_isAtEnd(locator)) return 1.0;
    final total = sizes.fold<int>(0, (sum, size) => sum + size);
    final within = _fractionWithinChapter(locator);
    if (total <= 0) return (locator.chapter + within) / sizes.length;
    final before = sizes
        .take(locator.chapter)
        .fold<int>(0, (sum, size) => sum + size);
    return ((before + within * sizes[locator.chapter]) / total).clamp(0.0, 1.0);
  }

  /// Notes a scroll or page turn for active reading time (#4918).
  void recordReadingActivity() {
    _readingTime.recordActivity();
    _wakeScreen();
  }

  /// The reader is now at [locator]: updates progress and reading pace on this
  /// device, records it in the device-local cache at once, and saves it to the
  /// Quark once they have rested there for [saveDelay]. The place already
  /// synced is not saved again.
  ///
  /// Reading on far enough from where a jump landed forgets the way back.
  void savePosition(BookLocator locator) {
    if (isDisposed) return;
    _readingTime.recordActivity();
    final moved = locator != _currentLocator;
    if (moved) {
      final at = clock();
      final prevLocator = _lastPaceLocator;
      final prevAt = _lastPaceAt;
      if (!autoAdvanceRunning && prevLocator != null && prevAt != null) {
        final delta = _charactersAdvanced(prevLocator, locator);
        if (delta != null && delta > 0) {
          paceEstimator.recordAdvance(
            charactersRead: delta,
            elapsed: at.difference(prevAt),
          );
        }
      }
      _currentLocator = locator;
      _lastPaceLocator = locator;
      _lastPaceAt = at;
      _wakeScreen();
    }
    _here = locator;
    final landing = _landing;
    final read = landing == null ? null : _charactersBetween(landing, locator);
    if (landing != null &&
        (read == null || read >= BookReaderConfig.readOnCharacters)) {
      _history.clear();
      _landing = null;
    }
    // The contents mark, footer, and scrubber follow the place.
    notifyListeners();
    _queueSave(locator, progress: progressAt(locator));
  }

  /// The reader has reached the end of the last chapter (#4978): queues
  /// saving their place with progress 1.0 so the Quark marks the book finished
  /// when the save lands.
  void reachEnd() {
    if (isDisposed || chapterCount <= 0) return;
    final lastChapter = chapterCount - 1;
    final lastBlocks = _chapters[lastChapter];
    final fallback = BookLocator(
      chapter: lastChapter,
      block: lastBlocks == null || lastBlocks.isEmpty
          ? 0
          : lastBlocks.length - 1,
    );
    final current = _pending ?? _saved ?? _startLocator;
    final locator = current != null && current.chapter == lastChapter
        ? current
        : fallback;
    _queueSave(locator, progress: 1.0);
  }

  void _queueSave(BookLocator locator, {required double progress}) {
    if (isDisposed) return;
    final sameAsSaved =
        locator == _saved &&
        _pending == null &&
        (progress < 1.0 || _finished || _savedProgress >= 1.0);
    if (sameAsSaved) return;
    final sameAsPending =
        locator == _pending &&
        (_pendingLocal?.progress ?? -1) == progress &&
        (_saveTimer?.isActive == true ||
            _retryTimer?.isActive == true ||
            _saving);
    if (sameAsPending) return;

    _saveSeq++;
    _saveTimer?.cancel();
    _retryTimer?.cancel();
    _retryTimer = null;
    _retryAttempt = 0;

    final entry = LocalReadingPlace(
      locator: ReadingState.encodeBookLocator(locator),
      progress: progress,
      updatedAt: now().toUtc(),
      deviceId: _deviceId ?? '',
      deviceName: _deviceName ?? '',
      pendingSync: true,
    );
    _pending = locator;
    _pendingLocal = entry;
    unawaited(_persistLocalPending(entry, _saveSeq));
    _saveTimer = Timer(saveDelay, () => unawaited(flush()));
  }

  /// Marks this book finished on the Quark through [setFinished] (#4978).
  /// Updates [finished] on success; throws when the Quark refuses so the page
  /// can tell the reader.
  Future<void> markFinished() async {
    if (isDisposed || _finished || _markingFinished) return;
    final generation = _generation;
    _markingFinished = true;
    notifyListeners();
    try {
      final target =
          _book ??
          Book(
            path: path,
            fileName: path.split('/').last,
            deviceSerial: serial ?? '',
            title: title,
          );
      await setFinished(target, finished: true);
      if (generation != _generation || isDisposed) return;
      _finished = true;
      _savedProgress = 1.0;
    } finally {
      if (generation == _generation && !isDisposed) {
        _markingFinished = false;
        notifyListeners();
      }
    }
  }

  Future<void> _persistLocalPending(LocalReadingPlace entry, int seq) async {
    if (_deviceName != null && _deviceId != null) {
      await _safeSaveLocal(entry);
      return;
    }
    final deviceName = await _ensureDeviceName();
    final deviceId = await _ensureDeviceId();
    if (_saveSeq != seq) return;
    final resolved = entry.copyWith(deviceId: deviceId, deviceName: deviceName);
    _pendingLocal = resolved;
    await _safeSaveLocal(resolved);
  }

  /// Responds to app lifecycle transitions: saves immediately and updates
  /// active reading time tracking when leaving the foreground, and retries
  /// any unsynced place when returning.
  void onAppLifecycleStateChanged(AppLifecycleState state) {
    _readingTime.setLifecycleState(state);
    switch (state) {
      case AppLifecycleState.inactive:
      case AppLifecycleState.hidden:
      case AppLifecycleState.paused:
      case AppLifecycleState.detached:
        unawaited(flush());
      case AppLifecycleState.resumed:
        unawaited(retryPendingSync());
    }
    // The contents mark, scrubber, and pace footer follow the place.
    notifyListeners();
  }

  /// Immediately retries an unsynced place waiting on backoff (for example,
  /// once the Quark becomes reachable again). Does not cut short an active
  /// page-turn debounce.
  Future<void> retryPendingSync() async {
    if (isDisposed || _pending == null || _saveTimer?.isActive == true) return;
    await flush();
  }

  /// Saves a pending place to the Quark right now. When the save fails, the
  /// unsynced place is kept in the local cache and retried automatically.
  Future<void> flush() async {
    _saveTimer?.cancel();
    _saveTimer = null;
    _retryTimer?.cancel();
    _retryTimer = null;

    final locator = _pending;
    if (locator == null) return;
    if (_saving) {
      _flushAfterSave = true;
      return;
    }

    _saving = true;
    _flushAfterSave = false;
    var succeeded = false;
    try {
      final seq = _saveSeq;
      final deviceName = _deviceName ?? await _ensureDeviceName();
      final deviceId = _deviceId ?? await _ensureDeviceId();
      final entry =
          (_pendingLocal ??
                  LocalReadingPlace(
                    locator: ReadingState.encodeBookLocator(locator),
                    progress: progressAt(locator),
                    updatedAt: now().toUtc(),
                    deviceId: deviceId,
                    deviceName: deviceName,
                    pendingSync: true,
                  ))
              .copyWith(
                deviceId: deviceId,
                deviceName: deviceName,
                pendingSync: true,
              );
      await _safeSaveLocal(entry);
      if (BookOfflineController.instance.started) {
        unawaited(BookOfflineController.instance.refreshPendingCount());
      }

      final stored = identical(saveReadingState, ReadingStateService.save)
          ? await ReadingStateService.save(
              path,
              serial: serial,
              locator: entry.locator,
              progress: entry.progress,
              deviceName: deviceName,
              clientUpdatedAt: entry.updatedAt.toUtc(),
            )
          : await saveReadingState(
              path,
              serial: serial,
              locator: entry.locator,
              progress: entry.progress,
              deviceName: deviceName,
            );
      succeeded = true;
      _retryAttempt = 0;
      final finishedNow = stored.finished || entry.progress >= 1.0;
      if (_saveSeq == seq) {
        _pending = null;
        _pendingLocal = null;
        final remoteTime = stored.updatedAt?.toUtc();
        final remoteWonConflict =
            remoteTime != null &&
            remoteTime.isAfter(entry.updatedAt.toUtc()) &&
            stored.locator.isNotEmpty &&
            (stored.locator != entry.locator ||
                stored.progress != entry.progress);
        if (remoteWonConflict) {
          _saved = stored.bookLocator ?? locator;
          _savedProgress = stored.progress;
          await _safeSaveLocal(
            LocalReadingPlace(
              locator: stored.locator,
              progress: stored.progress,
              updatedAt: remoteTime,
              deviceId: '',
              deviceName: stored.deviceName,
              pendingSync: false,
            ),
          );
        } else {
          _saved = locator;
          _savedProgress = entry.progress;
          await _safeSaveLocal(
            entry.copyWith(
              updatedAt: remoteTime ?? entry.updatedAt,
              pendingSync: false,
            ),
          );
        }
        if (BookOfflineController.instance.started) {
          unawaited(BookOfflineController.instance.refreshPendingCount());
        }
      }
      if (finishedNow && !_finished && !isDisposed) {
        _finished = true;
        notifyListeners();
      }
    } catch (e) {
      debugPrint('Saving the reading place failed: $e');
      if (!isDisposed && _pending != null) {
        _scheduleRetry();
      }
    } finally {
      _saving = false;
      if (_flushAfterSave && _pending != null && (succeeded || isDisposed)) {
        _flushAfterSave = false;
        unawaited(flush());
      }
    }
  }

  void _scheduleRetry() {
    if (isDisposed || _pending == null) return;
    _retryTimer?.cancel();
    _retryTimer = Timer(_nextRetryDelay(), () => unawaited(flush()));
  }

  Duration _nextRetryDelay() {
    final baseMs = retryBase.inMilliseconds;
    final capMs = retryCap.inMilliseconds;
    if (baseMs <= 0 || capMs <= 0) return Duration.zero;
    var delayMs = baseMs;
    for (var i = 0; i < _retryAttempt && delayMs < capMs; i++) {
      delayMs = math.min(delayMs * 2, capMs);
    }
    _retryAttempt++;
    return Duration(milliseconds: math.min(delayMs, capMs));
  }

  Future<void> _safeSaveLocal(LocalReadingPlace place) async {
    try {
      await saveLocalPlace(path, place, serial: serial);
    } catch (e) {
      debugPrint('Caching the reading place locally failed: $e');
    }
  }

  Future<void> _safeDeleteLocal() async {
    try {
      await deleteLocalPlace(path, serial: serial);
    } catch (e) {
      debugPrint('Clearing the cached reading place failed: $e');
    }
  }

  @override
  void dispose() {
    _saveTimer?.cancel();
    _saveTimer = null;
    _retryTimer?.cancel();
    _retryTimer = null;
    unawaited(_reachabilitySub?.cancel());
    _reachabilitySub = null;
    if (_watchingConnection) {
      ConnectionController.instance.removeListener(_onConnectionChanged);
      _watchingConnection = false;
    }
    // Closing the book saves where it was left, flushes active reading time,
    // releases any wakelock, and lets the screen turn again.
    unawaited(flush());
    unawaited(_readingTime.dispose());
    _stopAutoAdvanceTimer();
    _screenIdleTimer?.cancel();
    _setWakelock(false);
    if (_heldRotation case final held?
        when held != ReaderRotationLock.followDevice) {
      unawaited(setOrientations(const []));
    }
    _nightTimer?.cancel();
    _searchDebounceTimer?.cancel();
    _searchGeneration++;
    _clockTimer?.cancel();
    _generation++;
    super.dispose();
  }
}

/// The panel open beside the page.
enum _Panel { none, settings, contents, search, notebook }
