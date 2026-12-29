import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/book_offline_controller.dart';
import 'package:quark/controllers/comic_reader_controller.dart';
import 'package:quark/models/book.dart';
import 'package:quark/models/book_offline_record.dart';
import 'package:quark/utils/book_offline_text.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/file_browser_dialog_utils.dart';
import 'package:quark/utils/file_browser_path_utils.dart';
import 'package:quark/utils/file_viewer_actions.dart';
import 'package:quark/widgets/book_reader/book_reader_menu.dart';
import 'package:quark/widgets/book_reader/comic_reader_body.dart';
import 'package:quark/widgets/book_reader/comic_reader_layout_menu.dart';
import 'package:quark/widgets/layout/file_route_chrome.dart';
import 'package:quark/widgets/sharing/share_file_button.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The CBZ comic reader page at `/read/<path>` (#4909): renders a comic with
/// [QuarkComicView], lets the reader switch layout mode and right-to-left
/// (manga) order, and saves/resumes their page through `ReadingStateService`.
class ComicReaderPage extends StatefulWidget {
  /// The comic's files-relative path.
  final String filePath;

  /// The drive the comic is on, empty for the internal drive.
  final String deviceSerial;

  /// Optional controller override for tests.
  final ComicReaderController? controller;

  const ComicReaderPage({
    required this.filePath,
    this.deviceSerial = '',
    this.controller,
    super.key,
  });

  @override
  State<ComicReaderPage> createState() => _ComicReaderPageState();
}

class _ComicReaderPageState extends State<ComicReaderPage> {
  late final ComicReaderController _controller =
      widget.controller ??
      ComicReaderController(
        path: widget.filePath,
        serial: serialOrNull(widget.deviceSerial),
      );
  final _viewController = QuarkComicViewController();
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
    if (MediaQuery.accessibleNavigationOf(context)) return;
    setState(() => _barsVisible = !_barsVisible);
  }

  void _download() => downloadViewedFile(
    context,
    path: widget.filePath,
    serial: serialOrNull(widget.deviceSerial),
    name: _name,
  );

  void _share() => shareOpenFile(
    context,
    path: widget.filePath,
    deviceSerial: widget.deviceSerial,
  );

  void _openWith() => openViewedFileWithSystem(
    context,
    path: widget.filePath,
    serial: serialOrNull(widget.deviceSerial),
    name: _name,
  );

  Book get _offlineBook => Book(
    path: widget.filePath,
    fileName: _name,
    deviceSerial: widget.deviceSerial,
    title: _controller.title,
    format: _name.contains('.') ? _name.split('.').last.toLowerCase() : 'cbz',
  );

  Future<void> _saveOffline() async {
    try {
      await BookOfflineController.instance.saveBook(_offlineBook);
      if (mounted) {
        showMessage(context, BookOfflineText.savedNotice(_controller.title));
      }
    } on BookOfflineCanceledException {
      return;
    } catch (e) {
      if (mounted) {
        showMessage(context, Errors.message(e, 'save this comic'));
      }
    }
  }

  void _cancelOffline() =>
      BookOfflineController.instance.cancelDownload(_offlineBook.key);

  Future<void> _removeOffline() async {
    await BookOfflineController.instance.removeBook(_offlineBook.key);
    if (mounted) {
      showMessage(context, BookOfflineText.removedNotice(_controller.title));
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _controller,
      builder: (context, _) {
        final ready =
            !_controller.isLoading &&
            _controller.refusal == null &&
            _controller.error == null;
        return FileRouteChrome(
          showsShare: false,
          filePath: widget.filePath,
          deviceSerial: widget.deviceSerial,
          title: _controller.title,
          showBar: _barsVisible,
          hasDownloadAction: true,
          actions: [
            if (ready)
              ComicReaderLayoutMenu(
                selected: _controller.layoutMode,
                onSelected: _controller.setLayoutMode,
              ),
            if (ready)
              QuarkBarIconButton(
                key: const ValueKey('comic_rtl_toggle'),
                icon: QuarkIcons.bounce,
                tooltip: _controller.rightToLeft
                    ? 'Right to left (on)'
                    : 'Right to left',
                selected: _controller.rightToLeft,
                onPressed: _controller.toggleRightToLeft,
              ),
            ListenableBuilder(
              listenable: BookOfflineController.instance,
              builder: (context, _) {
                final offline = BookOfflineController.instance;
                return BookReaderMenu(
                  onDownload: _download,
                  onShare: _share,
                  onOpenWith: kIsWeb ? null : _openWith,
                  offlineState: offline.isSupported
                      ? offline.stateFor(_offlineBook.key)
                      : null,
                  onSaveOffline: offline.isSupported ? _saveOffline : null,
                  onCancelOffline: offline.isSupported ? _cancelOffline : null,
                  onRemoveOffline: offline.isSupported ? _removeOffline : null,
                  saveOfflineLabel: BookOfflineText.saveAction(),
                  removeOfflineLabel: BookOfflineText.removeAction(),
                );
              },
            ),
          ],
          body: SafeArea(
            top: !_barsVisible,
            child: ComicReaderBody(
              controller: _controller,
              viewController: _viewController,
              onToggleBars: _toggleBars,
              onDownload: _download,
              onOpenWith: kIsWeb ? null : _openWith,
            ),
          ),
        );
      },
    );
  }
}
