import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart'
    show HardwareKeyboard, KeyDownEvent, KeyEvent, LogicalKeyboardKey;
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/book_lookup_controller.dart';
import 'package:quark/controllers/book_offline_controller.dart';
import 'package:quark/controllers/book_reader_controller.dart';
import 'package:quark/controllers/read_aloud_controller.dart';
import 'package:quark/models/book.dart';
import 'package:quark/models/book_offline_record.dart';
import 'package:quark/models/media_session_item.dart';
import 'package:quark/models/reading_annotation.dart';
import 'package:quark/router.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/reader_brightness_service.dart';
import 'package:quark/utils/book_notebook_actions.dart';
import 'package:quark/utils/book_offline_text.dart';
import 'package:quark/utils/book_reader_config.dart';
import 'package:quark/utils/book_selection_actions.dart';
import 'package:quark/utils/clipboard_utils.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/file_browser_dialog_utils.dart';
import 'package:quark/utils/file_browser_path_utils.dart';
import 'package:quark/utils/file_page_navigation.dart';
import 'package:quark/utils/file_viewer_actions.dart';
import 'package:quark/utils/reader_config.dart';
import 'package:quark/widgets/book_reader/book_reader_body.dart';
import 'package:quark/widgets/book_reader/book_reader_menu.dart';
import 'package:quark/widgets/book_reader/book_picture_page.dart';
import 'package:quark/widgets/book_reader/book_reader_picture.dart';
import 'package:quark/widgets/book_reader/reader_style_name_dialog.dart';
import 'package:quark/widgets/layout/file_route_chrome.dart';
import 'package:quark/widgets/sharing/share_file_button.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:url_launcher/url_launcher.dart';

/// The book reader at `/read/<path>` (#4842, #4844, #4849): an EPUB drawn by
/// [QuarkBookView] in pages, opening where the reader left off, with the place
/// saved as they read, on close, and when the app goes to the background. When
/// the book opens at a newer place from another device, a quiet notice offers
/// **Go back** to this device's last place.
///
/// The top bar holds back, the book's title, and a "More" menu with
/// Download and, off the web, Open with…. Tapping the middle of the page
/// hides the bar and page buttons so the book fills the screen, and tapping
/// it again brings them back; with a screen reader on, the bars stay. A
/// protected or fixed-layout book says why it cannot be shown and offers the
/// same ways on.
///
/// Its "Page turning" section (#4864) picks pages or scrolling, the page
/// animation, the tap areas (with a left-handed mirror), and on a phone or
/// tablet the screen direction; on Android the volume buttons can turn pages
/// while the page is open. The screen stays on while reading and is let go
/// on close.
///
/// The Aa button in the bar opens the "Text and page" panel (#4853): a
/// [QuarkReaderSettingsSheet] under the page on a phone and beside it on a
/// wide screen, so the page re-lays out as a setting moves and keeps its
/// place. Its Font section (#4854) offers the bundled book fonts. Reset to
/// defaults asks first.
///
/// The panel also picks the page color (#4859) and warmth (#4861). The whole
/// page, bars and panel included, is drawn in a theme built from the chosen
/// [QuarkReaderPalette] and wrapped in [QuarkReaderWarmthFilter] when warmth is
/// above zero, so a dark page never sits under a white bar and warm lighting
/// covers the bars too; Match the app keeps the app's own theme. The theme is
/// always there, and warmth is a GPU color filter, so changing either keeps the
/// reader's place.
///
/// The Contents button beside it opens the book's table of contents
/// (#4846) the same way, as a [QuarkBookContents], the Search button opens
/// in-book search (#4876) as a [QuarkBookSearchResults], and the Notebook
/// button opens the reader's marks in a [QuarkBookNotebook] (#4871) with export
/// to Files or clipboard. With the bars showing, a [QuarkBookScrubber] along
/// the bottom moves through the whole book. After any jump, from the contents,
/// search, notebook, the scrubber or a link in the book, a "Back to …" chip
/// returns to where the reader was, and so does the system back before it
/// closes the book. A link to the web asks before opening the browser.
///
/// Closing the book returns to where it was opened from: Books, the folder
/// in Files, or for a pasted link the folder that holds it. Reaching the end
/// of the last chapter saves progress 1.0 so the book is marked finished, and
/// shows a [QuarkBookEndPanel] with **Mark as finished** (while not yet
/// finished) and **Back to Books** (#4978). When a next book follows in the
/// series, **Next: <title>** opens that one in its place (#4893), and closing
/// it returns to the same place.
///
/// Tapping a footnote reference opens a compact [QuarkBookNoteSheet] over the
/// page without moving it, with "Go to note" using the jump back chip; tapping
/// a picture opens it full screen, undimmed, in [QuarkBookPictureViewer]
/// (#4877).
class BookReaderPage extends StatefulWidget {
  /// The book's files-relative path.
  final String filePath;

  /// The drive the book is on, empty for the internal drive.
  final String deviceSerial;

  /// The reader's state; a test passes one with fake services.
  final BookReaderController? controller;

  /// The local dictionary lookup controller; a test passes one with fake
  /// services (#4879).
  final BookLookupController? lookupController;

  /// Optional Read Aloud controller; a test passes one with fake speech
  /// services.
  final ReadAloudController? readAloudController;

  /// Opens a web address outside the app; a test passes a fake.
  final void Function(Uri uri) openExternal;

  /// Builds a picture inside the book; null uses [BookReaderPicture]. A test
  /// passes a placeholder to avoid network fetches.
  final QuarkDocumentImageBuilder? imageBuilder;

  /// Whether the book opens with its notebook showing, as it does from the
  /// Books page's Notes tab (#5454).
  final bool openNotebook;

  /// Controls app-window screen brightness on iOS and Android; defaults to
  /// [ReaderBrightnessService.instance] (#5482).
  final ReaderBrightnessService? brightnessService;

  const BookReaderPage({
    required this.filePath,
    this.deviceSerial = '',
    this.openNotebook = false,
    this.controller,
    this.lookupController,
    this.readAloudController,
    this.openExternal = _launchExternal,
    this.imageBuilder,
    this.brightnessService,
    super.key,
  });

  static void _launchExternal(Uri uri) =>
      launchUrl(uri, mode: LaunchMode.externalApplication);

  @override
  State<BookReaderPage> createState() => _BookReaderPageState();
}

class _BookReaderPageState extends State<BookReaderPage>
    with WidgetsBindingObserver {
  late final BookReaderController _controller =
      widget.controller ??
      BookReaderController(
        path: widget.filePath,
        serial: serialOrNull(widget.deviceSerial),
      );
  late final BookLookupController _lookupController =
      widget.lookupController ?? BookLookupController();
  late final ReaderBrightnessService _brightnessService =
      widget.brightnessService ?? ReaderBrightnessService.instance;
  final Object _brightnessLease = Object();
  late final ReadAloudController _readAloud =
      widget.readAloudController ??
      ReadAloudController(
        chapterCount: () => _controller.chapterCount,
        blocksOf: _controller.blocksOf,
        chapterError: _controller.chapterError,
        bookLanguage: () => _controller.bookLanguage,
        currentStartLocator: () =>
            _controller.visibleRange?.start ?? _controller.currentLocator,
        onRequestChapter: (chapter) => _controller.keepChapters(
          chapter,
          chapter + 1 < _controller.chapterCount ? chapter + 1 : chapter,
        ),
        onRetryChapter: _controller.retryChapter,
        onFollowLocator: _followReadAloudLocator,
        onSaveLocator: _saveReadAloudLocator,
        onStopAutoAdvance: _controller.stopAutoAdvance,
        onWakelockChanged: _controller.setReadAloudAwake,
        onAnnounce: _announceReadAloud,
        onReachedEnd: _controller.reachEnd,
        nowReading: _nowReading,
      );
  bool _barsVisible = true;
  bool _hasSelection = false;
  int _lastAnnouncementId = 0;
  bool _internalReadAloudMove = false;
  BookLocator? _lastObservedLocator;

  String get _name => widget.filePath.split('/').last;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _brightnessService.attachReader(_brightnessLease);
    HardwareKeyboard.instance.addHandler(_onKey);
    if (widget.openNotebook && !_controller.notebookOpen) {
      _controller.toggleNotebook();
    }
    _controller.addListener(_onControllerChanged);
    _controller.load();
    unawaited(_readAloud.initialize());
  }

  /// The book as the lock screen shows it while [chapter] is read aloud.
  MediaSessionItem _nowReading(int chapter) => MediaSessionItem(
    id: '${widget.deviceSerial}:${widget.filePath}',
    title: _controller.title,
    artist: _controller.authors.join(', '),
    album: _controller.chapterNames.elementAtOrNull(chapter) ?? '',
    coverPath: widget.filePath,
    coverSerial: serialOrNull(widget.deviceSerial) ?? '',
  );

  void _followReadAloudLocator(BookLocator locator) {
    _internalReadAloudMove = true;
    try {
      _controller.view.ensureLocatorVisible(
        locator,
        reducedMotion: mounted && reduceMotionOf(context),
      );
    } finally {
      _internalReadAloudMove = false;
    }
  }

  void _saveReadAloudLocator(BookLocator locator, {bool flushNow = false}) {
    _internalReadAloudMove = true;
    try {
      _controller.saveReadAloudPosition(locator, flushNow: flushNow);
      _lastObservedLocator = _controller.currentLocator;
    } finally {
      _internalReadAloudMove = false;
    }
  }

  void _announceReadAloud(String message) {
    if (!mounted || !MediaQuery.accessibleNavigationOf(context)) return;
    unawaited(
      SemanticsService.sendAnnouncement(
        View.of(context),
        message,
        Directionality.of(context),
      ),
    );
  }

  bool _onKey(KeyEvent event) {
    if (event is KeyDownEvent &&
        event.logicalKey == LogicalKeyboardKey.escape &&
        _lookupController.isOpen) {
      _lookupController.close();
      return true;
    }
    return _controller.handleVolumeKey(event);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Read here, not in build, so a change of device text size, brightness, or
    // reduced motion rebuilds the page with the current settings.
    _controller.systemTextScale = MediaQuery.textScalerOf(context).scale(1);
    _controller.appBrightness = Theme.of(context).brightness;
    _controller.setReducedMotion(reduceMotionOf(context));
  }

  @override
  void didChangeAccessibilityFeatures() {
    if (mounted) _controller.setReducedMotion(reduceMotionOf(context));
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _brightnessService.onAppLifecycleStateChanged(state);
    _controller.onAppLifecycleStateChanged(state);
    _readAloud.onAppLifecycleStateChanged(state);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _brightnessService.detachReader(_brightnessLease);
    HardwareKeyboard.instance.removeHandler(_onKey);
    _controller.removeListener(_onControllerChanged);
    if (widget.readAloudController == null) {
      _readAloud.dispose();
    } else {
      unawaited(_readAloud.stop());
    }
    if (widget.controller == null) _controller.dispose();
    if (widget.lookupController == null) _lookupController.dispose();
    super.dispose();
  }

  void _goBackToPreviousPlace() {
    final target = _controller.goBackToPreviousPlace();
    if (target != null) _controller.view.jumpTo(target);
  }

  void _onControllerChanged() {
    _readAloud.onChaptersUpdated();
    if (_controller.autoAdvanceActive && _readAloud.active) {
      _readAloud.onAutoAdvanceStarted();
    }
    final observed = _controller.currentLocator;
    if (_lastObservedLocator != null &&
        observed != _lastObservedLocator &&
        !_internalReadAloudMove &&
        !_readAloud.isFollowingView) {
      _readAloud.onManualNavigation();
    }
    _lastObservedLocator = observed;
    _handleAnnouncement();
    final message = _controller.annotationError;
    if (message == null || !mounted) return;
    _controller.clearAnnotationError();
    showMessage(context, message);
  }

  /// Opens the voice list over [context], whose theme, the reader's, colors
  /// the sheet.
  Future<void> _openReadAloudVoices(BuildContext context) async {
    await showModalBottomSheet<void>(
      context: context,
      anchorPoint: QuarkDisplayFeatures.of(
        context,
      ).bottomSheetAnchor(Directionality.of(context)),
      isScrollControlled: true,
      showDragHandle: true,
      backgroundColor: QuarkTokens.of(context).card,
      builder: (sheetContext) => ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(sheetContext).height * 0.7,
        ),
        child: ListenableBuilder(
          listenable: _readAloud,
          builder: (_, _) => QuarkBookReadAloudVoiceSheet(
            voices: [
              for (final voice in _readAloud.visibleVoices)
                ReadAloudVoiceItem(
                  id: voice.id,
                  name: voice.displayName,
                  locale: voice.locale,
                  detail: voice.isEnhanced ? 'Enhanced' : null,
                ),
            ],
            selectedVoiceId: _readAloud.selectedVoice?.id,
            samplingVoiceId: _readAloud.samplingVoiceId,
            showAllLanguages: _readAloud.showAllLanguages,
            onSelectVoice: (id) {
              unawaited(_readAloud.selectVoiceById(id));
              Navigator.of(sheetContext).pop();
            },
            onPlaySample: (id) => unawaited(_readAloud.playSampleById(id)),
            onShowAllLanguagesChanged: _readAloud.setShowAllLanguages,
            onClose: () => Navigator.of(sheetContext).pop(),
            emptyMessage: Errors.readAloudNoOfflineVoice(),
            systemVoiceTip: Errors.readAloudVoiceTip(),
          ),
        ),
      ),
    );
  }

  void _handleAnnouncement() {
    final next = _controller.announcement;
    if (next == null || next.id == _lastAnnouncementId) return;
    _lastAnnouncementId = next.id;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(
        SemanticsService.sendAnnouncement(
          View.of(context),
          next.message,
          Directionality.of(context),
        ),
      );
    });
  }

  void _toggleBars() {
    // A screen reader has no way to find a hidden bar again.
    if (MediaQuery.accessibleNavigationOf(context)) return;
    setState(() => _barsVisible = !_barsVisible);
  }

  void _showReadingTips() {
    if (!_barsVisible) setState(() => _barsVisible = true);
    _controller.showReadingTips();
  }

  void _handleSelectionChanged(BookSelection? selection) {
    final active = selection != null;
    if (active == _hasSelection) return;
    setState(() => _hasSelection = active);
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
    format: _name.contains('.') ? _name.split('.').last.toLowerCase() : 'epub',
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
        showMessage(context, Errors.message(e, 'save this book'));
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

  Future<void> _confirmReset() async {
    final reset = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => ConfirmDeleteDialog(
        title: 'Reset text and page?',
        body: _brightnessService.isSupported
            ? 'Warmth, brightness, text size, boldness, page color, font, '
                  'layout, progress, page turning and reading ruler go back '
                  'to how they were the first time you opened a book.'
            : 'Warmth, text size, boldness, page color, font, layout, '
                  'progress, page turning and reading ruler go back to how '
                  'they were the first time you opened a book.',
        keyPrefix: 'reader_reset',
        confirmLabel: 'Reset',
        destructive: false,
        onConfirm: () => Navigator.of(dialogContext).pop(true),
        onCancel: () => Navigator.of(dialogContext).pop(false),
      ),
    );
    if (reset == true) {
      _controller.resetReaderSettings();
      _brightnessService.matchDevice();
    }
  }

  Future<void> _saveStyle() => ReaderStyleNameDialog.show(
    context,
    title: 'Save this as a style',
    submitLabel: 'Save',
    action: 'save the style',
    onSave: _controller.saveCurrentAsStyle,
  );

  Future<void> _renameStyle(String id) async {
    final style = _controller.savedStyles.where((s) => s.id == id).firstOrNull;
    if (style == null) return;
    await ReaderStyleNameDialog.show(
      context,
      title: 'Rename style',
      submitLabel: 'Rename',
      action: 'rename the style',
      initialName: style.name,
      onSave: (name) => _controller.renameStyle(id, name),
    );
  }

  Future<void> _confirmDeleteStyle(String id) async {
    final style = _controller.savedStyles.where((s) => s.id == id).firstOrNull;
    if (style == null) return;
    final delete = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => ConfirmDeleteDialog(
        title: 'Delete "${style.name}"?',
        body:
            'This removes the saved style from your account on every device. '
            'Your current reading settings stay as they are.',
        keyPrefix: 'reader_style_delete_dialog',
        confirmLabel: 'Delete',
        destructive: true,
        onConfirm: () => Navigator.of(dialogContext).pop(true),
        onCancel: () => Navigator.of(dialogContext).pop(false),
      ),
    );
    if (delete == true) await _controller.deleteStyle(id);
  }

  void _openNext(Book next) => replaceFilePage(
    GoRouter.of(context),
    AppRoutes.viewFilePath(
      next.path,
      serial: next.deviceSerial,
      from: AppRoutes.editorOrigin(context),
    ),
  );

  Future<void> _openLink(String href) async {
    final uri = Uri.tryParse(href);
    if (uri == null ||
        !const {'http', 'https', 'mailto'}.contains(uri.scheme)) {
      return;
    }
    final open = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => ConfirmDeleteDialog(
        title: 'Open this link?',
        body:
            'It opens in your web browser, outside the book:\n\n'
            '${uri.toString()}',
        keyPrefix: 'book_link_open',
        confirmLabel: 'Open',
        destructive: false,
        onConfirm: () => Navigator.of(dialogContext).pop(true),
        onCancel: () => Navigator.of(dialogContext).pop(false),
      ),
    );
    if (open == true) widget.openExternal(uri);
  }

  void _openImage(QuarkDocumentImage image, ThemeData readerTheme) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (routeContext) => Theme(
          data: readerTheme,
          child: BookPicturePage(
            caption: image.alt,
            picture:
                widget.imageBuilder?.call(routeContext, image) ??
                BookReaderPicture(
                  image: image,
                  filePath: _controller.path,
                  serial: _controller.serial,
                ),
          ),
        ),
      ),
    );
  }

  Future<void> _addNoteOnSelection(
    BuildContext dialogHostContext,
    BookSelection selection,
  ) async {
    final note = await showBookNoteDialog(
      dialogHostContext,
      excerpt: selection.text,
      highlightColor: _controller.lastHighlightColor,
    );
    if (note == null || !mounted) return;
    unawaited(_controller.addHighlight(selection, note: note));
  }

  Future<void> _editHighlightNote(
    BuildContext dialogHostContext,
    BookHighlight highlight,
  ) async {
    final note = await showBookNoteDialog(
      dialogHostContext,
      excerpt: highlight.text,
      initialNote: highlight.note,
      highlightColor: highlight.color,
    );
    if (note == null || !mounted) return;
    unawaited(_controller.updateHighlightNote(highlight.id, note));
  }

  Future<void> _markFinished() async {
    try {
      await _controller.markFinished();
    } catch (e) {
      if (mounted) {
        showMessage(context, Errors.message(e, 'mark the book finished'));
      }
    }
  }

  void _backToBooks() => context.go(AppRoutes.books);

  void _openLookupSettings() =>
      context.go(AppRoutes.settingsTab(SettingsTab.maintenance));

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([
        _controller,
        _lookupController,
        _readAloud,
        _brightnessService,
      ]),
      builder: (context, _) {
        final appTheme = Theme.of(context);
        final palettes = QuarkReaderPalettes.of(context);
        final palette = _controller.readerPalette(palettes);
        final settings = _controller.readerSettings;
        final darkPage =
            palette?.isDark ?? appTheme.brightness == Brightness.dark;
        final readerTheme = palette?.themeOver(appTheme) ?? appTheme;
        final barsVisible =
            _barsVisible || MediaQuery.accessibleNavigationOf(context);
        return Theme(
          data: readerTheme,
          child: Builder(
            builder: (themedContext) => QuarkReaderWarmthFilter(
              warmth: settings.warmth,
              child: FileRouteChrome(
                showsShare: false,
                filePath: widget.filePath,
                deviceSerial: widget.deviceSerial,
                title: _controller.title,
                showBar: barsVisible,
                hasDownloadAction: true,
                backStep: _lookupController.isOpen
                    ? _lookupController.close
                    : _controller.openNoteData != null
                    ? _controller.closeNote
                    : _controller.canGoBack
                    ? _controller.goBack
                    : null,
                actions: [
                  if (_controller.refusal == null &&
                      _controller.error == null &&
                      _readAloud.isAvailable)
                    QuarkBarIconButton(
                      key: const ValueKey('reader_read_aloud'),
                      icon: QuarkIcons.reader_read_aloud,
                      tooltip: _readAloud.active
                          ? 'Stop reading aloud'
                          : 'Read aloud',
                      selected: _readAloud.active,
                      onPressed: () =>
                          unawaited(_readAloud.toggleFromToolbar()),
                    ),
                  if (_controller.refusal == null && _controller.error == null)
                    QuarkBarIconButton(
                      key: const ValueKey('reader_auto_advance'),
                      icon: _controller.autoAdvanceActive
                          ? QuarkIcons.stop
                          : QuarkIcons.play_arrow,
                      tooltip: _controller.autoAdvanceActive
                          ? 'Stop auto-advance'
                          : 'Auto-advance',
                      selected: _controller.autoAdvanceActive,
                      onPressed: _controller.toggleAutoAdvance,
                    ),
                  if (_controller.refusal == null && _controller.error == null)
                    QuarkBarIconButton(
                      key: const ValueKey('reader_bookmark'),
                      icon: _controller.isCurrentPageBookmarked
                          ? QuarkIcons.reader_bookmark_filled
                          : QuarkIcons.reader_bookmark,
                      tooltip: 'Bookmark this page',
                      selected: _controller.isCurrentPageBookmarked,
                      onPressed: _controller.toggleBookmark,
                    ),
                  if (_controller.refusal == null && _controller.error == null)
                    QuarkBarIconButton(
                      key: const ValueKey('reader_search'),
                      icon: QuarkIcons.search,
                      tooltip: 'Search in book',
                      selected: _controller.searchOpen,
                      onPressed: _controller.toggleSearch,
                    ),
                  if (_controller.refusal == null && _controller.error == null)
                    QuarkBarIconButton(
                      key: const ValueKey('reader_notebook'),
                      icon: QuarkIcons.reader_notebook,
                      tooltip: 'Notebook',
                      selected: _controller.notebookOpen,
                      onPressed: _controller.toggleNotebook,
                    ),
                  if (_controller.refusal == null && _controller.error == null)
                    QuarkBarIconButton(
                      key: const ValueKey('reader_contents'),
                      icon: QuarkIcons.reader_contents,
                      tooltip: 'Contents',
                      selected: _controller.contentsOpen,
                      onPressed: _controller.toggleContents,
                    ),
                  if (_controller.refusal == null && _controller.error == null)
                    QuarkBarIconButton(
                      key: const ValueKey('reader_settings'),
                      icon: QuarkIcons.reader_text_settings,
                      tooltip: 'Text and page',
                      selected: _controller.settingsOpen,
                      onPressed: _controller.toggleSettings,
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
                        onSaveOffline: offline.isSupported
                            ? _saveOffline
                            : null,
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
                  top: !barsVisible,
                  child: Stack(
                    children: [
                      Positioned.fill(
                        child: QuarkReaderSettingsSheet(
                          isOpen: _controller.settingsOpen,
                          onClose: _controller.closeSettings,
                          onShowTips: _showReadingTips,
                          onReset: _confirmReset,
                          sections: [
                            QuarkReaderLightControl(
                              warmthStep: settings.warmthStep,
                              warmthStepCount: ReaderConfig.warmthSteps.length,
                              onWarmthChanged: _controller.setWarmthStep,
                              brightnessSteps: ReaderConfig.brightnessSteps,
                              brightnessStep: _brightnessService.brightnessStep,
                              isMatchingDevice:
                                  _brightnessService.isMatchingDevice,
                              onBrightnessChanged:
                                  _brightnessService.isSupported
                                  ? _brightnessService.setBrightnessStep
                                  : null,
                              onMatchDevice: _brightnessService.matchDevice,
                            ),
                            QuarkReaderStylesSection(
                              styles: [
                                for (final style in _controller.allStyles)
                                  style.toItem(palettes),
                              ],
                              selectedId: _controller.selectedStyleId,
                              isEdited: _controller.isActiveStyleEdited,
                              isBusy: _controller.isSavingStyle,
                              atLimit: !_controller.canSaveMoreStyles,
                              error: _controller.styleError == null
                                  ? null
                                  : Errors.message(
                                      _controller.styleError,
                                      'save your styles',
                                    ),
                              onSelect: _controller.applyStyle,
                              onSaveAsStyle: _controller.canSaveMoreStyles
                                  ? _saveStyle
                                  : null,
                              onUpdateSelected: _controller.canUpdateActiveStyle
                                  ? _controller.updateActiveStyle
                                  : null,
                              onRename: _renameStyle,
                              onDelete: _confirmDeleteStyle,
                            ),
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
                            QuarkReaderFontControl(
                              fonts: ReaderConfig.fonts,
                              selected: settings.font,
                              onChanged: _controller.setFont,
                            ),
                            QuarkReaderLayoutSection(
                              lineSpacingStep:
                                  _controller.readerSettings.lineHeightStep,
                              lineSpacingCount: ReaderConfig.lineHeights.length,
                              onLineSpacingChanged:
                                  _controller.setLineHeightStep,
                              marginStep:
                                  _controller.readerSettings.sideMarginStep,
                              marginCount: ReaderConfig.sideMargins.length,
                              onMarginChanged: _controller.setSideMarginStep,
                              paragraphStyle:
                                  _controller.readerSettings.paragraphStyle,
                              onParagraphStyleChanged:
                                  _controller.setParagraphStyle,
                              textAlign: _controller.readerSettings.textAlign,
                              onTextAlignChanged: _controller.setTextAlign,
                              hyphenate: _controller.readerSettings.hyphenate,
                              onHyphenateChanged: _controller.setHyphenate,
                              hyphenationAvailability:
                                  _controller.hyphenationAvailability,
                              letterSpacings: ReaderConfig.letterSpacings,
                              letterSpacingStep:
                                  _controller.readerSettings.letterSpacingStep,
                              onLetterSpacingChanged:
                                  _controller.setLetterSpacingStep,
                              wordSpacings: ReaderConfig.wordSpacings,
                              wordSpacingStep:
                                  _controller.readerSettings.wordSpacingStep,
                              onWordSpacingChanged:
                                  _controller.setWordSpacingStep,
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
                              nightLabel:
                                  palettes.byId(settings.nightColor)?.label ??
                                  '',
                              onEnabledChanged: _controller.setDarkAtNight,
                              onStartChanged: _controller.setNightStart,
                              onEndChanged: _controller.setNightEnd,
                            ),
                            QuarkReaderProgressControl(
                              selected: settings.progressDisplay,
                              onChanged: _controller.setProgressDisplay,
                            ),
                            QuarkReaderPageTurningControl(
                              active: _controller.autoAdvanceActive,
                              stopAtChapterEnd: settings.stopAtChapterEnd,
                              mode: _controller.readingMode,
                              onModeChanged: _controller.setReadingMode,
                              animation: settings.pageAnimation,
                              reducedMotion: reduceMotionOf(context),
                              onAnimationChanged: _controller.setPageAnimation,
                              tapLayout: settings.tapLayout,
                              tapEdgeFraction: ReaderConfig.tapEdgeFraction,
                              onTapLayoutChanged: _controller.setTapLayout,
                              volumeKeysTurnPages: settings.volumeKeysTurnPages,
                              onVolumeKeysChanged: _controller.hasVolumeKeys
                                  ? _controller.setVolumeKeysTurnPages
                                  : null,
                              keepScreenOn: settings.keepScreenOn,
                              keepScreenOnHint:
                                  'The screen stays on while you read, and '
                                  'turns off by itself after '
                                  '${ReaderConfig.keepScreenOnIdleTimeout.inMinutes} '
                                  'minutes without a page turn.',
                              onKeepScreenOnChanged:
                                  _controller.setKeepScreenOn,
                              rotationLock: settings.rotationLock,
                              onRotationLockChanged: _controller.canLockRotation
                                  ? _controller.setRotationLock
                                  : null,
                              wordsPerMinute: _controller.autoAdvanceWpm,
                              onToggleAutoAdvance:
                                  _controller.toggleAutoAdvance,
                              onStopAtChapterEndChanged:
                                  _controller.setStopAtChapterEnd,
                            ),
                            QuarkReaderComfortControl(
                              settings: settings.readingRuler,
                              palette: palette,
                              onChanged: _controller.setReadingRuler,
                            ),
                          ],
                          page: QuarkBookContents(
                            isOpen: _controller.contentsOpen,
                            entries: _controller.contents,
                            currentChapter: _controller.currentChapter,
                            onSelect: _controller.goToEntry,
                            onClose: _controller.closeContents,
                            page: QuarkBookSearchResults(
                              isOpen: _controller.searchOpen,
                              query: _controller.searchQuery,
                              results: _controller.searchHits,
                              hasSearched: _controller.hasSearched,
                              isLoading: _controller.isSearching,
                              isLoadingMore: _controller.isLoadingMoreSearch,
                              hasMore: _controller.hasMoreSearch,
                              error: _controller.searchError == null
                                  ? null
                                  : Errors.message(
                                      _controller.searchError,
                                      'search this book',
                                    ),
                              activeIndex: _controller.activeSearchIndex,
                              minQueryLength: BookReaderConfig.minSearchQuery,
                              onQueryChanged: _controller.setSearchQuery,
                              onQuerySubmitted: _controller.submitSearch,
                              onSelect: _controller.selectSearchHit,
                              onLoadMore: _controller.loadMoreSearchResults,
                              onRetry: _controller.retrySearch,
                              onClose: _controller.closeSearch,
                              onPrevious: _controller.previousSearchMatch,
                              onNext: _controller.nextSearchMatch,
                              onReopen: _controller.openSearch,
                              onDismissSearch: _controller.clearSearch,
                              page: QuarkBookNotebook(
                                isOpen: _controller.notebookOpen,
                                entries: _controller.notebookEntries,
                                filter: _controller.notebookFilter,
                                onFilterChanged: _controller.setNotebookFilter,
                                onSelect: (entry) => unawaited(
                                  _controller.goToAnnotation(entry.id),
                                ),
                                onRemove: (entry) => unawaited(
                                  _controller.removeAnnotation(entry.id),
                                ),
                                onEditNote: (entry, note) => unawaited(
                                  _controller.updateAnnotationNote(
                                    entry.id,
                                    note,
                                  ),
                                ),
                                onClose: _controller.closeNotebook,
                                onCopyAll: () => unawaited(
                                  copyToClipboard(
                                    themedContext,
                                    _controller.notebookMarkdown,
                                  ),
                                ),
                                onSaveToFile:
                                    AppSettings.instance.hasApp(AppId.files)
                                    ? () => unawaited(
                                        saveBookNotebookToFiles(
                                          themedContext,
                                          _controller,
                                          listFiles: _controller.listFiles,
                                        ),
                                      )
                                    : null,
                                isLoading: _controller.annotationsLoading,
                                isSaving: _controller.isExportingNotes,
                                error: _controller.annotationsLoadError == null
                                    ? null
                                    : Errors.message(
                                        _controller.annotationsLoadError,
                                        'load your notebook',
                                      ),
                                onRetry: _controller.reloadAnnotations,
                                maxNoteLength: ReadingAnnotation.maxNoteChars,
                                page: NotificationListener<ScrollUpdateNotification>(
                                  onNotification: (_) {
                                    _controller.recordReadingActivity();
                                    return false;
                                  },
                                  child: BookReaderBody(
                                    controller: _controller,
                                    barsVisible: barsVisible,
                                    hasSelection: _hasSelection,
                                    onToggleBars: _toggleBars,
                                    // A panel, note sheet, active auto-advance,
                                    // lookup sheet, or active Read Aloud takes
                                    // the scrubber's place.
                                    showScrubber:
                                        barsVisible &&
                                        !_controller.settingsOpen &&
                                        !_controller.contentsOpen &&
                                        !_controller.searchOpen &&
                                        !_controller.notebookOpen &&
                                        _controller.openNoteData == null &&
                                        !_lookupController.isOpen &&
                                        !_controller.autoAdvanceActive &&
                                        !_readAloud.active,
                                    onOpenLink: _openLink,
                                    onOpenImage: (image) =>
                                        _openImage(image, readerTheme),
                                    imageBuilder: widget.imageBuilder,
                                    onDownload: _download,
                                    onOpenWith: kIsWeb ? null : _openWith,
                                    onOpenNext: _openNext,
                                    onMarkFinished: _markFinished,
                                    onBackToBooks: _backToBooks,
                                    onSelectionChanged: _handleSelectionChanged,
                                    selectionActionsBuilder: (selection) =>
                                        buildBookSelectionActions(
                                          themedContext,
                                          selection: selection,
                                          onAfterAction:
                                              _controller.view.clearSelection,
                                          onLookUp: (text) => unawaited(
                                            _lookupController.openLookup(
                                              text,
                                              bookLanguage: _controller
                                                  .manifest
                                                  ?.language,
                                            ),
                                          ),
                                          onSearchInBook:
                                              _controller.searchForSelection,
                                          onHighlight: (sel) => unawaited(
                                            _controller.addHighlight(sel),
                                          ),
                                          onNote: (sel) => unawaited(
                                            _addNoteOnSelection(
                                              themedContext,
                                              sel,
                                            ),
                                          ),
                                          onReadFromHere: _readAloud.isAvailable
                                              ? (sel) => unawaited(
                                                  _readAloud.start(
                                                    fromLocator:
                                                        sel.range.start,
                                                  ),
                                                )
                                              : null,
                                        ),
                                    onEditHighlightNote: (highlight) =>
                                        unawaited(
                                          _editHighlightNote(
                                            themedContext,
                                            highlight,
                                          ),
                                        ),
                                    onCopyHighlight: (highlight) => unawaited(
                                      copySelectedBookText(
                                        themedContext,
                                        highlight.text,
                                      ),
                                    ),
                                    dimPictures:
                                        settings.dimPictures && darkPage,
                                    onGoBack: _goBackToPreviousPlace,
                                    onDismissResumeNotice:
                                        _controller.dismissResumeNotice,
                                    palette: palette,
                                    lookupController: _lookupController,
                                    onLookupSearchInBook:
                                        _controller.searchForSelection,
                                    onLookupSearchWeb: (word) => unawaited(
                                      searchBookTextOnWeb(themedContext, word),
                                    ),
                                    onLookupOpenSettings: _openLookupSettings,
                                    readAloud: _readAloud,
                                    onOpenReadAloudVoices: () => unawaited(
                                      _openReadAloudVoices(themedContext),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                      Positioned.fill(
                        child: QuarkReaderTips(
                          visible: _controller.tipsVisible,
                          tapLayout: settings.tapLayout,
                          onDismiss: _controller.dismissReadingTips,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
