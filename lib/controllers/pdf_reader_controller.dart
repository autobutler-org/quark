import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show Orientation, Rect;
import 'package:quark/controllers/book_offline_controller.dart';
import 'package:quark/controllers/book_reader_controller.dart'
    show
        DeleteAnnotationFn,
        DeleteLocalReadingPlaceFn,
        GenerateAnnotationIdFn,
        ListAnnotationsFn,
        ListBookExportFilesFn,
        LoadDeviceNameFn,
        LoadLocalReadingPlaceFn,
        LoadReaderSettingsFn,
        LoadReadingStateFn,
        SaveAnnotationFn,
        SaveLocalReadingPlaceFn,
        SaveReaderSettingsFn,
        SaveReadingStateFn,
        UploadBookNotesFn;
import 'package:quark/controllers/reading_annotations_mixin.dart';
import 'package:quark/models/local_reading_place.dart';
import 'package:quark/models/pdf_locator.dart';
import 'package:quark/models/pdf_text_locator.dart';
import 'package:quark/models/pdf_view_settings.dart';
import 'package:quark/models/reader_settings.dart';
import 'package:quark/models/reading_annotation.dart';
import 'package:quark/models/reading_state.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/services/reading_annotations_service.dart';
import 'package:quark/services/reading_place_store.dart';
import 'package:quark/services/reading_state_service.dart';
import 'package:quark/utils/book_notebook_export.dart';
import 'package:quark/utils/book_offline_sync.dart';
import 'package:quark/utils/book_reader_config.dart';
import 'package:quark/utils/pdf_margin_trim.dart';
import 'package:quark/utils/pdf_reader_utils.dart';
import 'package:quark/utils/reader_config.dart';
import 'package:quark/utils/reading_device_name.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Reads how PDFs are laid out in an orientation;
/// [AppSettings.pdfViewSettings] by default.
typedef LoadPdfViewSettingsFn =
    PdfViewSettings Function(Orientation orientation);

/// Keeps how PDFs are laid out in an orientation;
/// [AppSettings.setPdfViewSettings] by default.
typedef SavePdfViewSettingsFn =
    Future<void> Function(Orientation orientation, PdfViewSettings settings);

/// Reads the cached margin trim for a PDF on this device (#4904);
/// [AppSettings.pdfMarginTrim] by default.
typedef LoadPdfMarginTrimFn = PdfMarginTrim? Function(String bookKey);

/// Keeps the measured margin trim for a PDF on this device (#4904);
/// [AppSettings.setPdfMarginTrim] by default.
typedef SavePdfMarginTrimFn =
    Future<void> Function(String bookKey, PdfMarginTrim trim);

/// Loads a PDF's table of contents entries; backed by `PdfDocument.loadOutline`
/// when attached to a live viewer.
typedef LoadPdfOutlineFn = Future<List<BookContentsEntry>> Function();

/// Searches a PDF on-device; backed by [searchPdfDocument] when attached to a
/// live viewer.
typedef SearchPdfFn =
    Future<PdfSearchResultSet> Function(
      String query, {
      required bool Function() isCanceled,
    });

/// Reads the highlight color the reader last chose (#4906); the book
/// reader's saved choice by default.
typedef LoadHighlightColorFn = BookHighlightColor Function();

/// Moves the PDF viewer to [target].
typedef JumpToPdfLocatorFn = Future<void> Function(PdfLocator target);

/// Moves the PDF viewer to reveal search [match].
typedef JumpToPdfMatchFn = Future<void> Function(PdfSearchMatch match);

/// State behind the PDF reader for the PDF at [path] (#4902, #4905): where it
/// opens, where the reader is now, the resume notice, outline contents, jump
/// history ("Back to page…"), on-device search, and the measured margin trim
/// (#4904).
///
/// [load] reads the reader's saved place, kept on the Quark through the
/// reading API (#4847), so every device opens the PDF on the same page.
/// [startLocator] is that place, or null for the first page. When another
/// device saved it, [resumeNotice] says which, until [dismissNotice] or the
/// reader turns the page.
///
/// [showPlace] records the place as the reader scrolls and saves it once
/// they have rested on it for [saveDelay]; [dispose] saves a place still
/// waiting. The progress saved is the page over the page count, which the
/// library shows. Every service and viewer adapter is a parameter, so a test
/// passes fakes without requiring native PDFium.
///
/// [viewSettings] are how the pages are laid out (#4903), kept on this
/// device apart for each [orientation], which the page keeps current. The
/// "View" panel opens with [toggleSettings]; changing the view keeps the
/// reader's [page].
///
/// Navigation (#4905): Contents ([toggleContents], [goToEntry]), Page
/// thumbnails / Go to page ([goToPage]), Scrubber ([goToFraction],
/// [goToPageIndex]), and on-device Search ([setSearchQuery], [submitSearch],
/// [selectSearchHit], [nextSearchMatch], [previousSearchMatch]) all record the
/// origin [PdfLocator] so [goBack] returns to the exact saved place and
/// [forgetJumps] clears the chip.
///
/// Bookmarks, highlights and notes (#4906) are stored as the EPUB reader's
/// are, through [ReadingAnnotationsMixin]: [toggleBookmark] marks the page
/// showing, [addHighlight] keeps a selection's page, characters and lines as
/// a [PdfTextLocator], [pdfHighlights] are drawn over pdfrx's pages, and the
/// Notebook ([toggleNotebook], [notebookEntries], [goToAnnotation]) lists
/// and exports them. Nothing is written into the PDF.
class PdfReaderController extends ChangeNotifier
    with SafeNotifier, ReadingAnnotationsMixin {
  /// Creates the state for the PDF at [path] on the drive [serial], null
  /// for the internal drive.
  PdfReaderController({
    required this.path,
    this.serial,
    LoadReadingStateFn? loadReadingState,
    this.saveReadingState = ReadingStateService.save,
    LoadLocalReadingPlaceFn? loadLocalPlace,
    SaveLocalReadingPlaceFn? saveLocalPlace,
    DeleteLocalReadingPlaceFn? deleteLocalPlace,
    this.loadDeviceName = readingDeviceName,
    this.saveDelay = BookReaderConfig.saveDelay,
    this.loadViewSettings = _storedViewSettings,
    this.saveViewSettings = _storeViewSettings,
    this.loadReaderSettings = _storedReaderSettings,
    this.saveReaderSettings = _storeReaderSettings,
    this.loadMarginTrim = _storedMarginTrim,
    this.saveMarginTrim = _storeMarginTrim,
    this.searchDebounce = BookReaderConfig.searchDebounce,
    this.loadOutline,
    this.searchPdf,
    this.jumpToLocator,
    this.jumpToMatch,
    this.listAnnotations = ReadingAnnotationsService.list,
    this.saveAnnotation = ReadingAnnotationsService.upsert,
    this.deleteAnnotation = ReadingAnnotationsService.delete,
    this.generateId = generateAnnotationId,
    this.listFiles = FilesService.getFiles,
    this.uploadBytes = FilesService.uploadBytes,
    this.loadHighlightColor = _storedHighlightColor,
    this.annotationRetryDelay = BookReaderConfig.annotationRetryDelay,
    this.annotationRetryAttempts = BookReaderConfig.annotationRetryAttempts,
    this.clock = DateTime.now,
    int initialPageCount = 0,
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
               : _noopDeleteLocalPlace),
       _pageCount = initialPageCount;

  static BookHighlightColor _storedHighlightColor() =>
      AppSettings.instance.readerSettings?.highlightColor ??
      BookHighlightColor.yellow;

  /// How many pages the reader reads on from where a jump landed before the
  /// jump history clears automatically.
  static const int readOnPages = 3;

  static PdfViewSettings _storedViewSettings(Orientation orientation) =>
      AppSettings.instance.pdfViewSettings(orientation);

  static Future<void> _storeViewSettings(
    Orientation orientation,
    PdfViewSettings settings,
  ) => AppSettings.instance.setPdfViewSettings(orientation, settings);

  static ReaderSettings? _storedReaderSettings() =>
      AppSettings.instance.readerSettings;

  static Future<void> _storeReaderSettings(ReaderSettings? settings) =>
      AppSettings.instance.setReaderSettings(settings);

  static PdfMarginTrim? _storedMarginTrim(String bookKey) =>
      AppSettings.instance.pdfMarginTrim(bookKey);

  static Future<void> _storeMarginTrim(String bookKey, PdfMarginTrim trim) =>
      AppSettings.instance.setPdfMarginTrim(bookKey, trim);

  /// The device-local cache key for this PDF's margin trim (#4904).
  String get marginTrimKey =>
      '${AppSettings.instance.activeHost ?? ''}\u0000${serial ?? ''}\u0000$path';

  /// The PDF's files-relative path.
  @override
  final String path;

  /// The drive the PDF is on; null for the internal drive.
  @override
  final String? serial;

  @override
  final ListAnnotationsFn listAnnotations;
  @override
  final SaveAnnotationFn saveAnnotation;
  @override
  final DeleteAnnotationFn deleteAnnotation;
  final GenerateAnnotationIdFn generateId;

  /// Lists a Files folder for the notebook's "Save to Files" picker.
  final ListBookExportFilesFn listFiles;
  @override
  final UploadBookNotesFn uploadBytes;
  final LoadHighlightColorFn loadHighlightColor;
  @override
  final Duration annotationRetryDelay;
  @override
  final int annotationRetryAttempts;
  @override
  final DateTime Function() clock;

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

  final LoadReadingStateFn loadReadingState;
  final SaveReadingStateFn saveReadingState;
  final LoadLocalReadingPlaceFn loadLocalPlace;
  final SaveLocalReadingPlaceFn saveLocalPlace;
  final DeleteLocalReadingPlaceFn deleteLocalPlace;
  final LoadDeviceNameFn loadDeviceName;

  /// How long the reader rests on a place before it is saved.
  final Duration saveDelay;

  final LoadPdfViewSettingsFn loadViewSettings;
  final SavePdfViewSettingsFn saveViewSettings;
  final LoadReaderSettingsFn loadReaderSettings;
  final SaveReaderSettingsFn saveReaderSettings;
  final LoadPdfMarginTrimFn loadMarginTrim;
  final SavePdfMarginTrimFn saveMarginTrim;

  /// The device's own text size multiple, used if [setWarmthStep] initializes
  /// device-local [ReaderSettings] before an EPUB has been customized (#5482).
  double systemTextScale = 1;

  Orientation _orientation = Orientation.portrait;
  late PdfViewSettings _view = loadViewSettings(_orientation);
  late double _warmth =
      loadReaderSettings()?.warmth ?? ReaderConfig.defaultWarmth;
  late PdfMarginTrim? _marginTrim = loadMarginTrim(marginTrimKey);

  /// The screen's orientation, which picks the [viewSettings] in use. The
  /// page keeps it current.
  Orientation get orientation => _orientation;
  set orientation(Orientation value) {
    if (value == _orientation) return;
    _orientation = value;
    _view = loadViewSettings(value);
    notifyListeners();
  }

  /// How the pages are laid out in the current [orientation].
  PdfViewSettings get viewSettings => _view;

  /// Warm-light color-temperature filter strength shared with the EPUB reader
  /// on this device, from `0.0` (off) to `1.0` (#5482).
  double get warmth => _warmth;

  /// Index in [ReaderConfig.warmthSteps] nearest [warmth] (#5482).
  int get warmthStep =>
      ReaderSettings.nearestStep(ReaderConfig.warmthSteps, _warmth);

  /// Sets the shared device-local warm-light filter to step [step] of
  /// [ReaderConfig.warmthSteps] (#5482).
  void setWarmthStep(int step) {
    final next = ReaderConfig
        .warmthSteps[step.clamp(0, ReaderConfig.warmthSteps.length - 1)];
    if (next == _warmth) return;
    _warmth = next;
    notifyListeners();
    final base =
        loadReaderSettings() ?? ReaderSettings.startingAt(systemTextScale);
    unawaited(
      saveReaderSettings(base.copyWith(warmth: next)).catchError((Object e) {
        debugPrint('PdfReaderController: could not keep warmth: $e');
      }),
    );
  }

  /// Whether the "View" panel is open.
  bool get settingsOpen => _panel == _PdfPanel.settings;

  /// Opens the "View" panel, or closes it when it is open.
  void toggleSettings() => _togglePanel(_PdfPanel.settings);

  /// Closes the "View" panel.
  void closeSettings() => _closePanel(_PdfPanel.settings);

  /// Lays the pages out as [mode].
  void setViewMode(PdfViewMode mode) => _setView(_view.copyWith(mode: mode));

  /// Sizes each page by [fit].
  void setPageFit(PdfPageFit fit) => _setView(_view.copyWith(fit: fit));

  /// Whether the first page stands alone in two-page mode.
  void setCoverAlone(bool alone) => _setView(_view.copyWith(coverAlone: alone));

  /// Recolors the PDF pages as [color] (#4904).
  void setPageColor(PdfPageColor color) =>
      _setView(_view.copyWith(pageColor: color));

  /// Turns white-margin trimming on or off (#4904).
  void setTrimMargins(bool trim) => _setView(_view.copyWith(trimMargins: trim));

  /// The measured margin trim for this PDF, or null until measured off the
  /// first frame (#4904).
  PdfMarginTrim? get marginTrim => _marginTrim;

  /// Records [trim] measured for this PDF and caches it on this device.
  void setMarginTrim(PdfMarginTrim trim) {
    if (trim == _marginTrim) return;
    _marginTrim = trim;
    notifyListeners();
    unawaited(
      saveMarginTrim(marginTrimKey, trim).catchError((Object e) {
        debugPrint('PdfReaderController: could not cache margin trim: $e');
      }),
    );
  }

  /// Marks [pageNumber] (1-based) as an outlier page (such as a full-page
  /// figure or title page) so it is shown whole, updating the on-device cache.
  void markOutlierPage(int pageNumber) {
    final current = _marginTrim;
    if (current == null || current.outlierPages.contains(pageNumber)) return;
    setMarginTrim(current.withOutlier(pageNumber));
  }

  /// Puts the view and warmth back to their defaults: a column scrolled at the
  /// page's width in original colors without trimming margins or warming the
  /// page (#5482). Leaves unrelated EPUB typography settings in
  /// [ReaderSettings] intact.
  void resetView() {
    final warmthChanged = _warmth != ReaderConfig.defaultWarmth;
    _warmth = ReaderConfig.defaultWarmth;
    if (_view != const PdfViewSettings()) {
      _setView(const PdfViewSettings());
    } else if (warmthChanged) {
      notifyListeners();
    }
    final existing = loadReaderSettings();
    if (existing != null && existing.warmth != ReaderConfig.defaultWarmth) {
      unawaited(
        saveReaderSettings(
          existing.copyWith(warmth: ReaderConfig.defaultWarmth),
        ).catchError((Object e) {
          debugPrint('PdfReaderController: could not reset warmth: $e');
        }),
      );
    }
  }

  void _setView(PdfViewSettings view) {
    if (view == _view) return;
    _view = view;
    notifyListeners();
    unawaited(
      saveViewSettings(_orientation, view).catchError((Object e) {
        debugPrint('PdfReaderController: could not keep the view: $e');
      }),
    );
  }

  /// How long typing pauses before an on-device search runs.
  final Duration searchDebounce;

  /// Optional test/override adapter for loading the PDF's outline.
  final LoadPdfOutlineFn? loadOutline;

  /// Optional test/override adapter for running on-device PDF search.
  final SearchPdfFn? searchPdf;

  /// Optional test/override adapter for jumping the viewer to a [PdfLocator].
  final JumpToPdfLocatorFn? jumpToLocator;

  /// Optional test/override adapter for jumping the viewer to a search match.
  final JumpToPdfMatchFn? jumpToMatch;

  LoadPdfOutlineFn? _attachedLoadOutline;
  SearchPdfFn? _attachedSearchPdf;
  JumpToPdfLocatorFn? _attachedJumpToLocator;
  JumpToPdfMatchFn? _attachedJumpToMatch;

  bool _isLoading = true;
  PdfLocator? _start;
  PdfLocator? _here;
  int _pageCount;
  String? _resumeNotice;
  int _generation = 0;

  Timer? _saveTimer;
  PdfLocator? _pending;
  PdfLocator? _saved;

  _PdfPanel _panel = _PdfPanel.none;
  List<BookContentsEntry> _contents = const [];

  // Jump history (#4905): where each jump left from, latest last.
  final _history = <PdfLocator>[];
  PdfLocator? _landing;
  int _jumpInFlight = 0;

  // Ephemeral on-device search state (#4905).
  String _searchQuery = '';
  List<PdfSearchMatch> _searchMatches = const [];
  List<BookSearchHit> _searchHits = const [];
  bool _isSearching = false;
  bool _hasSearched = false;
  bool _hasSearchableText = true;
  Object? _searchError;
  int? _activeSearchIndex;
  int _searchGeneration = 0;
  Timer? _searchDebounceTimer;

  LoadPdfOutlineFn? get _effectiveLoadOutline =>
      loadOutline ?? _attachedLoadOutline;
  SearchPdfFn? get _effectiveSearchPdf => searchPdf ?? _attachedSearchPdf;
  JumpToPdfLocatorFn? get _effectiveJumpToLocator =>
      jumpToLocator ?? _attachedJumpToLocator;
  JumpToPdfMatchFn? get _effectiveJumpToMatch =>
      jumpToMatch ?? _attachedJumpToMatch;

  /// Whether the saved place is still being read.
  bool get isLoading => _isLoading;

  /// Where the PDF opens: the saved place, or null for the first page.
  PdfLocator? get startLocator => _start;

  /// The page showing, counted from 1; 0 before the PDF has opened.
  int get page => _here?.page ?? 0;

  /// The reader's exact current place, or null before the PDF has opened.
  PdfLocator? get currentLocator => _here;

  /// Zero-based page index for `QuarkBookContents.currentChapter`.
  int get currentChapter => page > 0 ? page - 1 : 0;

  /// How many pages the PDF has; 0 before it has opened.
  int get pageCount => _pageCount;

  /// "Picked up where you left off on …" while the PDF opened at a place
  /// another device saved; null otherwise.
  String? get resumeNotice => _resumeNotice;

  /// Whether the Contents / Page thumbnails panel is open.
  bool get contentsOpen => _panel == _PdfPanel.contents;

  /// Whether the Search panel is open.
  bool get searchOpen => _panel == _PdfPanel.search;

  /// The PDF's table of contents mapped from its outline; empty when none.
  List<BookContentsEntry> get contents => _contents;

  /// Whether the PDF has an outline.
  bool get hasOutline => _contents.isNotEmpty;

  /// Whether a jump can be undone with [goBack].
  bool get canGoBack => _history.isNotEmpty;

  /// The 1-based page number [goBack] would return to, or null.
  int? get backPage => _history.lastOrNull?.page;

  /// The exact saved locator [goBack] would restore, or null.
  PdfLocator? get backLocator => _history.lastOrNull;

  /// The current in-book search query.
  String get searchQuery => _searchQuery;

  /// On-device matches for [searchQuery] in page order, with highlight geometry.
  List<PdfSearchMatch> get searchMatches => List.unmodifiable(_searchMatches);

  /// Display hits for `QuarkBookSearchResults`, matching [searchMatches].
  List<BookSearchHit> get searchHits => _searchHits;

  /// Whether an on-device search scan is currently running.
  bool get isSearching => _isSearching;

  /// Whether a search has completed for the current query.
  bool get hasSearched => _hasSearched;

  /// Whether the PDF has an extractable text layer; false for scanned PDFs.
  bool get hasSearchableText => _hasSearchableText;

  /// Empty-state copy shown in `QuarkBookSearchResults` when no hits match.
  String get searchEmptyMessage =>
      _hasSearchableText ? 'No matches' : 'This PDF has no searchable text';

  /// Error from the latest search pass, or null.
  Object? get searchError => _searchError;

  /// Zero-based index of the active match in [searchMatches], or null.
  int? get activeSearchIndex => _activeSearchIndex;

  /// The active search match, or null.
  PdfSearchMatch? get activeSearchMatch {
    final index = _activeSearchIndex;
    if (index == null || index < 0 || index >= _searchMatches.length) {
      return null;
    }
    return _searchMatches[index];
  }

  /// Where the scrubber's thumb sits, 0 to 1: the start of the page showing,
  /// so it lines up with that page's mark.
  double get scrubberPosition =>
      _pageCount == 0 ? 0 : ((page - 1) / _pageCount).clamp(0.0, 1.0);

  List<double> _pageStarts = const [];
  List<String> _pageNames = const [];

  /// Where each page starts along the scrubber, 0 to 1, one per page.
  List<double> get pageStarts {
    if (_pageStarts.length != _pageCount) {
      _pageStarts = [for (var i = 0; i < _pageCount; i++) i / _pageCount];
    }
    return _pageStarts;
  }

  /// Each page's name on the scrubber, "Page 1" on, one per page.
  List<String> get pageNames {
    if (_pageNames.length != _pageCount) {
      _pageNames = [for (var i = 1; i <= _pageCount; i++) 'Page $i'];
    }
    return _pageNames;
  }

  /// The page, counted from 1, at [fraction] (0 to 1) along the scrubber.
  int pageAt(double fraction) => _pageCount == 0
      ? 1
      : (fraction * _pageCount).floor().clamp(0, _pageCount - 1) + 1;

  /// How far through the PDF [place] is, as the library shows it: the page
  /// over the page count, so the last page reads as all of it.
  double progressAt(PdfLocator place) =>
      _pageCount == 0 ? 0 : (place.page / _pageCount).clamp(0.0, 1.0);

  /// Binds live viewer jump callbacks so navigation works as soon as the page
  /// mounts.
  void attachNavigator({
    JumpToPdfLocatorFn? jumpToLocator,
    JumpToPdfMatchFn? jumpToMatch,
  }) {
    _attachedJumpToLocator = jumpToLocator;
    _attachedJumpToMatch = jumpToMatch;
  }

  /// Attaches a loaded PDF document's outline, search, and jump adapters and
  /// loads the outline (#4905).
  Future<void> attachDocument({
    required int pageCount,
    LoadPdfOutlineFn? loadOutline,
    SearchPdfFn? searchPdf,
    JumpToPdfLocatorFn? jumpToLocator,
    JumpToPdfMatchFn? jumpToMatch,
  }) async {
    final generation = _generation;
    if (pageCount > 0) _pageCount = pageCount;
    _attachedLoadOutline = loadOutline;
    _attachedSearchPdf = searchPdf;
    if (jumpToLocator != null) _attachedJumpToLocator = jumpToLocator;
    if (jumpToMatch != null) _attachedJumpToMatch = jumpToMatch;
    await _loadOutline(generation);
  }

  /// Clears live viewer callbacks when the owning page disposes.
  void detachDocument() {
    _attachedLoadOutline = null;
    _attachedSearchPdf = null;
    _attachedJumpToLocator = null;
    _attachedJumpToMatch = null;
  }

  /// Reads the reader's saved place and this device's name together, plus any
  /// pre-injected outline. A place that cannot be read opens the PDF at its
  /// first page.
  Future<void> load() async {
    final generation = ++_generation;
    _warmth = loadReaderSettings()?.warmth ?? ReaderConfig.defaultWarmth;
    _isLoading = true;
    _resumeNotice = null;
    resetAnnotations();
    notifyListeners();
    Object? marksError;
    final marks = listAnnotations(path, serial: serial).then(
      (list) => list,
      onError: (Object e) {
        marksError = e;
        return const <ReadingAnnotation>[];
      },
    );
    final state = loadReadingState(
      path,
      serial: serial,
    ).then<ReadingState?>((state) => state, onError: (Object _) => null);
    final localFuture = loadLocalPlace(
      path,
      serial: serial,
    ).then<LocalReadingPlace?>((place) => place, onError: (Object _) => null);
    final here = loadDeviceName().then(
      trimReadingDeviceName,
      onError: (Object _) => '',
    );
    final outlineFuture = loadOutline == null
        ? null
        : loadOutline!().then<List<BookContentsEntry>>(
            (entries) => entries,
            onError: (Object _) => const <BookContentsEntry>[],
          );
    final saved = await state;
    final localEntry = await localFuture;
    final deviceName = await here;
    final outline = outlineFuture == null ? null : await outlineFuture;
    final loadedMarks = await marks;
    if (generation != _generation || isDisposed) return;
    setLoadedAnnotations(loadedMarks, marksError);
    if (outline != null) _contents = List.unmodifiable(outline);

    final merge = resolveBookOfflinePosition(
      local: localEntry,
      remote: saved,
      remoteReachable: saved != null,
    );
    final winningLocator = PdfLocator.parse(merge.winningLocator);
    switch (merge.resolution) {
      case BookOfflinePositionResolution.pushLocal:
        _start = winningLocator;
        _saved = null;
        _pending = winningLocator;
        unawaited(flush());
      case BookOfflinePositionResolution.keepLocal:
        _start = winningLocator;
        _saved = localEntry?.pendingSync == true ? null : winningLocator;
      case BookOfflinePositionResolution.adoptRemote:
        _start = winningLocator;
        _saved = winningLocator;
        if (saved != null && saved.locator.isNotEmpty) {
          unawaited(
            saveLocalPlace(
              path,
              LocalReadingPlace(
                locator: saved.locator,
                progress: saved.progress,
                updatedAt: saved.updatedAt?.toUtc() ?? clock().toUtc(),
                deviceName: saved.deviceName,
                pendingSync: false,
              ),
              serial: serial,
            ).catchError((Object _) {}),
          );
        }
      case BookOfflinePositionResolution.clearLocal:
        _start = null;
        _saved = null;
        unawaited(
          deleteLocalPlace(path, serial: serial).catchError((Object _) {}),
        );
      case BookOfflinePositionResolution.alreadyInSync:
        _start = winningLocator;
        _saved = winningLocator;
    }

    final savedOn = merge.winningDeviceName.trim();
    // Only a place another device saved needs saying; a device that cannot
    // name itself cannot tell, so it says nothing.
    if (_start != null &&
        merge.resolution == BookOfflinePositionResolution.adoptRemote &&
        savedOn.isNotEmpty &&
        deviceName.isNotEmpty &&
        savedOn != deviceName) {
      _resumeNotice = 'Picked up where you left off on $savedOn';
    }
    _isLoading = false;
    notifyListeners();
  }

  Future<void> _loadOutline(int generation) async {
    final loader = _effectiveLoadOutline;
    if (loader == null) {
      notifyListeners();
      return;
    }
    try {
      final entries = await loader();
      if (generation != _generation || isDisposed) return;
      _contents = List.unmodifiable(entries);
    } catch (_) {
      if (generation != _generation || isDisposed) return;
      _contents = const [];
    }
    notifyListeners();
  }

  /// Hides [resumeNotice].
  void dismissNotice() {
    if (_resumeNotice == null) return;
    _resumeNotice = null;
    notifyListeners();
  }

  /// Opens the Contents / Page thumbnails panel, or closes it when open.
  void toggleContents() => _togglePanel(_PdfPanel.contents);

  /// Closes the Contents / Page thumbnails panel.
  void closeContents() => _closePanel(_PdfPanel.contents);

  /// Opens the Search panel, or closes it when open.
  void toggleSearch() => _togglePanel(_PdfPanel.search);

  /// Opens the Search panel without toggling it closed.
  void openSearch() {
    if (_panel == _PdfPanel.search) return;
    _panel = _PdfPanel.search;
    notifyListeners();
  }

  /// Closes the Search panel without forgetting loaded results or active match.
  void closeSearch() => _closePanel(_PdfPanel.search);

  void _togglePanel(_PdfPanel panel) {
    _panel = _panel == panel ? _PdfPanel.none : panel;
    notifyListeners();
  }

  void _closePanel(_PdfPanel panel) {
    if (_panel != panel) return;
    _panel = _PdfPanel.none;
    notifyListeners();
  }

  /// Jumps to 1-based [targetPage], recording the origin [PdfLocator] for the
  /// "Back to page…" chip.
  Future<void> goToPage(int targetPage, {bool closeContents = false}) async {
    if (closeContents) _panel = _PdfPanel.none;
    if (_pageCount <= 0 || targetPage < 1 || targetPage > _pageCount) {
      if (closeContents) notifyListeners();
      return;
    }
    await _jumpTo(PdfLocator(page: targetPage));
  }

  /// Goes to [entry] from the PDF's outline and closes the Contents panel.
  Future<void> goToEntry(BookContentsEntry entry) async {
    _panel = _PdfPanel.none;
    if (entry.chapter < 0 || entry.chapter >= _pageCount) {
      notifyListeners();
      return;
    }
    await _jumpTo(PdfLocator(page: entry.chapter + 1));
  }

  /// Goes to the page at [fraction] (0 to 1) along the scrubber and records
  /// jump history.
  Future<void> goToFraction(double fraction) => goToPage(pageAt(fraction));

  /// Goes to the 0-based page [index] from the scrubber's Previous/Next
  /// buttons and records jump history.
  Future<void> goToPageIndex(int index) => goToPage(index + 1);

  /// Returns to the exact [PdfLocator] saved before the latest jump.
  Future<void> goBack() async {
    if (_history.isEmpty) return;
    final back = _history.removeLast();
    _landing = _history.isEmpty ? null : back;
    _here = back;
    _resumeNotice = null;
    _scheduleSave(back);
    notifyListeners();
    await _dispatchJump(back);
  }

  /// Forgets all saved jumps and hides the "Back to page…" chip.
  void forgetJumps() {
    if (_history.isEmpty) return;
    _history.clear();
    _landing = null;
    notifyListeners();
  }

  Future<void> _jumpTo(
    PdfLocator target, {
    bool recordOrigin = true,
    PdfSearchMatch? match,
  }) async {
    if (recordOrigin) {
      final from = _here ?? _start ?? const PdfLocator(page: 1);
      _history.add(from);
      if (_history.length > BookReaderConfig.keptJumps) _history.removeAt(0);
    }
    _landing = target;
    _here = target;
    _resumeNotice = null;
    _scheduleSave(target);
    notifyListeners();
    await _dispatchJump(target, match: match);
  }

  Future<void> _dispatchJump(PdfLocator target, {PdfSearchMatch? match}) async {
    _jumpInFlight++;
    try {
      if (match != null && _effectiveJumpToMatch != null) {
        await _effectiveJumpToMatch!(match);
      } else if (_effectiveJumpToLocator != null) {
        await _effectiveJumpToLocator!(target);
      }
    } finally {
      _jumpInFlight--;
    }
  }

  /// Updates the in-book search query and schedules a debounced on-device
  /// search.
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
  /// any pending debounce or in-flight scan.
  Future<void> submitSearch([String? query]) {
    _searchDebounceTimer?.cancel();
    if (query != null) _searchQuery = query;
    return _runSearch(_searchQuery.trim());
  }

  /// Opens Search pre-populated with [selectedText] and runs the search
  /// immediately (#4905).
  Future<void> searchForSelection(String selectedText) {
    _searchDebounceTimer?.cancel();
    var normalized = selectedText.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (normalized.runes.length > BookReaderConfig.maxSearchQuery) {
      normalized = String.fromCharCodes(
        normalized.runes.take(BookReaderConfig.maxSearchQuery),
      );
    }
    _panel = _PdfPanel.search;
    _searchQuery = normalized;
    return _runSearch(normalized);
  }

  /// Retries the latest search after an error.
  Future<void> retrySearch() => submitSearch();

  /// Closes the search panel, jumps to match [index], highlights it, and
  /// records the origin page for "Back to page…".
  Future<void> selectSearchHit(int index) async {
    if (index < 0 || index >= _searchMatches.length) return;
    _panel = _PdfPanel.none;
    await _goToSearchMatch(index);
  }

  /// Steps to the next search match with wrap-around, keeping the results
  /// panel closed.
  Future<void> nextSearchMatch() async {
    if (_searchMatches.isEmpty) return;
    final current = _activeSearchIndex;
    final next = current == null || current + 1 >= _searchMatches.length
        ? 0
        : current + 1;
    await _goToSearchMatch(next);
  }

  /// Steps to the previous search match with wrap-around, keeping the results
  /// panel closed.
  Future<void> previousSearchMatch() async {
    if (_searchMatches.isEmpty) return;
    final current = _activeSearchIndex;
    final prev = current == null || current <= 0
        ? _searchMatches.length - 1
        : current - 1;
    await _goToSearchMatch(prev);
  }

  /// Clears the search query, results, active highlight, and closes Search.
  void clearSearch() {
    _searchDebounceTimer?.cancel();
    _searchGeneration++;
    _searchQuery = '';
    _resetSearchResults();
    if (_panel == _PdfPanel.search) _panel = _PdfPanel.none;
    notifyListeners();
  }

  void _resetSearchResults() {
    _searchMatches = const [];
    _searchHits = const [];
    _isSearching = false;
    _hasSearched = false;
    _searchError = null;
    _activeSearchIndex = null;
  }

  Future<void> _runSearch(String trimmed) async {
    final searchGen = ++_searchGeneration;
    final docGen = _generation;
    if (trimmed.runes.length < BookReaderConfig.minSearchQuery) {
      _resetSearchResults();
      notifyListeners();
      return;
    }
    final searcher = _effectiveSearchPdf;
    if (searcher == null) {
      _resetSearchResults();
      notifyListeners();
      return;
    }
    final query = _clampedSearchQuery(trimmed);
    _resetSearchResults();
    _isSearching = true;
    notifyListeners();

    bool isCanceled() =>
        searchGen != _searchGeneration || docGen != _generation || isDisposed;

    try {
      final result = await searcher(query, isCanceled: isCanceled);
      if (isCanceled()) return;
      _searchMatches = List.unmodifiable(result.matches);
      _searchHits = List.unmodifiable([
        for (final match in result.matches) match.hit,
      ]);
      _hasSearchableText = result.hasSearchableText;
      _hasSearched = true;
    } catch (e) {
      if (isCanceled()) return;
      _searchError = e;
    } finally {
      if (!isCanceled()) {
        _isSearching = false;
        notifyListeners();
      }
    }
  }

  Future<void> _goToSearchMatch(int index) async {
    if (index < 0 || index >= _searchMatches.length) return;
    final match = _searchMatches[index];
    final recordOrigin = _activeSearchIndex == null || _history.isEmpty;
    _activeSearchIndex = index;
    await _jumpTo(
      PdfLocator(page: match.pageNumber),
      recordOrigin: recordOrigin,
      match: match,
    );
  }

  static String _clampedSearchQuery(String query) {
    final trimmed = query.trim();
    if (trimmed.runes.length <= BookReaderConfig.maxSearchQuery) return trimmed;
    return String.fromCharCodes(
      trimmed.runes.take(BookReaderConfig.maxSearchQuery),
    );
  }

  late BookHighlightColor _highlightColor = loadHighlightColor();

  @override
  int get annotationGeneration => _generation;

  /// The highlight color last chosen, which a new highlight takes. It starts
  /// from the book reader's saved choice and is kept for this PDF.
  // ponytail: not written back to the book reader's settings, which would pin
  // its starting look; share it once colors move out of ReaderSettings.
  BookHighlightColor get lastHighlightColor => _highlightColor;

  /// Where [annotation] starts.
  static PdfTextLocator? _startOf(ReadingAnnotation annotation) =>
      PdfTextLocator.parse(annotation.startLocator) ??
      switch (PdfLocator.parse(annotation.startLocator)) {
        final place? => PdfTextLocator(page: place.page, offset: 0),
        null => null,
      };

  @override
  int compareAnnotations(ReadingAnnotation a, ReadingAnnotation b) {
    final aAt = _startOf(a);
    final bAt = _startOf(b);
    if (aAt != null && bAt != null) {
      final byPlace = aAt.compareTo(bAt);
      if (byPlace != 0) return byPlace;
    }
    final aTime = a.createdAt;
    final bTime = b.createdAt;
    if (aTime != null && bTime != null) return aTime.compareTo(bTime);
    return a.id.compareTo(b.id);
  }

  /// Highlights ready to draw over pdfrx's pages.
  List<PdfHighlight> get pdfHighlights => [
    for (final annotation in annotations)
      if (annotation.kind == ReadingAnnotationKind.highlight)
        if (PdfTextLocator.parse(annotation.startLocator) case final start?
            when start.rects.isNotEmpty)
          PdfHighlight(
            id: annotation.id,
            page: start.page,
            rects: start.rects,
            color: annotation.color,
            note: annotation.note,
            text: annotation.excerpt,
          ),
  ];

  /// The bookmark on the page showing, or null.
  ReadingAnnotation? get currentPageBookmark {
    for (final annotation in annotations) {
      if (annotation.kind == ReadingAnnotationKind.bookmark &&
          _startOf(annotation)?.page == page) {
        return annotation;
      }
    }
    return null;
  }

  /// Whether the page showing carries a bookmark.
  bool get isCurrentPageBookmarked => currentPageBookmark != null;

  /// Bookmarks the page showing, or removes its bookmark.
  Future<void> toggleBookmark() async {
    final existing = currentPageBookmark;
    if (existing != null) return removeAnnotation(existing.id);
    if (page < 1) return;
    final here = PdfLocator(page: page);
    final now = clock().toUtc();
    await saveAnnotationOptimistic(
      ReadingAnnotation(
        id: generateId(),
        deviceSerial: serial ?? '',
        relPath: path,
        kind: ReadingAnnotationKind.bookmark,
        startLocator: here.encode(),
        progress: progressAt(here),
        createdAt: now,
        updatedAt: now,
      ),
      previous: null,
      failureAction: 'save your bookmark',
    );
  }

  /// Highlights characters [start] to [end] of [page] (1-based), drawn over
  /// [rects] (fractions of the page), in [color] or [lastHighlightColor],
  /// with an optional [note]. Returns the mark, or null when it could not
  /// be saved.
  Future<ReadingAnnotation?> addHighlight({
    required int page,
    required int start,
    required int end,
    required List<Rect> rects,
    required String text,
    BookHighlightColor? color,
    String note = '',
  }) async {
    if (color != null) _highlightColor = color;
    final from = PdfTextLocator(page: page, offset: start, rects: rects);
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
      startLocator: from.encode(),
      endLocator: PdfTextLocator(page: page, offset: end).encode(),
      progress: progressAt(from.place),
      excerpt: clampAnnotationRunes(text, ReadingAnnotation.maxExcerptChars),
      note: trimmedNote,
      color: color ?? _highlightColor,
      createdAt: now,
      updatedAt: now,
    );
    final ok = await saveAnnotationOptimistic(
      created,
      previous: null,
      failureAction: trimmedNote.isEmpty
          ? 'save your highlight'
          : 'save your note',
    );
    return ok ? findAnnotation(created.id) ?? created : null;
  }

  /// Changes highlight [id] to [color], which new highlights then take.
  Future<void> recolorHighlight(String id, BookHighlightColor color) {
    _highlightColor = color;
    return saveHighlightColor(id, color);
  }

  /// Whether the Notebook panel is open.
  bool get notebookOpen => _panel == _PdfPanel.notebook;

  /// Opens the Notebook panel, or closes it when open.
  void toggleNotebook() => _togglePanel(_PdfPanel.notebook);

  /// Closes the Notebook panel.
  void closeNotebook() => _closePanel(_PdfPanel.notebook);

  /// The PDF's name without its folder or extension, heading the notebook.
  String get title {
    final name = path.split('/').last;
    final dot = name.lastIndexOf('.');
    return dot > 0 ? name.substring(0, dot) : name;
  }

  /// The marks for `QuarkBookNotebook`, under the page each starts on.
  List<BookNotebookEntry> get notebookEntries => [
    for (final annotation in annotations)
      BookNotebookEntry(
        id: annotation.id,
        kind: annotation.kind == ReadingAnnotationKind.bookmark
            ? BookNotebookEntryKind.bookmark
            : BookNotebookEntryKind.highlight,
        chapterTitle: switch (_startOf(annotation)) {
          final at? => 'Page ${at.page}',
          null => 'Marks',
        },
        excerpt: annotation.excerpt,
        note: annotation.note,
        color: annotation.kind == ReadingAnnotationKind.highlight
            ? annotation.color
            : null,
        locationLabel: '${(annotation.progress * 100).round()}%',
      ),
  ];

  @override
  String get notebookMarkdown =>
      buildBookNotebookMarkdown(title: title, entries: notebookEntries);

  @override
  String get notebookFileName => bookNotebookFileName(title);

  /// Jumps to mark [id] from the notebook, closing it and leaving a "Back to
  /// page…" chip.
  Future<void> goToAnnotation(String id) async {
    final annotation = findAnnotation(id);
    final at = annotation == null ? null : _startOf(annotation);
    if (at == null || (_pageCount > 0 && at.page > _pageCount)) return;
    _panel = _PdfPanel.none;
    await _jumpTo(at.place);
  }

  /// Records [place] in a PDF of [pageCount] pages as where the reader is,
  /// and saves it once they rest there for [saveDelay].
  void showPlace(PdfLocator place, int pageCount) {
    final turned = place.page != page || pageCount != _pageCount;
    // Turning away from the page it opened on answers the notice.
    if (_here != null && place.page != _here!.page) _resumeNotice = null;
    _here = place;
    _pageCount = pageCount;
    var historyCleared = false;
    final landing = _landing;
    if (landing != null &&
        _jumpInFlight == 0 &&
        (place.page - landing.page).abs() >= readOnPages) {
      _history.clear();
      _landing = null;
      historyCleared = true;
    }
    if (turned || historyCleared) notifyListeners();
    _scheduleSave(place);
  }

  void _scheduleSave(PdfLocator place) {
    _saveTimer?.cancel();
    _pending = place == _saved ? null : place;
    if (_pending != null) {
      _saveTimer = Timer(saveDelay, () => unawaited(flush()));
    }
  }

  /// Saves a place still waiting for [saveDelay] now. Always caches the place
  /// locally with `pendingSync: true` first so offline reading syncs back when
  /// the connection returns (#4920).
  Future<void> flush() async {
    _saveTimer?.cancel();
    final place = _pending;
    _pending = null;
    if (place == null) return;
    final encoded = place.encode();
    final progress = progressAt(place);
    final updatedAt = clock().toUtc();
    final deviceName = await loadDeviceName().then(
      trimReadingDeviceName,
      onError: (Object _) => '',
    );
    final localEntry = LocalReadingPlace(
      locator: encoded,
      progress: progress,
      updatedAt: updatedAt,
      deviceName: deviceName,
      pendingSync: true,
    );
    try {
      await saveLocalPlace(path, localEntry, serial: serial);
      if (BookOfflineController.instance.started) {
        unawaited(BookOfflineController.instance.refreshPendingCount());
      }
    } catch (e) {
      debugPrint('PdfReaderController: could not cache local place: $e');
    }
    try {
      final stored = identical(saveReadingState, ReadingStateService.save)
          ? await ReadingStateService.save(
              path,
              serial: serial,
              locator: encoded,
              progress: progress,
              deviceName: deviceName.isEmpty ? null : deviceName,
              clientUpdatedAt: updatedAt,
            )
          : await saveReadingState(
              path,
              serial: serial,
              locator: encoded,
              progress: progress,
            );
      final remoteTime = stored.updatedAt?.toUtc();
      final remoteWon =
          remoteTime != null &&
          remoteTime.isAfter(updatedAt) &&
          stored.locator.isNotEmpty &&
          (stored.locator != encoded || stored.progress != progress);
      if (remoteWon) {
        _saved = stored.pdfLocator ?? place;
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
        _saved = place;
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
      debugPrint('PdfReaderController: could not save the place: $e');
    }
  }

  @override
  void dispose() {
    _searchDebounceTimer?.cancel();
    _searchGeneration++;
    // Closing the PDF saves where it was left.
    unawaited(flush());
    _generation++;
    detachDocument();
    super.dispose();
  }
}

enum _PdfPanel { none, settings, contents, search, notebook }
