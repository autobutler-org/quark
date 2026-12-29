import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:quark/controllers/book_lookup_controller.dart';
import 'package:quark/controllers/book_offline_controller.dart';
import 'package:quark/controllers/pdf_reader_controller.dart';
import 'package:quark/models/book.dart';
import 'package:quark/models/book_offline_record.dart';
import 'package:quark/models/pdf_locator.dart';
import 'package:quark/models/pdf_view_settings.dart';
import 'package:quark/models/reading_annotation.dart';
import 'package:quark/router.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/services/reader_brightness_service.dart';
import 'package:quark/utils/book_notebook_actions.dart';
import 'package:quark/utils/book_offline_media.dart';
import 'package:quark/utils/book_offline_text.dart';
import 'package:quark/utils/book_reader_config.dart';
import 'package:quark/utils/book_selection_actions.dart';
import 'package:quark/utils/browser_pdf_viewer.dart';
import 'package:quark/utils/clipboard_utils.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/file_browser_dialog_utils.dart';
import 'package:quark/utils/file_viewer_actions.dart';
import 'package:quark/utils/pdf_margin_trim.dart';
import 'package:quark/utils/pdf_page_color_filter.dart';
import 'package:quark/utils/pdf_reader_utils.dart';
import 'package:quark/utils/reader_config.dart';
import 'package:quark/widgets/book_reader/book_lookup_overlay.dart';
import 'package:quark/widgets/book_reader/book_reader_menu.dart';
import 'package:quark/widgets/layout/file_viewer_chrome.dart';
import 'package:quark/widgets/pdf_viewer/pdf_bytes_view.dart';
import 'package:quark/widgets/pdf_viewer/pdf_margin_measurer.dart';
import 'package:quark/widgets/pdf_viewer/pdf_reader_body.dart';
import 'package:quark/widgets/pdf_viewer/pdf_view_layout.dart';
import 'package:quark/widgets/sharing/share_file_button.dart';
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
/// Bookmarks and highlights (#4906) work as in the book reader: the bar's
/// **Bookmark this page** (`reader_bookmark`) marks the page showing, the
/// selection menu's Highlight and Note mark the selected text in the last
/// color chosen, tapping a highlight opens [QuarkBookHighlightMenu] to
/// recolor, note, copy or remove it, and **Notebook** (`reader_notebook`)
/// lists every mark in a [QuarkBookNotebook] to jump to, copy or save to
/// Files. Highlights are drawn over pdfrx's pages in the reader palette for
/// the page color; nothing is written into the PDF.
///
/// The Aa button in the bar opens the "View" panel (#4903, #4904, #5482), a
/// [QuarkReaderSettingsSheet] under the page on a phone and beside it on a
/// wide screen. Its [QuarkReaderLightControl] shares device-local warmth and
/// session-scoped screen brightness with the EPUB reader and restores system
/// brightness on exit or background; its [QuarkReaderPdfViewControl] lays the
/// pages out one at a
/// time, two side by side, or in one scrolling column, fitted whole or to
/// the page's width (see [pdfLayoutFor]), with a "Trim margins" switch that
/// measures ink bounds off the first frame and crops white borders; its
/// [QuarkReaderPdfPageColorControl] recolors pages to Original, Sepia, or
/// hue-preserving Dark via `PdfViewerParams.pageImageColorFilter`. The choice
/// is kept on this device, layout apart for upright and sideways, and the
/// reader's page stays put when it changes. One or two at a time, a tap on the
/// left or right third of the page, a swipe, or Left, Right, Page Up, Page
/// Down or Space turns the page; a tap turns nothing while the page is zoomed
/// in. Double-tapping zooms in, and again back out; pinching zooms freely.
/// Under reduced motion pages and zoom jump rather than slide.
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
/// Key prefixes: `reader_bookmark`, `reader_search`, `reader_notebook`,
/// `reader_contents`, `reader_settings`, and
/// those of [BookReaderMenu], [QuarkReaderLightControl],
/// [QuarkReaderWarmthFilter], [QuarkReaderPdfViewControl],
/// [QuarkReaderPdfPageColorControl],
/// [QuarkBookContents], [QuarkBookPageThumbnails], [QuarkBookSearchResults],
/// [QuarkBookSelectionMenu], [QuarkBookHighlightMenu], [QuarkBookNotebook],
/// and [QuarkBookBackChip].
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

  /// The local dictionary lookup controller; a test passes one with fake
  /// services (#4879).
  final BookLookupController? lookupController;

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

  /// Whether the PDF opens with its notebook showing, as it does from the
  /// Books page's Notes tab (#5454).
  final bool openNotebook;

  /// Controls app-window screen brightness on iOS and Android; defaults to
  /// [ReaderBrightnessService.instance] (#5482).
  final ReaderBrightnessService? brightnessService;

  const PdfViewerPage({
    super.key,
    required this.filePath,
    required this.name,
    this.serial,
    this.openNotebook = false,
    this.onClose,
    this.controller,
    this.lookupController,
    this.openInBrowser = _launch,
    this.loadTipsSeen,
    this.saveTipsSeen,
    this.thumbnailBuilder,
    this.brightnessService,
  }) : bytes = null;

  /// Shows the PDF [bytes], read-only, titled [name].
  const PdfViewerPage.bytes({
    super.key,
    required Uint8List this.bytes,
    required this.name,
    this.onClose,
    this.brightnessService,
  }) : filePath = '',
       serial = null,
       openNotebook = false,
       controller = null,
       lookupController = null,
       openInBrowser = _launch,
       loadTipsSeen = null,
       saveTipsSeen = null,
       thumbnailBuilder = null;

  static void _launch(Uri uri) =>
      launchUrl(uri, mode: LaunchMode.externalApplication);

  @override
  State<PdfViewerPage> createState() => _PdfViewerPageState();
}

class _PdfViewerPageState extends State<PdfViewerPage>
    with WidgetsBindingObserver {
  late final PdfReaderController? _reader = widget.bytes != null
      ? null
      : widget.controller ??
            PdfReaderController(path: widget.filePath, serial: widget.serial);
  late final BookLookupController _lookupController =
      widget.lookupController ?? BookLookupController();
  late final ReaderBrightnessService _brightnessService =
      widget.brightnessService ?? ReaderBrightnessService.instance;
  final Object _brightnessLease = Object();

  late bool _tipsVisible =
      widget.bytes == null && !(widget.loadTipsSeen ?? _defaultLoadTipsSeen)();

  final _pdf = PdfViewerController();
  PdfDocument? _document;

  /// Built again only when the view, active margin trim, or reduced motion
  /// changes: pdfrx compares its builders by identity, so fresh closures on
  /// every rebuild would read as changed parameters.
  PdfViewerParams? _params;
  (PdfViewSettings, PdfMarginTrim?, bool)? _paramsFor;

  /// The layout configuration last applied, to keep the page when layout
  /// changes without jumping when only the page color changes.
  (PdfViewMode, PdfPageFit, bool, bool, PdfMarginTrim?)? _layoutKey;

  bool _measuringMargins = false;
  final Set<int> _checkedOutlierPages = {};

  bool _barsVisible = true;
  bool _hasSelection = false;
  String _selectedText = '';
  int _selectionSeq = 0;

  /// Whether the pages have moved to the saved place; until then a move is
  /// pdfrx laying out, not the reader reading.
  bool _placed = false;

  /// Resolved local path to `book.pdf` when this PDF is saved on this device
  /// (#4920); null when streaming over HTTP.
  String? _localPdfPath;
  late bool _localPdfChecked =
      widget.bytes != null ||
      kIsWeb ||
      !BookOfflineController.instance.isSupported ||
      !BookOfflineController.instance.isSaved(
        widget.filePath,
        serial: widget.serial,
      );

  static bool _defaultLoadTipsSeen() => AppSettings.instance.pdfReaderTipsSeen;

  static Future<void> _defaultSaveTipsSeen(bool seen) =>
      AppSettings.instance.setPdfReaderTipsSeen(seen);

  void _dismissTips() {
    if (_tipsVisible) setState(() => _tipsVisible = false);
    unawaited((widget.saveTipsSeen ?? _defaultSaveTipsSeen)(true));
  }

  List<PdfSearchMatch> _lastPaintedMatches = const [];
  int? _lastPaintedActiveIndex;

  /// The highlights drawn over the pages, read again when the marks change.
  List<ReadingAnnotation> _lastPaintedMarks = const [];
  List<PdfHighlight> _highlights = const [];

  /// The highlight whose menu is open, or null.
  PdfHighlight? _activeHighlight;

  (PdfViewMode, PdfPageFit, bool, bool, PdfMarginTrim?)? _currentLayoutKey() {
    final reader = _reader;
    if (reader == null) return null;
    final view = reader.viewSettings;
    return (
      view.mode,
      view.fit,
      view.coverAlone,
      view.trimMargins,
      view.trimMargins ? reader.marginTrim : null,
    );
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _brightnessService.attachReader(_brightnessLease);
    if (!_localPdfChecked) unawaited(_resolveLocalPdf());
    _reader?.attachNavigator(
      jumpToLocator: _jumpToLocator,
      jumpToMatch: _jumpToMatch,
    );
    final reader = _reader;
    if (widget.openNotebook && reader != null && !reader.notebookOpen) {
      reader.toggleNotebook();
    }
    _reader?.addListener(_onReaderChanged);
    _reader?.load();
    _reader?.addListener(_onViewChanged);
    _layoutKey = _currentLayoutKey();
    _pdf.addListener(_recordPlace);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reader?.orientation = MediaQuery.orientationOf(context);
    _reader?.systemTextScale = MediaQuery.textScalerOf(context).scale(1);
  }

  @override
  void didChangeAccessibilityFeatures() => setState(() {});

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _brightnessService.onAppLifecycleStateChanged(state);
    switch (state) {
      case AppLifecycleState.inactive:
      case AppLifecycleState.hidden:
      case AppLifecycleState.paused:
      case AppLifecycleState.detached:
        if (_reader case final reader?) unawaited(reader.flush());
      case AppLifecycleState.resumed:
        break;
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _brightnessService.detachReader(_brightnessLease);
    _reader?.removeListener(_onReaderChanged);
    _reader?.removeListener(_onViewChanged);
    _pdf.removeListener(_recordPlace);
    _reader?.detachDocument();
    _document = null;
    if (widget.controller == null) _reader?.dispose();
    if (widget.lookupController == null) _lookupController.dispose();
    super.dispose();
  }

  void _onReaderChanged() {
    final reader = _reader;
    if (reader == null) return;
    final message = reader.annotationError;
    if (message != null && mounted) {
      reader.clearAnnotationError();
      showMessage(context, message);
    }
    final marks = reader.annotations;
    final marksChanged = !identical(marks, _lastPaintedMarks);
    if (marksChanged) {
      _lastPaintedMarks = marks;
      _highlights = reader.pdfHighlights;
    }
    if (!_pdf.isReady) return;
    final matches = reader.searchMatches;
    final active = reader.activeSearchIndex;
    if (marksChanged ||
        !identical(matches, _lastPaintedMatches) ||
        active != _lastPaintedActiveIndex) {
      _lastPaintedMatches = matches;
      _lastPaintedActiveIndex = active;
      _pdf.invalidate();
    }
  }

  Future<void> _openAtSavedPlace(
    PdfDocument document,
    PdfViewerController pdf,
  ) async {
    _document = document;
    _checkedOutlierPages.clear();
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
    if (_reader?.viewSettings.trimMargins == true) {
      _scheduleMarginMeasure();
    }
  }

  /// Measures the PDF's ink margins off the first frame when Trim margins is
  /// on and no cached measurement exists yet for this book (#4904).
  void _scheduleMarginMeasure() {
    final reader = _reader;
    final document = _document;
    if (reader == null ||
        document == null ||
        _measuringMargins ||
        reader.marginTrim != null) {
      return;
    }
    _measuringMargins = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _document != document) {
        _measuringMargins = false;
        return;
      }
      unawaited(
        measurePdfDocumentMargins(
          document,
          isCanceled: () => !mounted || _document != document,
        ).then((trim) {
          _measuringMargins = false;
          if (!mounted || _document != document || trim == null) return;
          reader.setMarginTrim(trim);
        }),
      );
    });
  }

  /// Checks off the page-turn path whether [pageNumber] is an outlier page
  /// (such as a full-page figure or title page) and marks it to show whole.
  void _checkPageOutlierAsync(int pageNumber) {
    final reader = _reader;
    final document = _document;
    final trim = reader?.marginTrim;
    if (reader == null ||
        document == null ||
        trim == null ||
        !reader.viewSettings.trimMargins) {
      return;
    }
    final sideBounds = trim.sideBoundsForPage(pageNumber);
    if (sideBounds == null ||
        trim.outlierPages.contains(pageNumber) ||
        !_checkedOutlierPages.add(pageNumber)) {
      return;
    }
    if (pageNumber < 1 || pageNumber > document.pages.length) return;
    final pdfPage = document.pages[pageNumber - 1];
    unawaited(
      measurePdfPageInkBounds(pdfPage).then((bounds) {
        if (!mounted || _document != document) return;
        if (bounds != null && isOutlierPage(bounds, sideBounds)) {
          reader.markOutlierPage(pageNumber);
        }
      }),
    );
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
    _checkPageOutlierAsync(number);
    // A moved page leaves an open highlight menu pointing at nothing.
    if (_activeHighlight != null && mounted) {
      setState(() => _activeHighlight = null);
    }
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
    await _goToPage(pageNumber);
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

  void _paintHighlights(ui.Canvas canvas, Rect pageRect, PdfPage page) {
    final reader = _reader;
    if (reader == null || _highlights.isEmpty) return;
    paintPdfHighlights(
      canvas,
      pageRect,
      page.pageNumber,
      highlights: _highlights,
      palette: pdfHighlightPalette(
        QuarkReaderPalettes.of(context),
        reader.viewSettings.pageColor,
      ),
    );
  }

  /// Highlights the selected [ranges] of [text], one mark per page, asking
  /// for a note first when [askNote] is set; the note goes on the first.
  Future<void> _highlightSelection(
    Future<List<PdfPageTextRange>> ranges,
    String text, {
    required bool askNote,
  }) async {
    final reader = _reader;
    final selected = await ranges;
    final document = _document;
    if (!mounted || reader == null || document == null || selected.isEmpty) {
      return;
    }
    var note = '';
    if (askNote) {
      final asked = await showBookNoteDialog(
        context,
        excerpt: text,
        highlightColor: reader.lastHighlightColor,
      );
      if (asked == null || !mounted) return;
      note = asked;
    }
    for (final (index, range) in selected.indexed) {
      if (range.pageNumber < 1 || range.pageNumber > document.pages.length) {
        continue;
      }
      final rects = pdfRangeRects(range, document.pages[range.pageNumber - 1]);
      if (rects.isEmpty) continue;
      unawaited(
        reader.addHighlight(
          page: range.pageNumber,
          start: range.start,
          end: range.end,
          rects: rects,
          text: range.text.trim(),
          note: index == 0 ? note : '',
        ),
      );
    }
  }

  Future<void> _editHighlightNote(PdfHighlight highlight) async {
    final note = await showBookNoteDialog(
      context,
      excerpt: highlight.text,
      initialNote: highlight.note,
      highlightColor: highlight.color,
    );
    if (note == null || !mounted) return;
    unawaited(_reader?.updateAnnotationNote(highlight.id, note));
  }

  /// Where [highlight] sits in the viewer, to anchor its menu.
  Rect? _highlightAnchor(PdfHighlight highlight) {
    if (!_pdf.isReady || highlight.page > _pdf.layout.pageLayouts.length) {
      return null;
    }
    final bounds = pdfHighlightBounds(
      highlight,
      _pdf.layout.pageLayouts[highlight.page - 1],
    );
    return Rect.fromPoints(
      _pdf.documentToLocal(bounds.topLeft),
      _pdf.documentToLocal(bounds.bottomRight),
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
    // Read now: each action clears the selection before it runs.
    final ranges = params.textSelectionDelegate.getSelectedTextRanges();
    var actions = buildBookSelectionActions(
      context,
      selection: selection,
      onAfterAction: () {
        params.dismissContextMenu();
        unawaited(params.textSelectionDelegate.clearTextSelection());
      },
      onLookUp: (word) => unawaited(_lookupController.openLookup(word)),
      onSearchInBook: reader.searchForSelection,
      onHighlight: (_) =>
          unawaited(_highlightSelection(ranges, text, askNote: false)),
      onNote: (_) =>
          unawaited(_highlightSelection(ranges, text, askNote: true)),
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

  /// Moves to [page]; with margins trimmed and pages side by side, centers
  /// the page's measured ink box so alternating margins do not shift the text
  /// off-center (#4904).
  Future<void> _goToPage(int page, {Duration duration = Duration.zero}) async {
    if (!_pdf.isReady || page < 1 || page > _pdf.pageCount) return;
    final reader = _reader;
    final view = reader?.viewSettings;
    final trim = view != null && view.trimMargins ? reader?.marginTrim : null;
    final bounds = trim?.trimForPage(page);
    if (bounds != null && _pdf.layout.effectivePrimaryAxis == Axis.horizontal) {
      final pageRect = _pdf.layout.pageLayouts[page - 1];
      final inkRect = pdfTrimmedInkRect(pageRect, bounds);
      await _pdf.goTo(
        _pdf.calcMatrixFor(inkRect.center, zoom: _pdf.minScale),
        duration: duration,
      );
      return;
    }
    await _pdf.goToPage(
      pageNumber: page,
      anchor: PdfPageAnchor.top,
      duration: duration,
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
    unawaited(_goToPage(page, duration: _motion));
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
        // A tap closes an open highlight menu, or opens the one tapped.
        final hit = _activeHighlight != null
            ? null
            : pdfHighlightAt(
                _highlights,
                pdf.layout.pageLayouts,
                details.documentPosition,
              );
        if (_activeHighlight != null || hit != null) {
          setState(() => _activeHighlight = hit);
          return true;
        }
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
    if (key == LogicalKeyboardKey.escape && _lookupController.isOpen) {
      _lookupController.close();
      return true;
    }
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

  PdfViewerParams _paramsForView(PdfViewSettings view, PdfMarginTrim? trim) {
    final activeTrim = view.trimMargins ? trim : null;
    final key = (view, activeTrim, _reduceMotion);
    if (key != _paramsFor) {
      _paramsFor = key;
      _params = pdfViewerParams(
        _pdf,
        onViewerReady: _openAtSavedPlace,
        layoutStrategy: pdfLayoutFor(view, trim: activeTrim),
        paging: pdfPagingFor(view, reduceMotion: key.$3),
        onGeneralTap: _onTap,
        onKey: _onKey,
        pagePaintCallbacks: [_paintHighlights, _paintSearchMatches],
        textSelectionParams: PdfTextSelectionParams(
          enabled: true,
          showContextMenuAutomatically: true,
          onTextSelectionChange: _handleTextSelectionChange,
        ),
        buildContextMenu: _buildSelectionMenu,
        pageImageColorFilter: pdfPageColorFilter(view.pageColor),
        backgroundColor: pdfPageBackdropColor(view.pageColor),
      );
    }
    return _params!;
  }

  /// Starts margin measurement when Trim margins turns on, and brings back the
  /// page the reader was on whenever the layout changes.
  void _onViewChanged() {
    final reader = _reader;
    if (reader == null) return;
    if (reader.viewSettings.trimMargins && reader.marginTrim == null) {
      _scheduleMarginMeasure();
    }
    final nextLayout = _currentLayoutKey();
    if (nextLayout == _layoutKey) return;
    _layoutKey = nextLayout;
    final page = reader.page;
    if (page < 1) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_pdf.isReady || page > _pdf.pageCount) return;
      unawaited(_goToPage(page));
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

  void _share() => shareOpenFile(
    context,
    path: widget.filePath,
    deviceSerial: widget.serial ?? '',
  );

  void _openWith() => openViewedFileWithSystem(
    context,
    path: widget.filePath,
    serial: widget.serial,
    name: widget.name,
  );

  Future<void> _resolveLocalPdf() async {
    if (widget.bytes != null ||
        kIsWeb ||
        !BookOfflineController.instance.isSupported) {
      _localPdfChecked = true;
      return;
    }
    final local = await BookOfflineController.instance.resolvePdfPath(
      widget.filePath,
      serial: widget.serial,
    );
    if (!mounted) return;
    setState(() {
      _localPdfPath = local;
      _localPdfChecked = true;
    });
  }

  Book get _offlineBook => Book(
    path: widget.filePath,
    fileName: widget.name,
    deviceSerial: widget.serial ?? '',
    title: widget.name,
    format: 'pdf',
  );

  Future<void> _saveOffline() async {
    try {
      await BookOfflineController.instance.saveBook(_offlineBook);
      await _resolveLocalPdf();
      if (mounted) {
        showMessage(context, BookOfflineText.savedNotice(widget.name));
      }
    } on BookOfflineCanceledException {
      return;
    } catch (e) {
      if (mounted) {
        showMessage(context, Errors.message(e, 'save this book'));
      }
    }
  }

  void _cancelOffline() =>
      BookOfflineController.instance.cancelDownload(_offlineBook.key);

  Future<void> _removeOffline() async {
    await BookOfflineController.instance.removeBook(_offlineBook.key);
    if (mounted) {
      setState(() => _localPdfPath = null);
      showMessage(context, BookOfflineText.removedNotice(widget.name));
    }
  }

  void _openInBrowser() => widget.openInBrowser(
    FilesService.constructMediaUrl(widget.filePath, serial: widget.serial),
  );

  void _resetView() {
    _reader?.resetView();
    _brightnessService.matchDevice();
  }

  @override
  Widget build(BuildContext context) {
    final bytes = widget.bytes;
    if (bytes != null) {
      final warmth =
          AppSettings.instance.readerSettings?.warmth ??
          ReaderConfig.defaultWarmth;
      return QuarkReaderWarmthFilter(
        warmth: warmth,
        child: FileViewerChrome(
          name: widget.name,
          onClose: widget.onClose,
          body: PdfBytesView(bytes: bytes, name: widget.name),
        ),
      );
    }
    final reader = _reader!;
    return ListenableBuilder(
      listenable: Listenable.merge([
        reader,
        _lookupController,
        _brightnessService,
      ]),
      builder: (context, _) {
        final view = reader.viewSettings;
        final pdfPalette = pdfHighlightPalette(
          QuarkReaderPalettes.of(context),
          view.pageColor,
        );
        final lookupStyle = view.pageColor == PdfPageColor.original
            ? BookReaderStyle.standard
            : BookReaderStyle.standard.copyWith(
                pageColor: pdfPalette.page,
                textColor: pdfPalette.text,
                linkColor: pdfPalette.link,
              );
        return PopScope(
          canPop: !_lookupController.isOpen && !reader.canGoBack,
          onPopInvokedWithResult: (didPop, _) {
            if (didPop) return;
            if (_lookupController.isOpen) {
              _lookupController.close();
              return;
            }
            if (reader.canGoBack) unawaited(reader.goBack());
          },
          child: QuarkReaderWarmthFilter(
            warmth: reader.warmth,
            child: FileViewerChrome(
              name: widget.name,
              onClose: widget.onClose,
              showBar: _barsVisible,
              hasDownloadAction: true,
              actions: [
                QuarkBarIconButton(
                  key: const ValueKey('reader_bookmark'),
                  icon: reader.isCurrentPageBookmarked
                      ? QuarkIcons.reader_bookmark_filled
                      : QuarkIcons.reader_bookmark,
                  tooltip: 'Bookmark this page',
                  selected: reader.isCurrentPageBookmarked,
                  onPressed: reader.toggleBookmark,
                ),
                QuarkBarIconButton(
                  key: const ValueKey('reader_search'),
                  icon: QuarkIcons.search,
                  tooltip: 'Search in book',
                  selected: reader.searchOpen,
                  onPressed: reader.toggleSearch,
                ),
                QuarkBarIconButton(
                  key: const ValueKey('reader_notebook'),
                  icon: QuarkIcons.reader_notebook,
                  tooltip: 'Notebook',
                  selected: reader.notebookOpen,
                  onPressed: reader.toggleNotebook,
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
                ListenableBuilder(
                  listenable: BookOfflineController.instance,
                  builder: (context, _) {
                    final offline = BookOfflineController.instance;
                    return BookReaderMenu(
                      onDownload: _download,
                      onShare: _share,
                      onOpenWith: kIsWeb ? null : _openWith,
                      onOpenInBrowser: kIsWeb && browserHasPdfViewer
                          ? _openInBrowser
                          : null,
                      offlineState: offline.isSupported
                          ? offline.stateFor(_offlineBook.key)
                          : null,
                      onSaveOffline: offline.isSupported ? _saveOffline : null,
                      onCancelOffline: offline.isSupported
                          ? _cancelOffline
                          : null,
                      onRemoveOffline: offline.isSupported
                          ? _removeOffline
                          : null,
                      saveOfflineLabel: BookOfflineText.saveAction(),
                      removeOfflineLabel: BookOfflineText.removeAction(),
                    );
                  },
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
                        onReset: _resetView,
                        sections: [
                          QuarkReaderLightControl(
                            warmthStep: reader.warmthStep,
                            warmthStepCount: ReaderConfig.warmthSteps.length,
                            onWarmthChanged: reader.setWarmthStep,
                            brightnessSteps: ReaderConfig.brightnessSteps,
                            brightnessStep: _brightnessService.brightnessStep,
                            isMatchingDevice:
                                _brightnessService.isMatchingDevice,
                            onBrightnessChanged: _brightnessService.isSupported
                                ? _brightnessService.setBrightnessStep
                                : null,
                            onMatchDevice: _brightnessService.matchDevice,
                          ),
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
                            page: QuarkBookNotebook(
                              isOpen: reader.notebookOpen,
                              entries: reader.notebookEntries,
                              filter: reader.notebookFilter,
                              onFilterChanged: reader.setNotebookFilter,
                              onSelect: (entry) =>
                                  unawaited(reader.goToAnnotation(entry.id)),
                              onRemove: (entry) =>
                                  unawaited(reader.removeAnnotation(entry.id)),
                              onEditNote: (entry, note) => unawaited(
                                reader.updateAnnotationNote(entry.id, note),
                              ),
                              onClose: reader.closeNotebook,
                              onCopyAll: () => unawaited(
                                copyToClipboard(
                                  context,
                                  reader.notebookMarkdown,
                                ),
                              ),
                              onSaveToFile:
                                  AppSettings.instance.hasApp(AppId.files)
                                  ? () => unawaited(
                                      saveBookNotebookToFiles(
                                        context,
                                        reader,
                                        listFiles: reader.listFiles,
                                      ),
                                    )
                                  : null,
                              isLoading: reader.annotationsLoading,
                              isSaving: reader.isExportingNotes,
                              error: reader.annotationsLoadError == null
                                  ? null
                                  : Errors.message(
                                      reader.annotationsLoadError,
                                      'load your notebook',
                                    ),
                              onRetry: reader.reloadAnnotations,
                              maxNoteLength: ReadingAnnotation.maxNoteChars,
                              page: PdfReaderBody(
                                reader: reader,
                                hasSelection: _hasSelection,
                                showScrubber:
                                    _barsVisible &&
                                    !reader.settingsOpen &&
                                    !reader.contentsOpen &&
                                    !reader.searchOpen &&
                                    !reader.notebookOpen &&
                                    !_lookupController.isOpen,
                                showBackChip:
                                    !reader.settingsOpen &&
                                    !reader.contentsOpen &&
                                    !reader.searchOpen &&
                                    !reader.notebookOpen &&
                                    !_lookupController.isOpen,
                                onToggleBars: _toggleBars,
                                highlightMenu: switch (_activeHighlight) {
                                  final active? => QuarkBookHighlightMenu(
                                    selectedColor: active.color,
                                    hasNote: active.hasNote,
                                    anchorRect: _highlightAnchor(active),
                                    palette: pdfHighlightPalette(
                                      QuarkReaderPalettes.of(context),
                                      view.pageColor,
                                    ),
                                    onColorSelected: (color) {
                                      setState(() => _activeHighlight = null);
                                      unawaited(
                                        reader.recolorHighlight(
                                          active.id,
                                          color,
                                        ),
                                      );
                                    },
                                    onNote: () {
                                      setState(() => _activeHighlight = null);
                                      unawaited(_editHighlightNote(active));
                                    },
                                    onCopy: () {
                                      setState(() => _activeHighlight = null);
                                      unawaited(
                                        copyToClipboard(context, active.text),
                                      );
                                    },
                                    onRemove: () {
                                      setState(() => _activeHighlight = null);
                                      unawaited(
                                        reader.removeAnnotation(active.id),
                                      );
                                    },
                                  ),
                                  null => null,
                                },
                                viewer: !_localPdfChecked
                                    ? const Center(child: QuarkLoader())
                                    : (_localPdfPath != null
                                              ? bookOfflinePdfViewer(
                                                  filePath: _localPdfPath!,
                                                  controller: _pdf,
                                                  params: _paramsForView(
                                                    view,
                                                    reader.marginTrim,
                                                  ),
                                                )
                                              : null) ??
                                          PdfViewer.uri(
                                            FilesService.downloadUrl(
                                              widget.filePath,
                                              serial: widget.serial,
                                            ),
                                            headers: FilesService
                                                .instance
                                                .authHeaders,
                                            preferRangeAccess: true,
                                            controller: _pdf,
                                            params: _paramsForView(
                                              view,
                                              reader.marginTrim,
                                            ),
                                          ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                    if (_lookupController.isOpen)
                      Positioned.fill(
                        child: BookLookupOverlay(
                          controller: _lookupController,
                          style: lookupStyle,
                          onSearchInBook: reader.searchForSelection,
                          onSearchWeb: (word) =>
                              unawaited(searchBookTextOnWeb(context, word)),
                          onOpenSettings: () => context.go(
                            AppRoutes.settingsTab(SettingsTab.maintenance),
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
