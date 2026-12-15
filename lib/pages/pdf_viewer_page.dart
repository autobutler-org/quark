import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/utils/file_viewer_actions.dart';
import 'package:quark/widgets/layout/file_viewer_chrome.dart';
import 'package:quark/widgets/pdf_viewer/browser_pdf_view.dart';
import 'package:quark/widgets/pdf_viewer/pdf_bytes_view.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// A full-screen viewer for a PDF on the Quark, with Download and, off web,
/// "Open with…" in the top bar (#1184).
///
/// On web the browser's own PDF viewer shows it, in a [BrowserPdfView]: it
/// scrolls and zooms better than anything drawn into the app's canvas, and
/// brings its own page controls. Its iframe cannot send a header, so it loads
/// the same token-carrying media URL the video player does.
///
/// Everywhere else, and in a browser with no PDF viewer of its own, pdfrx
/// draws the pages in a scrolling, zoomable column with its scroll thumb,
/// which shows the page number. pdfrx reads the download endpoint itself,
/// authenticated by the session's `Authorization` header. Off web it asks for
/// byte ranges, so a large PDF opens before it has all arrived. In a browser
/// it fetches the whole file: pdfrx's range mode there starts with a `HEAD`
/// request, which the download endpoint does not answer.
///
/// [PdfViewerPage.bytes] shows a PDF already in memory, such as a saved
/// version of a file (#4715): pdfrx draws it on every platform, and with no
/// path behind it the bar offers neither Download nor "Open with…".
///
/// Key prefixes: `pdf_viewer_download`, `pdf_viewer_open_with`.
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

  const PdfViewerPage({
    super.key,
    required this.filePath,
    required this.name,
    this.serial,
    this.onClose,
  }) : bytes = null;

  /// Shows the PDF [bytes], read-only, titled [name].
  const PdfViewerPage.bytes({
    super.key,
    required Uint8List this.bytes,
    required this.name,
    this.onClose,
  }) : filePath = '',
       serial = null;

  @override
  State<PdfViewerPage> createState() => _PdfViewerPageState();
}

class _PdfViewerPageState extends State<PdfViewerPage> {
  bool _downloading = false;
  bool _opening = false;

  final _controller = PdfViewerController();

  /// Built once: pdfrx compares its builders by identity, so fresh closures
  /// on every rebuild would read as changed parameters.
  late final PdfViewerParams _params = pdfViewerParams(_controller);

  Future<void> _download() async {
    setState(() => _downloading = true);
    await downloadViewedFile(
      context,
      path: widget.filePath,
      serial: widget.serial,
      name: widget.name,
    );
    if (mounted) setState(() => _downloading = false);
  }

  Future<void> _openWith() async {
    setState(() => _opening = true);
    await openViewedFileWithSystem(
      context,
      path: widget.filePath,
      serial: widget.serial,
      name: widget.name,
    );
    if (mounted) setState(() => _opening = false);
  }

  @override
  Widget build(BuildContext context) {
    final bytes = widget.bytes;
    return FileViewerChrome(
      name: widget.name,
      onClose: widget.onClose,
      hasDownloadAction: bytes == null,
      actions: [
        if (bytes == null)
          QuarkBarIconButton(
            key: const ValueKey('pdf_viewer_download'),
            icon: QuarkIcons.download_outlined,
            tooltip: 'Download',
            isBusy: _downloading,
            onPressed: _download,
          ),
        if (bytes == null && !kIsWeb)
          QuarkBarIconButton(
            key: const ValueKey('pdf_viewer_open_with'),
            icon: QuarkIcons.open_in_new,
            tooltip: 'Open with…',
            isBusy: _opening,
            onPressed: _openWith,
          ),
      ],
      body: bytes != null
          ? PdfBytesView(bytes: bytes, name: widget.name)
          : browserHasPdfViewer
          ? BrowserPdfView(
              url: FilesService.constructMediaUrl(
                widget.filePath,
                serial: widget.serial,
              ),
            )
          : PdfViewer.uri(
              FilesService.downloadUrl(widget.filePath, serial: widget.serial),
              headers: FilesService.instance.authHeaders,
              // Range mode in a browser needs a HEAD the Quark does not answer.
              preferRangeAccess: !kIsWeb,
              controller: _controller,
              params: _params,
            ),
    );
  }
}
