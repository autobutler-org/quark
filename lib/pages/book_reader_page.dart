import 'package:flutter/foundation.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/book_reader_controller.dart';
import 'package:quark/models/book.dart';
import 'package:quark/router.dart';
import 'package:quark/utils/file_browser_path_utils.dart';
import 'package:quark/utils/file_viewer_actions.dart';
import 'package:quark/utils/reader_config.dart';
import 'package:quark/widgets/book_reader/book_reader_body.dart';
import 'package:quark/widgets/book_reader/book_reader_menu.dart';
import 'package:quark/widgets/layout/file_route_chrome.dart';
import 'package:quark_icons/quark_icons.dart';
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
/// The Aa button in the bar opens the "Text and page" panel (#4853): a
/// [QuarkReaderSettingsSheet] under the page on a phone and beside it on a
/// wide screen, so the page re-lays out as a setting moves and keeps its
/// place. Reset to defaults asks first.
///
/// The panel also picks the page color (#4859). The whole page, bars and
/// panel included, is drawn in a theme built from the chosen
/// [QuarkReaderPalette], so a dark page never sits under a white bar; Match
/// the app keeps the app's own theme. The theme is always there, so changing
/// color keeps the reader's place.
///
/// Closing the book returns to where it was opened from: Books, the folder
/// in Files, or for a pasted link the folder that holds it. At the end of a
/// book with a next one in its series, **Next: <title>** opens that one in
/// its place (#4893), and closing it returns to the same place.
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
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Read here, not in build, so a change of device text size rebuilds the
    // page with the new starting size.
    _controller.systemTextScale = MediaQuery.textScalerOf(context).scale(1);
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

  Future<void> _confirmReset() async {
    final reset = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => ConfirmDeleteDialog(
        title: 'Reset text and page?',
        body:
            'Text size, boldness and page color go back to how they were the '
            'first time you opened a book.',
        keyPrefix: 'reader_reset',
        confirmLabel: 'Reset',
        destructive: false,
        onConfirm: () => Navigator.of(dialogContext).pop(true),
        onCancel: () => Navigator.of(dialogContext).pop(false),
      ),
    );
    if (reset == true) _controller.resetReaderSettings();
  }

  void _openNext(Book next) => context.go(
    AppRoutes.viewFilePath(
      next.path,
      serial: next.deviceSerial,
      from: AppRoutes.editorOrigin(context),
    ),
  );

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _controller,
      builder: (context, _) {
        final appTheme = Theme.of(context);
        final palettes = QuarkReaderPalettes.of(context);
        final palette = _controller.readerPalette(palettes);
        final settings = _controller.readerSettings;
        final darkPage =
            palette?.isDark ?? appTheme.brightness == Brightness.dark;
        return Theme(
          data: palette?.themeOver(appTheme) ?? appTheme,
          child: FileRouteChrome(
            filePath: widget.filePath,
            deviceSerial: widget.deviceSerial,
            title: _controller.title,
            showBar: _barsVisible,
            hasDownloadAction: true,
            actions: [
              if (_controller.refusal == null && _controller.error == null)
                QuarkBarIconButton(
                  key: const ValueKey('reader_settings'),
                  icon: QuarkIcons.reader_text_settings,
                  tooltip: 'Text and page',
                  selected: _controller.settingsOpen,
                  onPressed: _controller.toggleSettings,
                ),
              BookReaderMenu(
                onDownload: _download,
                onOpenWith: kIsWeb ? null : _openWith,
              ),
            ],
            body: SafeArea(
              top: !_barsVisible,
              child: QuarkReaderSettingsSheet(
                isOpen: _controller.settingsOpen,
                onClose: _controller.closeSettings,
                onReset: _confirmReset,
                sections: [
                  QuarkReaderTextSizeControl(
                    step: _controller.readerSettings.textSizeStep,
                    stepCount: ReaderConfig.textSizes.length,
                    onChanged: _controller.setTextSizeStep,
                  ),
                  QuarkReaderBoldnessControl(
                    weights: ReaderConfig.weights,
                    selected: _controller.readerSettings.weightStep,
                    onChanged: _controller.setWeightStep,
                  ),
                  QuarkReaderPageColorControl(
                    palettes: palettes.all,
                    selected: settings.pageColor,
                    onChanged: _controller.setPageColor,
                    customPage: settings.customPage,
                    customText: settings.customText,
                    onCustomPageChanged: _controller.setCustomPage,
                    onCustomTextChanged: _controller.setCustomText,
                    dimPictures: settings.dimPictures,
                    onDimPicturesChanged: _controller.setDimPictures,
                  ),
                  QuarkReaderNightControl(
                    enabled: settings.darkAtNight,
                    start: settings.nightStartTime,
                    end: settings.nightEndTime,
                    nightLabel: palettes.byId(settings.nightColor)?.label ?? '',
                    onEnabledChanged: _controller.setDarkAtNight,
                    onStartChanged: _controller.setNightStart,
                    onEndChanged: _controller.setNightEnd,
                  ),
                ],
                page: BookReaderBody(
                  controller: _controller,
                  viewController: _viewController,
                  onToggleBars: _toggleBars,
                  onDownload: _download,
                  onOpenWith: kIsWeb ? null : _openWith,
                  onOpenNext: _openNext,
                  dimPictures: settings.dimPictures && darkPage,
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
