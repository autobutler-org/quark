import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:quark/controllers/pdf_reader_controller.dart';
import 'package:quark/models/pdf_locator.dart';
import 'package:quark/models/pdf_view_settings.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/utils/browser_pdf_viewer.dart';
import 'package:quark/utils/file_viewer_actions.dart';
import 'package:quark/utils/reader_config.dart';
import 'package:quark/widgets/book_reader/book_reader_menu.dart';
import 'package:quark/widgets/layout/file_viewer_chrome.dart';
import 'package:quark/widgets/pdf_viewer/pdf_bytes_view.dart';
import 'package:quark/widgets/pdf_viewer/pdf_reader_body.dart';
import 'package:quark/widgets/pdf_viewer/pdf_view_layout.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:url_launcher/url_launcher.dart';

/// The PDF reader for a PDF on the Quark (#1184, #4902): Quark's own reader
/// on every platform, the web included, wearing the book reader's chrome.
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
/// As in the book reader (#4842), the top bar holds back, the file's name
/// and a "More" menu with Download and, off the web, Open with…. On a web
/// browser that shows PDFs itself, the menu also offers Open in the
/// browser's viewer, for printing or filling in a form. Tapping the middle
/// of the page hides the bar and the page scrubber along the bottom, and
/// tapping it again brings them back; with a screen reader on, they stay.
///
/// The Aa button in the bar opens the "View" panel (#4903), a
/// [QuarkReaderSettingsSheet] under the page on a phone and beside it on a
/// wide screen. Its [QuarkReaderPdfViewControl] lays the pages out one at a
/// time, two side by side, or in one scrolling column, fitted whole or to
/// the page's width (see [pdfLayoutFor]); the choice is kept on this device,
/// apart for upright and sideways, and the reader's page stays put when it
/// changes. One or two at a time, a tap on the left or right third of the
/// page, a swipe, or Left, Right, Page Up, Page Down or Space turns the
/// page; a tap turns nothing while the page is zoomed in. Double-tapping
/// zooms in, and again back out; pinching zooms freely. Under reduced
/// motion pages and zoom jump rather than slide.
///
/// The PDF opens where the reader left off, on any device: a
/// [PdfReaderController] reads and saves the page and the place on it
/// through the reading API, and says so when the place came from another
/// device.
///
/// [PdfViewerPage.bytes] shows a PDF already in memory, such as a saved
/// version of a file (#4715): pdfrx draws it with no reader around it, and
/// with no path behind it the bar offers neither Download nor "Open with…".
///
/// Key prefixes: those of [BookReaderMenu] and [QuarkReaderPdfViewControl],
/// and `reader_settings` on the Aa button.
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
       saveTipsSeen = null;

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

  late bool _tipsVisible =
      widget.bytes == null && !(widget.loadTipsSeen ?? _defaultLoadTipsSeen)();

  final _pdf = PdfViewerController();

  /// Built again only when the view or reduced motion changes: pdfrx
  /// compares its builders by identity, so fresh closures on every rebuild
  /// would read as changed parameters.
  PdfViewerParams? _params;
  (PdfViewSettings, bool)? _paramsFor;

  /// The view the pages were last laid out in, to keep the page when it
  /// changes.
  PdfViewSettings? _view;

  bool _barsVisible = true;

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

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _reader?.load();
    _reader?.addListener(_keepPageAcrossViews);
    _view = _reader?.viewSettings;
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
    _reader?.removeListener(_keepPageAcrossViews);
    _pdf.removeListener(_recordPlace);
    if (widget.controller == null) _reader?.dispose();
    super.dispose();
  }

  Future<void> _openAtSavedPlace(
    PdfDocument document,
    PdfViewerController pdf,
  ) async {
    final start = _reader?.startLocator;
    if (start != null && start.page <= pdf.pageCount) {
      final page = pdf.layout.pageLayouts[start.page - 1];
      await pdf.goToPosition(
        documentOffset: Offset(
          pdf.visibleRect.left,
          page.top + start.offset * page.height,
        ),
      );
    }
    _placed = true;
    _recordPlace();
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
  }

  void _goToPage(int page) =>
      _pdf.goToPage(pageNumber: page, anchor: PdfPageAnchor.top);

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

  PdfViewerParams _paramsForView(PdfViewSettings view) {
    final key = (view, _reduceMotion);
    if (key != _paramsFor) {
      _paramsFor = key;
      _params = pdfViewerParams(
        _pdf,
        onViewerReady: _openAtSavedPlace,
        layoutStrategy: pdfLayoutFor(view),
        paging: pdfPagingFor(view, reduceMotion: key.$2),
        onGeneralTap: _onTap,
        onKey: _onKey,
      );
    }
    return _params!;
  }

  /// When the view changes, brings back the page the reader was on once the
  /// pages are laid out again.
  void _keepPageAcrossViews() {
    final view = _reader?.viewSettings;
    if (view == _view) return;
    _view = view;
    final page = _reader?.page ?? 0;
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
        final view = reader.viewSettings;
        return FileViewerChrome(
          name: widget.name,
          onClose: widget.onClose,
          showBar: _barsVisible,
          hasDownloadAction: true,
          actions: [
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
                        onModeChanged: reader.setViewMode,
                        onFitChanged: reader.setPageFit,
                        onCoverAloneChanged: reader.setCoverAlone,
                      ),
                    ],
                    page: PdfReaderBody(
                      reader: reader,
                      // The panel open takes the scrubber's place.
                      showScrubber: _barsVisible && !reader.settingsOpen,
                      onToggleBars: _toggleBars,
                      onGoToPage: _goToPage,
                      viewer: PdfViewer.uri(
                        FilesService.downloadUrl(
                          widget.filePath,
                          serial: widget.serial,
                        ),
                        headers: FilesService.instance.authHeaders,
                        preferRangeAccess: true,
                        controller: _pdf,
                        params: _paramsForView(view),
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
        );
      },
    );
  }
}
