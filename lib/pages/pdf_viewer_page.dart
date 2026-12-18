import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:quark/controllers/pdf_reader_controller.dart';
import 'package:quark/models/pdf_locator.dart';
import 'package:quark/models/pdf_margin_bounds.dart';
import 'package:quark/models/pdf_view_settings.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/utils/book_reader_config.dart';
import 'package:quark/utils/book_selection_actions.dart';
import 'package:quark/utils/browser_pdf_viewer.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/file_viewer_actions.dart';
import 'package:quark/utils/pdf_margin_finder.dart';
import 'package:quark/utils/pdf_reader_utils.dart';
import 'package:quark/utils/reader_config.dart';
import 'package:quark/widgets/book_reader/book_reader_menu.dart';
import 'package:quark/widgets/layout/file_viewer_chrome.dart';
import 'package:quark/widgets/pdf_viewer/pdf_bytes_view.dart';
import 'package:quark/widgets/pdf_viewer/pdf_page_color_filter.dart';
import 'package:quark/widgets/pdf_viewer/pdf_reader_body.dart';
import 'package:quark/widgets/pdf_viewer/pdf_view_layout.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:url_launcher/url_launcher.dart';

/// The PDF reader for a PDF on the Quark (#1184, #4902, #4905): Quark's own
/// reader on every platform, the web included, wearing the book reader's
/// chrome.
///
/// pdfrx draws the pages in a scrolling, zoomable column with its scroll
/// thumb, which shows the page number. It reads the download endpoint
/// itself, authenticated by the session's `Authorization` header, and asks
/// for byte ranges, so a large PDF opens before it has all arrived and is
/// never held whole in memory. In a browser pdfrx sizes the file from the
/// first range's `Content-Range`, or, when it cannot read that header (a
/// Quark on another origin does not expose it), from a `HEAD`, which the
/// download endpoint answers (#4901).
///
/// As in the book reader (#4842, #4846, #4876, #4905), the top bar holds back,
/// the file's name, **Search in book** (`reader_search`), **Contents**
/// (`reader_contents`), and a "More" menu with Download and, off the web,
/// Open with…. On a web browser that shows PDFs itself, the menu also offers
/// Open in the browser's viewer, for printing or filling in a form. Tapping
/// the middle of the page hides the bar and the page scrubber along the
/// bottom, and tapping it again brings them back; with a screen reader on,
/// they stay.
///
/// **Contents** shows the PDF's outline inside [QuarkBookContents] with a
/// switch to page thumbnails and **Go to page** ([QuarkBookPageThumbnails]);
/// a PDF with no outline opens straight to page thumbnails. **Search in book**
/// runs entirely on-device through pdfrx inside [QuarkBookSearchResults],
/// highlighting matches on the page and offering a compact match stepper bar.
/// Selecting text opens [QuarkBookSelectionMenu] with Copy, Search in book,
/// Search the web, and (on iOS/Android) Share. Every jump leaves a "Back to
/// page…" [QuarkBookBackChip] that returns to the exact saved [PdfLocator].
///
/// The Aa button in the bar opens the "View" panel (#4903, #4904), a
/// [QuarkReaderSettingsSheet] under the page on a phone and beside it on a
/// wide screen. Its [QuarkReaderPdfViewControl] lays the pages out one at a
/// time, two side by side, or in one scrolling column, fitted whole or to
/// the page's width (see [pdfLayoutFor]), with a "Trim margins" switch that
/// measures where the ink sits on a low-resolution sample of pages off the
/// first frame and zooms past empty white borders while keeping outlier
/// pages (full-page figures, title pages) whole. Its
/// [QuarkReaderPdfPageColorControl] applies a Sepia or Dark color filter
/// over pdfrx's pages and themes the chrome to match without modifying the
/// file. The choices are kept on this device, apart for upright and
/// sideways, and the reader's page stays put when they change. One or two
/// at a time, a tap on the left or right third of the page, a swipe, or
/// Left, Right, Page Up, Page Down or Space turns the page; a tap turns
/// nothing while the page is zoomed in. Double-tapping zooms in, and again
/// back out; pinching zooms freely. Under reduced motion pages and zoom
/// jump rather than slide.
///
/// The PDF opens where the reader left off, on any device: a
/// [PdfReaderController] reads and saves the page and the place on it
/// through the reading API, and says so when the place came from another
/// device.
///
/// [PdfViewerPage.bytes] shows a PDF already in memory, such as a saved
/// version of a file (#4715): pdfrx draws it with no reader around it, and
/// with no path behind it the bar offers neither Contents, Search, Download
/// nor "Open with…".
///
/// Key prefixes: `reader_search`, `reader_contents`, `reader_settings`, and
/// those of [BookReaderMenu], [QuarkReaderPdfViewControl],
/// [QuarkReaderPdfPageColorControl], [QuarkBookContents],
/// [QuarkBookPageThumbnails], [QuarkBookSearchResults],
/// [QuarkBookSelectionMenu], and [QuarkBookBackChip].
class PdfViewerPage extends StatefulWidget {
  /// The file's path on the Quark; empty for a [PdfViewerPage.bytes].
  final String filePath;

  /// The PDF itself, for a [PdfViewerPage.bytes]; null reads [filePath].
  final Uint8List? bytes;

  /// The device the file is on; null lets the Quark pick.
  final String? serial;

  /// The file name shown in the app bar and used for a download.
  final String name;

  /// Closes the viewer from its back button. Null leaves the app bar's own,
  /// which pops the route this viewer was pushed on.
  final VoidCallback? onClose;

  /// The reader's state; a test passes one with fake services.
  final PdfReaderController? controller;

  /// Opens a web address in a new browser tab; a test passes a fake.
  final void Function(Uri uri) openInBrowser;

  /// Reads whether PDF reading tips have already been seen on this device;
  /// [AppSettings.pdfReaderTipsSeen] by default.
  final bool Function()? loadTipsSeen;

  /// Persists that PDF reading tips have been seen on this device;
  /// [AppSettings.setPdfReaderTipsSeen] by default.
  final Future<void> Function(bool seen)? saveTipsSeen;

  /// Builds a page thumbnail for the Pages grid; null uses pdfrx's
  /// [PdfPageView]. A test passes a placeholder to avoid native rendering.
  final BookPageThumbnailBuilder? thumbnailBuilder;

  const PdfViewerPage({
    super.key,
    required this.filePath,
    required this.name,
    this.serial,
    this.onClose,
    this.controller,
    this.openInBrowser = _launch,
    this.loadTipsSeen,
    this.saveTipsSeen,
    this.thumbnailBuilder,
  }) : bytes = null;

  /// Shows the PDF [bytes], read-only, titled [name].
  const PdfViewerPage.bytes({
    super.key,
    required Uint8List this.bytes,
    required this.name,
    this.onClose,
  }) : filePath = '',
       serial = null,
       controller = null,
       openInBrowser = _launch,
       loadTipsSeen = null,
       saveTipsSeen = null,
       thumbnailBuilder = null;

  static void _launch(Uri uri) =>
      launchUrl(uri, mode: LaunchMode.externalApplication);

  @override
  State<PdfViewerPage> createState() => _PdfViewerPageState();
}

typedef _LayoutKey = (PdfViewMode, PdfPageFit, bool, bool, PdfMarginBounds?);

class _PdfViewerPageState extends State<PdfViewerPage>
    with WidgetsBindingObserver {
  late final PdfReaderController? _reader = widget.bytes != null
      ? null
      : widget.controller ??
            PdfReaderController(path: widget.filePath, serial: widget.serial);

  late bool _tipsVisible =
      widget.bytes == null && !(widget.loadTipsSeen ?? _defaultLoadTipsSeen)();

  final _pdf = PdfViewerController();
  PdfDocument? _document;

  /// Built again only when the view, reduced motion, palettes or active trim
  /// bounds change: pdfrx compares its builders by identity, so fresh
  /// closures on every rebuild would read as changed parameters.
  PdfViewerParams? _params;
  (PdfViewSettings, bool, QuarkReaderPalettes, PdfMarginBounds?)? _paramsFor;

  /// The layout-affecting view last laid out, to keep the page when layout
  /// changes without jumping on a pure color-filter change.
  _LayoutKey? _layoutKey;

  bool _measuring = false;
  int _measureGeneration = 0;
  PdfPageRenderCancellationToken? _activeMeasureToken;

  final Set<int> _checkedOutlierPages = {};
  int _outlierGeneration = 0;
  PdfPageRenderCancellationToken? _activeOutlierToken;
  int? _lastOutlierPage;

  bool _barsVisible = true;
  bool _hasSelection = false;
  String _selectedText = '';
  int _selectionSeq = 0;

  /// Whether the pages have moved to the saved place; until then a move is
  /// pdfrx laying out, not the reader reading.
  bool _placed = false;

  static bool _defaultLoadTipsSeen() => AppSettings.instance.pdfReaderTipsSeen;

  static Future<void> _defaultSaveTipsSeen(bool seen) =>
      AppSettings.instance.setPdfReaderTipsSeen(seen);

  void _dismissTips() {
    if (_tipsVisible) setState(() => _tipsVisible = false);
    unawaited((widget.saveTipsSeen ?? _defaultSaveTipsSeen)(true));
  }

  List<PdfSearchMatch> _lastPaintedMatches = const [];
  int? _lastPaintedActiveIndex;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _reader?.attachNavigator(
      jumpToLocator: _jumpToLocator,
      jumpToMatch: _jumpToMatch,
    );
    _reader?.load();
    _reader?.addListener(_onReaderChanged);
    _layoutKey = _reader == null ? null : _layoutKeyOf(_reader);
    _pdf.addListener(_recordPlace);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reader?.orientation = MediaQuery.orientationOf(context);
  }

  @override
  void didChangeAccessibilityFeatures() => setState(() {});

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _cancelMarginMeasure();
    _cancelOutlierCheck();
    _reader?.removeListener(_onReaderChanged);
    _pdf.removeListener(_recordPlace);
    _reader?.detachDocument();
    if (widget.controller == null) _reader?.dispose();
    super.dispose();
  }

  _LayoutKey _layoutKeyOf(PdfReaderController reader) {
    final view = reader.viewSettings;
    return (
      view.mode,
      view.fit,
      view.coverAlone,
      view.trimMargins,
      view.trimMargins ? reader.marginBounds : null,
    );
  }

  Future<void> _openAtSavedPlace(
    PdfDocument document,
    PdfViewerController pdf,
  ) async {
    _document = document;
    final start = _reader?.startLocator;
    if (start != null && start.page <= pdf.pageCount) {
      final page = pdf.layout.pageLayouts[start.page - 1];
      await pdf.goToPosition(
        documentOffset: Offset(
          pdf.visibleRect.left,
          page.top + start.offset * page.height,
        ),
        duration: Duration.zero,
      );
    }
    _placed = true;
    _recordPlace();
    final reader = _reader;
    if (reader != null) {
      unawaited(
        reader.attachDocument(
          pageCount: document.pages.length,
          loadOutline: () async => mapPdfOutline(await document.loadOutline()),
          searchPdf: (query, {required isCanceled}) =>
              searchPdfDocument(document, query, isCanceled: isCanceled),
          jumpToLocator: _jumpToLocator,
          jumpToMatch: _jumpToMatch,
        ),
      );
    }
    _scheduleMarginMeasure();
  }

  /// Tells the reader's state which page is at the top of the screen and how
  /// far down it the screen starts.
  void _recordPlace() {
    final reader = _reader;
    final number = _pdf.isReady ? _pdf.pageNumber : null;
    if (reader == null || !_placed || number == null) return;
    final page = _pdf.layout.pageLayouts[number - 1];
    final offset = page.height <= 0
        ? 0.0
        : ((_pdf.visibleRect.top - page.top) / page.height).clamp(0.0, 1.0);
    reader.showPlace(PdfLocator(page: number, offset: offset), _pdf.pageCount);
    if (number != _lastOutlierPage) {
      _lastOutlierPage = number;
      _scheduleOutlierCheck(number);
    }
  }

  void _cancelMarginMeasure() {
    _measureGeneration++;
    _measuring = false;
    final token = _activeMeasureToken;
    _activeMeasureToken = null;
    token?.cancel();
  }

  void _cancelOutlierCheck() {
    _outlierGeneration++;
    final token = _activeOutlierToken;
    _activeOutlierToken = null;
    token?.cancel();
  }

  /// Measures margins off the first frame when trim is on and this PDF has
  /// not been measured yet. Never blocks the first frame or a page turn.
  void _scheduleMarginMeasure() {
    final reader = _reader;
    final document = _document;
    if (reader == null || document == null) return;
    if (!reader.viewSettings.trimMargins) {
      _cancelMarginMeasure();
      return;
    }
    if (reader.marginBounds != null || _measuring) return;
    _measuring = true;
    final generation = ++_measureGeneration;
    unawaited(() async {
      try {
        await WidgetsBinding.instance.endOfFrame;
        if (!mounted ||
            generation != _measureGeneration ||
            !reader.viewSettings.trimMargins) {
          return;
        }
        final bounds = await PdfMarginFinder.measureDocument(
          document,
          isCanceled: () =>
              !mounted ||
              generation != _measureGeneration ||
              !reader.viewSettings.trimMargins,
          onActiveToken: (token) {
            if (generation == _measureGeneration) _activeMeasureToken = token;
          },
        );
        if (!mounted ||
            generation != _measureGeneration ||
            bounds == null ||
            !reader.viewSettings.trimMargins) {
          return;
        }
        reader.setMarginBounds(bounds);
        final current = _pdf.isReady ? _pdf.pageNumber : null;
        if (current != null) _scheduleOutlierCheck(current);
      } catch (e) {
        debugPrint('PdfViewerPage: could not measure PDF margins: $e');
      } finally {
        if (generation == _measureGeneration) {
          _measuring = false;
          _activeMeasureToken = null;
        }
      }
    }());
  }

  /// Checks [pageNumber] lazily at low priority when it has not been checked
  /// yet, so a full-page figure or title page is shown whole without blocking
  /// a page turn.
  void _scheduleOutlierCheck(int pageNumber) {
    final reader = _reader;
    final document = _document;
    final bounds = reader?.marginBounds;
    if (reader == null ||
        document == null ||
        bounds == null ||
        !reader.viewSettings.trimMargins ||
        !bounds.hasTrim) {
      return;
    }
    if (pageNumber < 1 || pageNumber > document.pages.length) return;
    if (bounds.outliers.contains(pageNumber) ||
        _checkedOutlierPages.contains(pageNumber)) {
      return;
    }
    final page = document.pages[pageNumber - 1];
    if (bounds.cropForPage(
          pageNumber,
          width: page.width,
          height: page.height,
        ) ==
        PdfMarginBounds.fullPage) {
      _checkedOutlierPages.add(pageNumber);
      return;
    }
    _cancelOutlierCheck();
    final generation = _outlierGeneration;
    final token = page.createCancellationToken();
    _activeOutlierToken = token;
    unawaited(() async {
      try {
        final ink = await PdfMarginFinder.measurePage(
          page,
          cancellationToken: token,
        );
        if (!mounted || generation != _outlierGeneration) return;
        _checkedOutlierPages.add(pageNumber);
        final latest = reader.marginBounds;
        if (latest != null &&
            latest.isOutlier(
              pageNumber: pageNumber,
              pageInk: ink,
              width: page.width,
              height: page.height,
            )) {
          reader.markOutlierPage(pageNumber);
        }
      } catch (e) {
        debugPrint(
          'PdfViewerPage: outlier check skipped for p.$pageNumber: $e',
        );
      } finally {
        if (generation == _outlierGeneration) _activeOutlierToken = null;
      }
    }());
  }

  Future<void> _jumpToLocator(PdfLocator target) async {
    if (!_pdf.isReady || _pdf.pageCount <= 0) return;
    final pageNumber = target.page.clamp(1, _pdf.pageCount);
    if (target.offset > 0 && pageNumber - 1 < _pdf.layout.pageLayouts.length) {
      final page = _pdf.layout.pageLayouts[pageNumber - 1];
      await _pdf.goToPosition(
        documentOffset: Offset(
          _pdf.visibleRect.left,
          page.top + target.offset * page.height,
        ),
        duration: Duration.zero,
      );
      return;
    }
    await _pdf.goToPage(
      pageNumber: pageNumber,
      anchor: PdfPageAnchor.top,
      duration: Duration.zero,
    );
  }

  Future<void> _jumpToMatch(PdfSearchMatch match) async {
    if (!_pdf.isReady) return;
    final bounds = match.bounds;
    if (bounds != null) {
      await _pdf.ensureVisible(
        _pdf.calcRectForRectInsidePage(
          pageNumber: match.pageNumber,
          rect: bounds,
        ),
        margin: 50,
        duration: Duration.zero,
      );
      _pdf.setCurrentPageNumber(match.pageNumber);
      _pdf.invalidate();
      return;
    }
    await _jumpToLocator(PdfLocator(page: match.pageNumber));
  }

  void _paintSearchMatches(ui.Canvas canvas, Rect pageRect, PdfPage page) {
    final reader = _reader;
    if (reader == null || reader.searchMatches.isEmpty) return;
    final tokens = QuarkTokens.of(context);
    paintPdfSearchMatches(
      canvas,
      pageRect,
      page,
      matches: reader.searchMatches,
      activeIndex: reader.activeSearchIndex,
      matchColor: tokens.warning.withValues(alpha: 0.35),
      activeMatchColor: tokens.primary.withValues(alpha: 0.45),
    );
  }

  void _handleTextSelectionChange(PdfTextSelection selection) {
    if (!selection.hasSelectedText) {
      if (_hasSelection || _selectedText.isNotEmpty) {
        setState(() {
          _hasSelection = false;
          _selectedText = '';
        });
      }
      return;
    }
    final seq = ++_selectionSeq;
    final cached = selection.selectedTextIfLoaded;
    if (cached != null) {
      if (!_hasSelection || _selectedText != cached) {
        setState(() {
          _hasSelection = true;
          _selectedText = cached;
        });
      }
      return;
    }
    if (!_hasSelection) setState(() => _hasSelection = true);
    unawaited(
      selection.getSelectedText().then((text) {
        if (!mounted || seq != _selectionSeq) return;
        setState(() => _selectedText = text);
      }),
    );
  }

  Widget? _buildSelectionMenu(
    BuildContext context,
    PdfViewerContextMenuBuilderParams params,
  ) {
    final reader = _reader;
    if (reader == null ||
        !params.isTextSelectionEnabled ||
        !params.textSelectionDelegate.hasSelectedText ||
        params.contextMenuFor != PdfViewerPart.selectedText) {
      return null;
    }
    final text =
        (params.textSelectionDelegate.selectedTextIfLoaded ?? _selectedText)
            .trim();
    if (text.isEmpty) return null;
    final pageIndex = ((params.a?.page.pageNumber ?? reader.page) - 1)
        .clamp(0, math.max<int>(0, reader.pageCount - 1))
        .toInt();
    final locator = BookLocator(chapter: pageIndex);
    final selection = BookSelection(
      range: BookLocatorRange(start: locator, end: locator),
      text: text,
    );
    var actions = buildBookSelectionActions(
      context,
      selection: selection,
      onAfterAction: () {
        params.dismissContextMenu();
        unawaited(params.textSelectionDelegate.clearTextSelection());
      },
      onSearchInBook: reader.searchForSelection,
    );
    if (!params.textSelectionDelegate.isCopyAllowed) {
      actions = [
        for (final action in actions)
          if (action.id != 'copy') action,
      ];
    }
    if (actions.isEmpty) return null;
    return QuarkBookTapRegion.ignore(
      child: QuarkBookSelectionMenu(actions: actions),
    );
  }

  Widget _buildPageThumbnail(BuildContext context, int pageNumber) {
    final document = _document;
    if (document == null ||
        pageNumber < 1 ||
        pageNumber > document.pages.length) {
      return const SizedBox.expand();
    }
    return PdfPageView(
      document: document,
      pageNumber: pageNumber,
      maximumDpi: 72,
      decoration: const BoxDecoration(color: Colors.white),
    );
  }

  bool get _reduceMotion =>
      MediaQuery.disableAnimationsOf(context) ||
      PlatformDispatcher.instance.accessibilityFeatures.reduceMotion;

  /// How long a page turn or zoom takes: none under reduced motion.
  Duration get _motion =>
      _reduceMotion ? Duration.zero : const Duration(milliseconds: 200);

  bool get _paged => _reader?.viewSettings.mode != PdfViewMode.scrolling;

  /// Whether the page is zoomed past its fit, when a tap must not turn it.
  bool get _zoomedIn => _pdf.isReady && _pdf.currentZoom > _pdf.minScale * 1.02;

  /// Moves [by] pages, or spreads with two pages showing: 1 on, -1 back.
  void _turn(int by) {
    final showing = _pdf.isReady ? _pdf.currentPageRange : null;
    if (showing == null) return;
    final page = by > 0
        ? showing.lastPageNumber + 1
        : showing.firstPageNumber - 1;
    if (page < 1 || page > _pdf.pageCount) return;
    _pdf.goToPage(pageNumber: page, duration: _motion);
  }

  /// A tap on the left or right third turns the page; a double tap zooms in,
  /// or back out when zoomed in.
  bool _onTap(
    BuildContext context,
    PdfViewerController pdf,
    PdfViewerGeneralTapHandlerDetails details,
  ) {
    switch (details.type) {
      case PdfViewerGeneralTapType.tap:
        final by = pdfTapTurn(
          x: details.localPosition.dx,
          width: pdf.viewSize.width,
          zoomedIn: _zoomedIn,
          paged: _paged,
        );
        if (by == 0) return false;
        _turn(by);
        return true;
      case PdfViewerGeneralTapType.doubleTap:
        pdf.zoomOnLocalPosition(
          localPosition: details.localPosition,
          newZoom: _zoomedIn
              ? pdf.minScale
              : math.min(pdf.minScale * 2.5, pdf.maxScale),
          duration: _motion,
        );
        return true;
      case _:
        return false;
    }
  }

  /// With pages turning, Left, Right, Page Up, Page Down and Space (with
  /// Shift, back) turn them as in the book reader; zoomed in, the arrows
  /// move about the page instead.
  bool? _onKey(
    PdfViewerKeyHandlerParams params,
    LogicalKeyboardKey key,
    bool isRealKeyPress,
  ) {
    if (!_paged) return null;
    final arrow =
        key == LogicalKeyboardKey.arrowLeft ||
        key == LogicalKeyboardKey.arrowRight;
    if (arrow && _zoomedIn) return null;
    final by = switch (key) {
      LogicalKeyboardKey.arrowRight || LogicalKeyboardKey.pageDown => 1,
      LogicalKeyboardKey.arrowLeft || LogicalKeyboardKey.pageUp => -1,
      LogicalKeyboardKey.space =>
        HardwareKeyboard.instance.isShiftPressed ? -1 : 1,
      _ => 0,
    };
    if (by == 0) return null;
    _turn(by);
    return true;
  }

  PdfViewerParams _paramsForView(
    PdfViewSettings view,
    QuarkReaderPalettes palettes,
    PdfMarginBounds? activeMargins,
  ) {
    final key = (view, _reduceMotion, palettes, activeMargins);
    if (key != _paramsFor) {
      _paramsFor = key;
      _params = pdfViewerParams(
        _pdf,
        onViewerReady: _openAtSavedPlace,
        layoutStrategy: pdfLayoutFor(view, margins: activeMargins),
        paging: pdfPagingFor(view, reduceMotion: key.$2),
        pageImageColorFilter: pdfPageColorFilterFor(view.pageColor, palettes),
        backgroundColor: pdfViewerBackgroundFor(view.pageColor, palettes),
        onGeneralTap: _onTap,
        onKey: _onKey,
        pagePaintCallbacks: [_paintSearchMatches],
        textSelectionParams: PdfTextSelectionParams(
          enabled: true,
          showContextMenuAutomatically: true,
          onTextSelectionChange: _handleTextSelectionChange,
        ),
        buildContextMenu: _buildSelectionMenu,
      );
    }
    return _params!;
  }

  /// Repaints search highlights when they change, starts or stops margin
  /// measuring when trim is toggled, and brings back the reader's page when
  /// the layout changes.
  void _onReaderChanged() {
    final reader = _reader;
    if (reader == null) return;
    if (_pdf.isReady) {
      final matches = reader.searchMatches;
      final active = reader.activeSearchIndex;
      if (!identical(matches, _lastPaintedMatches) ||
          active != _lastPaintedActiveIndex) {
        _lastPaintedMatches = matches;
        _lastPaintedActiveIndex = active;
        _pdf.invalidate();
      }
    }
    if (reader.viewSettings.trimMargins) {
      _scheduleMarginMeasure();
    } else {
      _cancelMarginMeasure();
      _cancelOutlierCheck();
    }
    final nextLayout = _layoutKeyOf(reader);
    if (nextLayout == _layoutKey) return;
    _layoutKey = nextLayout;
    final page = reader.page;
    if (page < 1) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_pdf.isReady || page > _pdf.pageCount) return;
      _pdf.goToPage(pageNumber: page, duration: Duration.zero);
    });
  }

  void _toggleBars() {
    // A screen reader has no way to find a hidden bar again.
    if (MediaQuery.accessibleNavigationOf(context)) return;
    setState(() => _barsVisible = !_barsVisible);
  }

  void _download() => downloadViewedFile(
    context,
    path: widget.filePath,
    serial: widget.serial,
    name: widget.name,
  );

  void _openWith() => openViewedFileWithSystem(
    context,
    path: widget.filePath,
    serial: widget.serial,
    name: widget.name,
  );

  void _openInBrowser() => widget.openInBrowser(
    FilesService.constructMediaUrl(widget.filePath, serial: widget.serial),
  );

  @override
  Widget build(BuildContext context) {
    final bytes = widget.bytes;
    if (bytes != null) {
      return FileViewerChrome(
        name: widget.name,
        onClose: widget.onClose,
        body: PdfBytesView(bytes: bytes, name: widget.name),
      );
    }
    final reader = _reader!;
    return ListenableBuilder(
      listenable: reader,
      builder: (context, _) {
        final appTheme = Theme.of(context);
        final palettes = QuarkReaderPalettes.of(context);
        final view = reader.viewSettings;
        final palette = pdfReaderPaletteFor(view.pageColor, palettes);
        final readerTheme = palette?.themeOver(appTheme) ?? appTheme;
        final activeMargins = view.trimMargins ? reader.marginBounds : null;
        return Theme(
          data: readerTheme,
          child: PopScope(
            canPop: !reader.canGoBack,
            onPopInvokedWithResult: (didPop, _) {
              if (!didPop && reader.canGoBack) unawaited(reader.goBack());
            },
            child: FileViewerChrome(
              name: widget.name,
              onClose: widget.onClose,
              showBar: _barsVisible,
              hasDownloadAction: true,
              actions: [
                QuarkBarIconButton(
                  key: const ValueKey('reader_search'),
                  icon: QuarkIcons.search,
                  tooltip: 'Search in book',
                  selected: reader.searchOpen,
                  onPressed: reader.toggleSearch,
                ),
                QuarkBarIconButton(
                  key: const ValueKey('reader_contents'),
                  icon: QuarkIcons.reader_contents,
                  tooltip: 'Contents',
                  selected: reader.contentsOpen,
                  onPressed: reader.toggleContents,
                ),
                QuarkBarIconButton(
                  key: const ValueKey('reader_settings'),
                  icon: QuarkIcons.reader_text_settings,
                  tooltip: 'View',
                  selected: reader.settingsOpen,
                  onPressed: reader.toggleSettings,
                ),
                BookReaderMenu(
                  onDownload: _download,
                  onOpenWith: kIsWeb ? null : _openWith,
                  onOpenInBrowser: kIsWeb && browserHasPdfViewer
                      ? _openInBrowser
                      : null,
                ),
              ],
              body: SafeArea(
                top: !_barsVisible,
                child: Stack(
                  children: [
                    Positioned.fill(
                      child: QuarkReaderSettingsSheet(
                        title: 'View',
                        isOpen: reader.settingsOpen,
                        onClose: reader.closeSettings,
                        onReset: reader.resetView,
                        sections: [
                          QuarkReaderPdfViewControl(
                            mode: view.mode,
                            fit: view.fit,
                            coverAlone: view.coverAlone,
                            trimMargins: view.trimMargins,
                            onModeChanged: reader.setViewMode,
                            onFitChanged: reader.setPageFit,
                            onCoverAloneChanged: reader.setCoverAlone,
                            onTrimMarginsChanged: reader.setTrimMargins,
                          ),
                          QuarkReaderPdfPageColorControl(
                            selected: view.pageColor,
                            onChanged: reader.setPageColor,
                          ),
                        ],
                        page: QuarkBookContents(
                          isOpen: reader.contentsOpen,
                          entries: reader.contents,
                          currentChapter: reader.currentChapter,
                          onSelect: reader.goToEntry,
                          onClose: reader.closeContents,
                          pages: QuarkBookPageThumbnails(
                            pageCount: reader.pageCount,
                            currentPage: reader.page > 0 ? reader.page : 1,
                            thumbnailBuilder:
                                widget.thumbnailBuilder ?? _buildPageThumbnail,
                            onSelectPage: (page) =>
                                reader.goToPage(page, closeContents: true),
                            onGoToPage: (page) =>
                                reader.goToPage(page, closeContents: true),
                          ),
                          page: QuarkBookSearchResults(
                            isOpen: reader.searchOpen,
                            query: reader.searchQuery,
                            results: reader.searchHits,
                            hasSearched: reader.hasSearched,
                            isLoading: reader.isSearching,
                            error: reader.searchError == null
                                ? null
                                : Errors.message(
                                    reader.searchError,
                                    'search this book',
                                  ),
                            emptyMessage: reader.searchEmptyMessage,
                            activeIndex: reader.activeSearchIndex,
                            minQueryLength: BookReaderConfig.minSearchQuery,
                            onQueryChanged: reader.setSearchQuery,
                            onQuerySubmitted: reader.submitSearch,
                            onSelect: reader.selectSearchHit,
                            onRetry: reader.retrySearch,
                            onClose: reader.closeSearch,
                            onPrevious: reader.previousSearchMatch,
                            onNext: reader.nextSearchMatch,
                            onReopen: reader.openSearch,
                            onDismissSearch: reader.clearSearch,
                            page: PdfReaderBody(
                              reader: reader,
                              hasSelection: _hasSelection,
                              showScrubber:
                                  _barsVisible &&
                                  !reader.settingsOpen &&
                                  !reader.contentsOpen &&
                                  !reader.searchOpen,
                              showBackChip:
                                  !reader.settingsOpen &&
                                  !reader.contentsOpen &&
                                  !reader.searchOpen,
                              onToggleBars: _toggleBars,
                              viewer: PdfViewer.uri(
                                FilesService.downloadUrl(
                                  widget.filePath,
                                  serial: widget.serial,
                                ),
                                headers: FilesService.instance.authHeaders,
                                preferRangeAccess: true,
                                controller: _pdf,
                                params: _paramsForView(
                                  view,
                                  palettes,
                                  activeMargins,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                    Positioned.fill(
                      child: QuarkReaderTips(
                        visible: !reader.isLoading && _tipsVisible,
                        areas: ReaderConfig.pdfTipAreas,
                        showAppearanceCallout: false,
                        onDismiss: _dismissTips,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
