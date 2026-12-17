import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:quark/controllers/pdf_reader_controller.dart';
import 'package:quark/models/pdf_locator.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/utils/browser_pdf_viewer.dart';
import 'package:quark/utils/file_viewer_actions.dart';
import 'package:quark/widgets/book_reader/book_reader_menu.dart';
import 'package:quark/widgets/layout/file_viewer_chrome.dart';
import 'package:quark/widgets/pdf_viewer/pdf_bytes_view.dart';
import 'package:quark/widgets/pdf_viewer/pdf_reader_body.dart';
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
/// The PDF opens where the reader left off, on any device: a
/// [PdfReaderController] reads and saves the page and the place on it
/// through the reading API, and says so when the place came from another
/// device.
///
/// [PdfViewerPage.bytes] shows a PDF already in memory, such as a saved
/// version of a file (#4715): pdfrx draws it with no reader around it, and
/// with no path behind it the bar offers neither Download nor "Open with…".
///
/// Key prefixes: those of [BookReaderMenu].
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

  const PdfViewerPage({
    super.key,
    required this.filePath,
    required this.name,
    this.serial,
    this.onClose,
    this.controller,
    this.openInBrowser = _launch,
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
       openInBrowser = _launch;

  static void _launch(Uri uri) =>
      launchUrl(uri, mode: LaunchMode.externalApplication);

  @override
  State<PdfViewerPage> createState() => _PdfViewerPageState();
}

class _PdfViewerPageState extends State<PdfViewerPage> {
  late final PdfReaderController? _reader = widget.bytes != null
      ? null
      : widget.controller ??
            PdfReaderController(path: widget.filePath, serial: widget.serial);

  final _pdf = PdfViewerController();

  /// Built once: pdfrx compares its builders by identity, so fresh closures
  /// on every rebuild would read as changed parameters.
  late final PdfViewerParams _params = pdfViewerParams(
    _pdf,
    onViewerReady: _openAtSavedPlace,
  );

  bool _barsVisible = true;

  /// Whether the pages have moved to the saved place; until then a move is
  /// pdfrx laying out, not the reader reading.
  bool _placed = false;

  @override
  void initState() {
    super.initState();
    _reader?.load();
    _pdf.addListener(_recordPlace);
  }

  @override
  void dispose() {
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
      builder: (context, _) => FileViewerChrome(
        name: widget.name,
        onClose: widget.onClose,
        showBar: _barsVisible,
        hasDownloadAction: true,
        actions: [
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
          child: PdfReaderBody(
            reader: reader,
            showScrubber: _barsVisible,
            onToggleBars: _toggleBars,
            onGoToPage: _goToPage,
            viewer: PdfViewer.uri(
              FilesService.downloadUrl(widget.filePath, serial: widget.serial),
              headers: FilesService.instance.authHeaders,
              preferRangeAccess: true,
              controller: _pdf,
              params: _params,
            ),
          ),
        ),
      ),
    );
  }
}
