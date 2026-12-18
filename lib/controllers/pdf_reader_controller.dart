import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show Orientation;
import 'package:quark/controllers/book_reader_controller.dart'
    show LoadDeviceNameFn, LoadReadingStateFn, SaveReadingStateFn;
import 'package:quark/models/pdf_locator.dart';
import 'package:quark/models/pdf_view_settings.dart';
import 'package:quark/models/reading_state.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/reading_state_service.dart';
import 'package:quark/utils/book_reader_config.dart';
import 'package:quark/utils/pdf_margin_trim.dart';
import 'package:quark/utils/pdf_reader_utils.dart';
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
class PdfReaderController extends ChangeNotifier with SafeNotifier {
  /// Creates the state for the PDF at [path] on the drive [serial], null
  /// for the internal drive.
  PdfReaderController({
    required this.path,
    this.serial,
    this.loadReadingState = ReadingStateService.get,
    this.saveReadingState = ReadingStateService.save,
    this.loadDeviceName = readingDeviceName,
    this.saveDelay = BookReaderConfig.saveDelay,
    this.loadViewSettings = _storedViewSettings,
    this.saveViewSettings = _storeViewSettings,
    this.loadMarginTrim = _storedMarginTrim,
    this.saveMarginTrim = _storeMarginTrim,
    this.searchDebounce = BookReaderConfig.searchDebounce,
    this.loadOutline,
    this.searchPdf,
    this.jumpToLocator,
    this.jumpToMatch,
    int initialPageCount = 0,
  }) : _pageCount = initialPageCount;

  /// How many pages the reader reads on from where a jump landed before the
  /// jump history clears automatically.
  static const int readOnPages = 3;

  static PdfViewSettings _storedViewSettings(Orientation orientation) =>
      AppSettings.instance.pdfViewSettings(orientation);

  static Future<void> _storeViewSettings(
    Orientation orientation,
    PdfViewSettings settings,
  ) => AppSettings.instance.setPdfViewSettings(orientation, settings);

  static PdfMarginTrim? _storedMarginTrim(String bookKey) =>
      AppSettings.instance.pdfMarginTrim(bookKey);

  static Future<void> _storeMarginTrim(String bookKey, PdfMarginTrim trim) =>
      AppSettings.instance.setPdfMarginTrim(bookKey, trim);

  /// The device-local cache key for this PDF's margin trim (#4904).
  String get marginTrimKey =>
      '${AppSettings.instance.activeHost ?? ''}\u0000${serial ?? ''}\u0000$path';

  /// The PDF's files-relative path.
  final String path;

  /// The drive the PDF is on; null for the internal drive.
  final String? serial;

  final LoadReadingStateFn loadReadingState;
  final SaveReadingStateFn saveReadingState;
  final LoadDeviceNameFn loadDeviceName;

  /// How long the reader rests on a place before it is saved.
  final Duration saveDelay;

  final LoadPdfViewSettingsFn loadViewSettings;
  final SavePdfViewSettingsFn saveViewSettings;
  final LoadPdfMarginTrimFn loadMarginTrim;
  final SavePdfMarginTrimFn saveMarginTrim;

  Orientation _orientation = Orientation.portrait;
  late PdfViewSettings _view = loadViewSettings(_orientation);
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

  /// Puts the view back to its defaults, a column scrolled at the page's
  /// width in original colors without trimming margins.
  void resetView() => _setView(const PdfViewSettings());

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
    _isLoading = true;
    _resumeNotice = null;
    notifyListeners();
    final state = loadReadingState(
      path,
      serial: serial,
    ).then<ReadingState?>((state) => state, onError: (Object _) => null);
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
    final deviceName = await here;
    final outline = outlineFuture == null ? null : await outlineFuture;
    if (generation != _generation || isDisposed) return;
    _start = saved?.pdfLocator;
    _saved = _start;
    if (outline != null) _contents = List.unmodifiable(outline);
    final savedOn = saved?.deviceName.trim() ?? '';
    // Only a place another device saved needs saying; a device that cannot
    // name itself cannot tell, so it says nothing.
    if (_start != null &&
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

  /// Saves a place still waiting for [saveDelay] now. A save that fails is
  /// dropped; the next move saves again.
  Future<void> flush() async {
    _saveTimer?.cancel();
    final place = _pending;
    _pending = null;
    if (place == null) return;
    try {
      await saveReadingState(
        path,
        serial: serial,
        locator: place.encode(),
        progress: progressAt(place),
      );
      _saved = place;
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

enum _PdfPanel { none, settings, contents, search }
