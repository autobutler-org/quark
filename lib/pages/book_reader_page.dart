import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/book_reader_controller.dart';
import 'package:quark/utils/file_browser_path_utils.dart';
import 'package:quark/utils/file_viewer_actions.dart';
import 'package:quark/widgets/book_reader/book_reader_body.dart';
import 'package:quark/widgets/book_reader/book_reader_menu.dart';
import 'package:quark/widgets/layout/file_route_chrome.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The book reader at `/read/<path>` (#4842): an EPUB drawn by
/// [QuarkBookView] in one continuous scroll, opening where the reader left
/// off, with the place saved as they read.
///
/// The top bar holds back, the book's title, and a "More" menu with
/// Download and, off the web, Open with…. Tapping the middle of the page
/// hides the bar so the book fills the screen, and tapping it again brings
/// it back; with a screen reader on, the bar stays. A protected or
/// fixed-layout book says why it cannot be shown and offers the same ways
/// on.
///
/// Closing the book returns to where it was opened from: Books, the folder
/// in Files, or for a pasted link the folder that holds it.
class BookReaderPage extends StatefulWidget {
  /// The book's files-relative path.
  final String filePath;

  /// The drive the book is on, empty for the internal drive.
  final String deviceSerial;

  /// The reader's state; a test passes one with fake services.
  final BookReaderController? controller;

  const BookReaderPage({
    required this.filePath,
    this.deviceSerial = '',
    this.controller,
    super.key,
  });

  @override
  State<BookReaderPage> createState() => _BookReaderPageState();
}

class _BookReaderPageState extends State<BookReaderPage> {
  late final BookReaderController _controller =
      widget.controller ??
      BookReaderController(
        path: widget.filePath,
        serial: serialOrNull(widget.deviceSerial),
      );
  final _viewController = QuarkBookViewController();
  bool _barsVisible = true;

  String get _name => widget.filePath.split('/').last;

  @override
  void initState() {
    super.initState();
    _controller.load();
  }

  @override
  void dispose() {
    if (widget.controller == null) _controller.dispose();
    super.dispose();
  }

  void _toggleBars() {
    // A screen reader has no way to find a hidden bar again.
    if (MediaQuery.accessibleNavigationOf(context)) return;
    setState(() => _barsVisible = !_barsVisible);
  }

  void _download() => downloadViewedFile(
    context,
    path: widget.filePath,
    serial: serialOrNull(widget.deviceSerial),
    name: _name,
  );

  void _openWith() => openViewedFileWithSystem(
    context,
    path: widget.filePath,
    serial: serialOrNull(widget.deviceSerial),
    name: _name,
  );

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _controller,
      builder: (context, _) => FileRouteChrome(
        filePath: widget.filePath,
        deviceSerial: widget.deviceSerial,
        title: _controller.title,
        showBar: _barsVisible,
        hasDownloadAction: true,
        actions: [
          BookReaderMenu(
            onDownload: _download,
            onOpenWith: kIsWeb ? null : _openWith,
          ),
        ],
        body: SafeArea(
          top: !_barsVisible,
          child: BookReaderBody(
            controller: _controller,
            viewController: _viewController,
            onToggleBars: _toggleBars,
            onDownload: _download,
            onOpenWith: kIsWeb ? null : _openWith,
          ),
        ),
      ),
    );
  }
}
