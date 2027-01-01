import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/utils/file_browser_dialog_utils.dart';
import 'package:quark/widgets/layout/chrome_app_bar.dart';
import 'package:flutter/services.dart';
import 'package:flutter_quill/flutter_quill.dart';
import 'package:go_router/go_router.dart';
import 'package:printing/printing.dart';
import 'package:quark/controllers/document_draft_controller.dart';
import 'package:quark/controllers/document_save_controller.dart';
import 'package:quark/models/document_draft.dart';
import 'package:quark/models/document_save.dart';
import 'package:quark/models/file_node.dart';
import 'package:quark/router.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/utils/auto_save_scheduler.dart';
import 'package:quark/utils/copy_download.dart';
import 'package:quark/utils/document_markdown_shortcuts.dart';
import 'package:quark/utils/document_pdf.dart';
import 'package:quark/utils/editor_focus_restore.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/file_browser_path_utils.dart';
import 'package:quark/utils/file_page_navigation.dart';
import 'package:quark/utils/files_route_path_utils.dart';
import 'package:quark/utils/rename_doc_sheet.dart';
import 'package:quark/widgets/document_editor/document_conflict_dialog.dart';
import 'package:quark/widgets/document_editor/document_draft_dialog.dart';
import 'package:quark/widgets/document_editor/document_editor_body.dart';
import 'package:quark/widgets/document_editor/document_more_sheet.dart';
import 'package:quark/widgets/document_editor/highlight_picker_dialog.dart';
import 'package:quark/widgets/layout/embedded_file_pane_scope.dart';
import 'package:quark/widgets/layout/embedded_file_viewer_header.dart';
import 'package:quark/widgets/layout/leave_pop_scope.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/settings_service.dart';
import 'package:quark/widgets/sharing/share_file_button.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Swallows Ctrl/Cmd+F inside a [QuillEditor] and runs [onToggle] instead.
///
/// flutter_quill binds Ctrl/Cmd+F to its own modal search dialog
/// (`OpenSearchIntent`), which would open on top of our inline find bar. A
/// `customShortcuts` entry does win today, but only by accident:
/// `SingleActivator` compares by identity, so the caller's entry and the
/// package's non-const default never collide in the merged map and ours is
/// simply found first. That is an implementation detail, not a documented
/// contract, so this hangs off `onKeyPressed`, which runs on the editor's own
/// focus node before any `Shortcuts` layer and does not depend on map
/// ordering. Returning a non-null result stops the event there (#1046).
///
/// Returns null for anything else so flutter_quill handles keys as usual.
KeyEventResult? quillFindKeyInterceptor(KeyEvent event, VoidCallback onToggle) {
  if (event.logicalKey != LogicalKeyboardKey.keyF) return null;
  final modified =
      HardwareKeyboard.instance.isControlPressed ||
      HardwareKeyboard.instance.isMetaPressed;
  if (!modified) return null;
  if (event is KeyDownEvent) onToggle();
  return KeyEventResult.handled;
}

/// The editor for one `.qdoc` document: read-only until the user starts editing, with auto-save, find, a word
/// count, and PDF export and printing. Once the document has loaded, the title renames the file itself.
class DocumentEditorPage extends StatefulWidget {
  final String filePath;
  final String deviceSerial;

  /// Opens ready to type instead of read-only. Set by the create flows: a
  /// document the user just made has nothing to read yet (#1568).
  final bool startInEditMode;

  const DocumentEditorPage({
    required this.filePath,
    this.deviceSerial = '',
    this.startInEditMode = false,
    super.key,
  });

  @override
  State<DocumentEditorPage> createState() => _DocumentEditorPageState();
}

class _DocumentEditorPageState extends State<DocumentEditorPage>
    with WidgetsBindingObserver {
  late QuillController _controller;
  final FocusNode _editorFocus = FocusNode();
  final ScrollController _scrollController = ScrollController();

  bool _loading = true;
  bool _exporting = false;
  bool _renaming = false;

  /// The thrown object, not its message — the render decides whether it means
  /// "your Quark is unreachable" or "the request failed" (#1637).
  Object? _error;

  // Read-only / edit mode (#939)
  late bool _isReadOnly = !widget.startInEditMode;

  // Edit button glow hint (#940)
  bool _hintEditButton = false;
  Timer? _hintTimer;

  // Dark page mode (#938) and auto-save follow the account (#1914).
  bool get _editorDarkPage => AppSettings.instance.documentDarkPage.value;
  bool get _autoSaveEnabled => AppSettings.instance.documentAutoSave.value;

  // Saving, retrying and the save status (#5389).
  late DocumentSaveController _saves;

  /// The conflict the user has been asked about, so that only a new save asks
  /// again (#5391).
  DocumentSaveFailure? _askedAbout;

  // Unsaved edits kept on this device, and where the document is (#5390).
  late DocumentDraftController _drafts;

  // Word count. `toPlainText()` walks the whole document, so it is recomputed
  // on a debounce and published through a notifier — the count changing
  // rebuilds the status bar rather than the whole page (#1816).
  static const _wordCountDelay = Duration(milliseconds: 300);
  final ValueNotifier<int> _wordCount = ValueNotifier(0);
  Timer? _wordCountTimer;
  StreamSubscription<DocChange>? _docChanges;

  // In-document find bar (#1046)
  bool _showFindBar = false;

  // Focus restoration across a browser tab switch (#1856)
  AppLifecycleState _lifecycleState = AppLifecycleState.resumed;

  String get _displayName => fileNameWithoutExtension(_drafts.path, '.qdoc');

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _controller = QuillController.basic();
    _prepareController(_controller);
    _openSession();
    AppSettings.instance.documentDarkPage.addListener(_onPrefsChanged);
    AppSettings.instance.documentAutoSave.addListener(_onPrefsChanged);
    _loadDocument();
  }

  /// The router and a browser's Back can hand this page another document. A
  /// rename made here has already moved [_drafts], and keeps the editor as is.
  @override
  void didUpdateWidget(DocumentEditorPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.filePath == oldWidget.filePath &&
        widget.deviceSerial == oldWidget.deviceSerial) {
      return;
    }
    if (toRootDir(widget.filePath) == _drafts.path &&
        serialOrNull(widget.deviceSerial) == _drafts.serial) {
      return;
    }
    _closeSession();
    _isReadOnly = !widget.startInEditMode;
    _openSession();
    _loadDocument();
  }

  void _openSession() {
    _saves = DocumentSaveController(
      encode: _encodeDocument,
      save: _upload,
      fetch: _download,
      autoSave: AppSettings.instance.documentAutoSave,
    )..addListener(_onSavesChanged);
    _drafts = DocumentDraftController(
      path: widget.filePath,
      serial: widget.deviceSerial,
      saves: _saves,
    );
  }

  void _closeSession() {
    _drafts.dispose();
    _saves.dispose();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    AppSettings.instance.documentDarkPage.removeListener(_onPrefsChanged);
    AppSettings.instance.documentAutoSave.removeListener(_onPrefsChanged);
    _closeSession();
    _hintTimer?.cancel();
    _wordCountTimer?.cancel();
    _docChanges?.cancel();
    _wordCount.dispose();
    _controller.dispose();
    _editorFocus.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  /// Closes a doc that has no history behind it, landing on the page it was
  /// opened from (#2403). A doc reached by a link has none, and lands in the
  /// folder that holds it rather than the home folder (#1749).
  Future<void> _leave() async {
    if (!await _mayLeave() || !mounted) return;
    leaveFilePage(context, _drafts.path, serial: widget.deviceSerial);
  }

  void _onPrefsChanged() => setState(() {});

  void _onSavesChanged() {
    setState(() {});
    _askAboutConflict();
  }

  Future<void> _setAutoSaveEnabled(bool value) =>
      SettingsService.logFailure(SettingsService.setMyDocumentAutoSave(value));

  // Read-only / edit toggle (#939).

  void _enterEditMode() {
    _controller.readOnly = false;
    setState(() => _isReadOnly = false);
    // Focus now, while the click or tap that asked for editing is still being
    // handled. Deferred to a later frame, as [_focusEditor] does, it came too
    // late on web: with the semantics tree on, a tap on the read-only page
    // reaches the app as a semantics tap, so only this request focuses the
    // editor, and the browser never attached its text field to it. Flutter
    // drew a caret, and typing did nothing until a second click (#4380).
    _editorFocus.requestFocus();
  }

  Future<void> _exitEditMode() async {
    if (_isSettling) return;
    _controller.readOnly = true;
    setState(() => _isReadOnly = true);
    _editorFocus.unfocus();
    if (_saves.hasUnsavedEdits) await _saves.saveNow();
  }

  /// Tapping the page starts editing, the way any text editor behaves.
  ///
  /// This used to only glow the Edit button for 1.5s (#940), which made a tap
  /// on the body — the "Start writing…" placeholder above all — a dead click
  /// that pointed at a button somewhere else in the app bar (#1853). The glow
  /// stays, but now it confirms the switch that just happened and shows where
  /// the Done toggle lives.
  void _onEditorTapped() {
    if (!_isReadOnly) return;
    _enterEditMode();
    _hintTimer?.cancel();
    setState(() => _hintEditButton = true);
    _hintTimer = Timer(const Duration(milliseconds: 1500), () {
      if (mounted) setState(() => _hintEditButton = false);
    });
  }

  // Focus restoration across a tab switch (#1856).

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final previous = _lifecycleState;
    _lifecycleState = state;
    if (state != AppLifecycleState.resumed) _drafts.flush();
    if (shouldRefocusEditorOnResume(
      previous: previous,
      current: state,
      isWeb: kIsWeb,
      isEditing: !_isReadOnly,
      findBarOpen: _showFindBar,
    )) {
      _focusEditor();
    }
  }

  void _prepareController(QuillController controller) => controller
    ..readOnly = _isReadOnly
    ..onReplaceText = documentTypedShortcuts(controller);

  /// Loads the document at [DocumentDraftController.path] and offers the edits
  /// this device kept for it. Gives up when another document was opened in the
  /// meantime.
  Future<void> _loadDocument() async {
    final session = _drafts;
    bool gone() => !mounted || !identical(session, _drafts);
    setState(() {
      _loading = true;
      _error = null;
    });

    try {
      final bytes = await _download();
      if (gone()) return;
      _show(documentFromBytes(bytes));
      _saves.opened(bytes);
      final draft = await session.pending(bytes);
      if (gone()) return;
      setState(() => _loading = false);
      if (draft != null) await _offerDraft(draft);
      if (gone()) return;
      if (!_isReadOnly) _focusEditor();
    } catch (e) {
      if (gone()) return;
      setState(() {
        _loading = false;
        _error = e;
      });
    }
  }

  Future<Uint8List> _download() async =>
      await FilesService.downloadFileBytes(
        _drafts.path,
        serial: _drafts.serial,
      ) ??
      Uint8List(0);

  /// Puts [document] in the editor and follows its edits.
  void _show(Document document) {
    final controller = QuillController(
      document: document,
      selection: const TextSelection.collapsed(offset: 0),
    );
    _prepareController(controller);
    setState(() => _controller = controller);
    _wordCount.value = _countWords(document.toPlainText());
    _listenForEdits();
  }

  /// Asks whether to bring [draft] back. Restored edits are unsaved ones, so
  /// the document opens for editing and saves them as any others.
  Future<void> _offerDraft(DocumentDraft draft) async {
    final session = _drafts;
    final restore = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) =>
          DocumentDraftDialog(name: _displayName, writtenAt: draft.writtenAt),
    );
    if (restore == null || !mounted || !identical(session, _drafts)) return;
    if (!restore) return session.discard();
    try {
      final document = documentFromBytes(draft.bytes);
      _isReadOnly = false;
      _show(document);
      session.restored(draft);
    } catch (e) {
      showMessage(context, Errors.message(e, 'restore the unsaved edits'));
    }
  }

  void _focusEditor() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      FocusScope.of(context).unfocus();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _editorFocus.requestFocus();
      });
    });
  }

  int _countWords(String text) {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return 0;
    return trimmed.split(RegExp(r'\s+')).length;
  }

  /// Subscribes to document edits only.
  ///
  /// [QuillController] notifies on every change it knows about, caret and
  /// selection moves included, so listening to the controller re-ran the word
  /// count on every arrow key (#1816). The document's own stream carries edits
  /// and nothing else.
  void _listenForEdits() {
    _docChanges?.cancel();
    _docChanges = _controller.document.changes.listen(
      (_) => _onDocumentChanged(),
    );
  }

  void _onDocumentChanged() {
    if (!mounted) return;
    // Do not mark dirty or schedule auto-save in read-only mode
    if (_isReadOnly) return;
    _saves.markEdited();
    _drafts.edited();
    _wordCountTimer?.cancel();
    _wordCountTimer = Timer(_wordCountDelay, _recountWords);
  }

  void _recountWords() {
    if (!mounted) return;
    _wordCount.value = _countWords(_controller.document.toPlainText());
  }

  Future<void> _saveDocument() async {
    if (_isSettling) return;
    final failure = await _saves.saveNow();
    if (!mounted) return;
    if (failure != null) {
      _showSaveProblem(failure);
    } else if (!_saves.hasUnsavedEdits) {
      showMessage(context, 'Saved');
    }
  }

  /// Says why a save the user asked for failed. A conflict has its own dialog.
  void _showSaveProblem(DocumentSaveFailure failure) {
    if (!failure.isConflict) showMessage(context, failure.message);
  }

  /// Whether a choice about a conflict is being carried out: the page shows
  /// the loader, and the edits it holds are on their way.
  bool get _isSettling => _loading && _saves.hasUnsavedEdits;

  /// Asks what to do about a save that would have replaced a newer copy, once
  /// for each save that finds one. The leave prompt goes first.
  Future<void> _askAboutConflict() async {
    final failure = _saves.failure;
    if (failure == null ||
        !failure.isConflict ||
        identical(failure, _askedAbout) ||
        _saves.isLeaving) {
      return;
    }
    _askedAbout = failure;
    final session = _drafts;
    final missing = failure.kind == DocumentSaveFailureKind.missing;
    final choice = await showDialog<DocumentConflictChoice>(
      context: context,
      builder: (_) =>
          DocumentConflictDialog(name: _displayName, missing: missing),
    );
    if (!mounted || !identical(session, _drafts)) return;
    switch (choice) {
      case DocumentConflictChoice.keepMine:
        await _keepMine(
          missing ? '$_displayName.qdoc' : '$_displayName (my copy).qdoc',
        );
      case DocumentConflictChoice.useNewer:
        await _useNewer();
      case null:
    }
  }

  /// Saves the edits as a new file called [name], or the first free name after
  /// it, beside where the document is or was, and goes on there.
  Future<void> _keepMine(String name) async {
    final session = _drafts;
    final folder = parentPath(session.path);
    var landed = '';
    setState(() => _loading = true);
    final error = await _saves.saveElsewhere((bytes) async {
      final paths = await FilesService.uploadBytes(
        folder,
        name,
        bytes,
        serial: session.serial,
        keepBoth: true,
      );
      landed = paths.first;
    });
    if (!mounted || !identical(session, _drafts)) return;
    setState(() => _loading = false);
    if (error != null) {
      showMessage(context, Errors.message(error, 'save your version'));
      return;
    }
    session.savedAs(landed);
    final pane = EmbeddedFilePaneScope.maybeOfUnwatched(context);
    if (pane == null) {
      _goTo(session.path);
    } else {
      pane.onSelectFilePath?.call(session.path, widget.deviceSerial);
    }
  }

  /// Replaces the edits with the copy on the Quark. They and their draft go
  /// only once it has been read. When it is gone by now, saving again finds
  /// that out and asks about it.
  Future<void> _useNewer() async {
    final session = _drafts;
    setState(() => _loading = true);
    try {
      final bytes = await _download();
      if (!mounted || !identical(session, _drafts)) return;
      _show(documentFromBytes(bytes));
      _saves.adopt(bytes);
    } catch (e) {
      if (!mounted || !identical(session, _drafts)) return;
      if (e is ApiException && e.statusCode == 404 && e is! DriveNotConnected) {
        unawaited(_saves.saveNow());
      } else {
        showMessage(context, Errors.message(e, 'load the newer version'));
      }
    }
    setState(() => _loading = false);
  }

  /// Follows the document to [path] in the URL. The editor stays as it is.
  void _goTo(String path) => replaceFilePage(
    GoRouter.of(context),
    AppRoutes.docFile(
      path,
      serial: widget.deviceSerial.isEmpty ? null : widget.deviceSerial,
      from: AppRoutes.editorOrigin(context),
    ),
  );

  Uint8List _encodeDocument() {
    final ops = _controller.document.toDelta().toJson();
    return utf8.encode(jsonEncode({'ops': ops}));
  }

  Future<void> _upload(Uint8List bytes, String baseSha256) =>
      FilesService.uploadBytes(
        parentPath(_drafts.path),
        '$_displayName.qdoc',
        bytes,
        serial: _drafts.serial,
        overwrite: true,
        baseSha256: baseSha256,
      );

  /// Renames the document file from the title.
  ///
  /// A document with unsaved edits is saved first, and a failed save stops
  /// here instead of renaming. Cancelling the dialog leaves the document where
  /// it is.
  Future<void> _renameDocument() async {
    if (_renaming) return;
    _renaming = true;
    try {
      if (!await _storeEdits() || !mounted) return;

      final List<FileNode> siblings;
      try {
        final serial = _drafts.serial;
        siblings = await FilesService.getFiles(
          parentPath(_drafts.path),
          serials: serial == null ? null : [serial],
        );
      } catch (e) {
        if (!mounted) return;
        showMessage(context, Errors.message(e, 'rename the document'));
        return;
      }
      if (!mounted) return;

      final apiPath = _drafts.path;
      final renamed = await renameDocOrSheet(
        context,
        FileNode(
          name: apiPath.split('/').last,
          size: 0,
          isDir: false,
          deviceName: '',
          devicePath: '',
          deviceSerial: widget.deviceSerial,
          dirPath: apiPath,
        ),
        siblings: siblings,
      );
      if (renamed == null || !mounted) return;
      _saves.cancelAutoSave();
      _goTo(renamed);
    } finally {
      _renaming = false;
    }
  }

  /// Downloads the document as it is on screen, as Word or what was picked
  /// last (#5874). A PDF is built here from [_controller.document] without
  /// touching the Quark (#6036); the formats the Quark writes save unsaved
  /// edits first and still offer **Change** when the Quark cannot be reached.
  Future<void> _downloadToDevice() async {
    if (_exporting) return;
    setState(() => _exporting = true);
    try {
      await downloadCopy(
        context,
        path: _drafts.path,
        serial: _drafts.serial,
        document: () => mounted ? _controller.document : null,
        beforeSaving: () => _storeEdits(rethrowNonConflict: true),
      );
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  /// **Other formats…** (#6095): [_downloadToDevice] in a format picked first.
  Future<void> _downloadInOtherFormat() async {
    if (await pickDownloadFormat(context, _drafts.path) == null) return;
    await _downloadToDevice();
  }

  /// Saves unsaved edits, for an action that reads the stored file. False when
  /// they could not be, which it reports unless [rethrowNonConflict] hands a
  /// non-conflict failure to [downloadCopy] so **Change** stays on offer
  /// (#6036).
  Future<bool> _storeEdits({bool rethrowNonConflict = false}) async {
    if (!mounted) return true;
    if (!_saves.hasUnsavedEdits) return true;
    final failure = await _saves.saveNow();
    if (!mounted) return false;
    if (failure != null) {
      if (rethrowNonConflict && !failure.isConflict) {
        throw MessageException(failure.message);
      }
      _showSaveProblem(failure);
      return false;
    }
    return !_saves.hasUnsavedEdits;
  }

  Future<void> _share() => shareOpenFile(
    context,
    path: _drafts.path,
    deviceSerial: _drafts.serial ?? '',
    beforeSharing: _storeEdits,
  );

  Future<void> _printDocument() async {
    if (_exporting) return;
    setState(() => _exporting = true);
    try {
      final document = _controller.document;
      final showsAll = await pdfShowsAllOf(document);
      final bytes = await documentPdf(document);
      if (!mounted) return;
      if (bytes == null) {
        showMessage(context, Errors.couldNot('print the document'));
        return;
      }
      if (!showsAll) {
        showMessage(
          context,
          'Some characters won’t print. Download it as Word to print them.',
        );
      }
      await Printing.layoutPdf(onLayout: (_) => bytes);
    } catch (e) {
      if (!mounted) return;
      showMessage(context, Errors.message(e, 'print the document'));
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  /// The short state a phone's title shows under the name.
  String get _statusWord =>
      _isReadOnly && _saves.status == DocumentSaveStatus.saved
      ? 'Read-only'
      : _saves.status.label;

  /// Whether to offer Save: while editing, and after Done when the save it
  /// made did not land.
  bool get _offersSave => !_isReadOnly || _saves.status.isProblem;

  @override
  Widget build(BuildContext context) {
    final dirty = _saves.hasUnsavedEdits;
    final embedded = EmbeddedFilePaneScope.maybeOf(context) != null;
    final compact = !embedded && QuarkAppBar.isCompact(context);
    final body = DocumentEditorBody(
      loading: _loading,
      error: _error,
      onRetry: _loadDocument,
      controller: _controller,
      editorFocus: _editorFocus,
      scrollController: _scrollController,
      isReadOnly: _isReadOnly,
      showFindBar: _showFindBar,
      onToggleFindBar: _toggleFindBar,
      onPickBackgroundColor: _pickBackgroundColor,
      darkPage: _editorDarkPage,
      onToggleDarkPage: _toggleDarkPage,
      onEditorTap: _onEditorTapped,
      onEditorKey: _handleEditorKey,
      onDone: _exitEditMode,
      wordCount: _wordCount,
      saveStatus: _saves.status,
      saveProblem: _saves.failure?.message,
    );

    final shortcuts = CallbackShortcuts(
      bindings: {
        // Ctrl+F / Cmd+F — toggle find bar (#1046). Only fires when focus is
        // outside the editor; the editor handles it in _handleEditorKey.
        const SingleActivator(LogicalKeyboardKey.keyF, control: true):
            _toggleFindBar,
        const SingleActivator(LogicalKeyboardKey.keyF, meta: true):
            _toggleFindBar,
        const SingleActivator(LogicalKeyboardKey.escape): () {
          if (_showFindBar) setState(() => _showFindBar = false);
        },
      },
      child: Focus(
        // Take focus on open so Ctrl+F reaches CallbackShortcuts before the
        // user has clicked into the editor (which never autofocuses). In
        // embedded split view, avoid stealing focus from the file tree.
        autofocus: !embedded,
        child: embedded
            ? Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  EmbeddedFileViewerHeader(
                    title: dirty ? '$_displayName •' : _displayName,
                    fileNameForIcon: widget.filePath.split('/').last,
                    actions: _desktopActions(context, compact: false),
                  ),
                  Expanded(child: body),
                ],
              )
            : Scaffold(
                appBar: ChromeAppBar(
                  leading: BackButton(onPressed: _leave),
                  // Screen readers announce a save that did not land.
                  title: Semantics(
                    container: true,
                    liveRegion: compact && _saves.status.isProblem,
                    child: QuarkBarTitle(
                      key: const ValueKey('doc_rename_title'),
                      // A phone has no status strip, so its title carries the
                      // mode and save state instead of a trailing dot (#4228).
                      title: dirty && !compact
                          ? '$_displayName •'
                          : _displayName,
                      status: compact ? _statusWord : null,
                      tooltip: 'Rename',
                      onTap: _loading || _error != null
                          ? null
                          : _renameDocument,
                    ),
                  ),
                  actions: _buildAppBarActions(context, compact),
                ),
                body: body,
              ),
      ),
    );

    if (embedded) return shortcuts;
    return LeavePopScope(
      onLeave: _leave,
      dirty: dirty,
      mayLeave: _mayLeave,
      child: shortcuts,
    );
  }

  List<Widget> _desktopActions(BuildContext context, {required bool compact}) {
    final tokens = QuarkTokens.of(context);
    final saving = _saves.status == DocumentSaveStatus.saving;
    final find = QuarkBarIconButton(
      key: const ValueKey('document_editor_find'),
      icon: _showFindBar ? QuarkIcons.close : QuarkIcons.search,
      tooltip: _showFindBar ? 'Close find bar' : 'Find in document (Ctrl+F)',
      onPressed: _toggleFindBar,
    );
    final more = QuarkBarIconButton(
      key: const ValueKey('document_editor_more'),
      icon: QuarkIcons.more_vert,
      tooltip: 'More options',
      isBusy: _exporting,
      onPressed: () => _showOverflowMenu(context, compact),
    );
    return [
      find,
      if (!_isReadOnly)
        QuarkBarIconButton(
          key: const ValueKey('document_editor_autosave'),
          icon: _autoSaveEnabled
              ? QuarkIcons.cloud_sync_outlined
              : QuarkIcons.cloud_off_outlined,
          tooltip: _autoSaveEnabled ? 'Auto-save on' : 'Auto-save off',
          onPressed: () => _setAutoSaveEnabled(!_autoSaveEnabled),
        ),
      ShareFileButton(
        path: _drafts.path,
        deviceSerial: _drafts.serial ?? '',
        beforeSharing: _storeEdits,
      ),
      more,
      if (_offersSave)
        QuarkBarChip(
          key: const ValueKey('document_editor_save'),
          icon: QuarkIcons.save,
          label: saving ? 'Saving...' : 'Save',
          onPressed: _saves.hasUnsavedEdits && !saving && !_loading
              ? _saveDocument
              : null,
        ),
      // Edit / Done toggle button (#939) with glow hint (#940)
      AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        decoration: _hintEditButton
            ? BoxDecoration(
                borderRadius: BorderRadius.circular(tokens.radiusLg),
                boxShadow: [
                  BoxShadow(
                    color: tokens.primary.withValues(alpha: 0.6),
                    blurRadius: 12,
                    spreadRadius: 2,
                  ),
                ],
              )
            : null,
        child: _isReadOnly
            ? QuarkBarChip(
                key: const ValueKey('document_editor_edit'),
                icon: QuarkIcons.edit_outlined,
                label: 'Edit',
                onPressed: _enterEditMode,
              )
            : QuarkBarChip(
                key: const ValueKey('document_editor_done'),
                icon: QuarkIcons.check,
                label: 'Done',
                onPressed: _exitEditMode,
              ),
      ),
    ];
  }

  /// The bar's actions. A phone gets Find and More and nothing else (#4150):
  /// tapping the text starts editing, the format bar's Done ends it, and
  /// More holds the rest (#4228).
  List<Widget> _buildAppBarActions(BuildContext context, bool compact) {
    final tokens = QuarkTokens.of(context);
    if (compact) {
      return [
        QuarkBarIconButton(
          key: const ValueKey('document_editor_find'),
          icon: _showFindBar ? QuarkIcons.close : QuarkIcons.search,
          tooltip: _showFindBar
              ? 'Close find bar'
              : 'Find in document (Ctrl+F)',
          onPressed: _toggleFindBar,
        ),
        QuarkBarIconButton(
          key: const ValueKey('document_editor_more'),
          icon: QuarkIcons.more_vert,
          tooltip: 'More options',
          isBusy: _exporting,
          onPressed: () => _showOverflowMenu(context, compact),
        ),
      ];
    }
    return [
      Row(
        mainAxisSize: MainAxisSize.min,
        spacing: tokens.spacingSm,
        children: _desktopActions(context, compact: false),
      ),
    ];
  }

  void _showOverflowMenu(BuildContext context, bool compact) {
    showQuarkSheet<void>(
      context,
      title: compact ? 'More' : 'Download or print',
      builder: (_) => DocumentMoreSheet(
        showDocumentDetails: compact,
        onSave: _offersSave ? _saveDocument : null,
        autoSave: AppSettings.instance.documentAutoSave,
        onAutoSaveChanged: _setAutoSaveEnabled,
        darkPage: AppSettings.instance.documentDarkPage,
        onToggleDarkPage: _toggleDarkPage,
        wordCount: _wordCount,
        onShare: compact ? _share : null,
        onDownload: _downloadToDevice,
        downloadLabel: downloadLabelFor(_drafts.path),
        onOtherFormats: _downloadInOtherFormat,
        onPrint: _printDocument,
      ),
    );
  }

  void _toggleFindBar() => setState(() => _showFindBar = !_showFindBar);

  Future<void> _toggleDarkPage() => SettingsService.logFailure(
    SettingsService.setMyDocumentDarkPage(!_editorDarkPage),
  );

  KeyEventResult? _handleEditorKey(KeyEvent event, Node? node) =>
      quillFindKeyInterceptor(event, _toggleFindBar);

  Future<void> _pickBackgroundColor(
    QuillController controller,
    bool isBackground,
  ) async {
    if (!mounted) return;
    // Save selection before the dialog steals focus (web loses it otherwise).
    final saved = controller.selection;

    final picked = await showDialog<Color?>(
      context: context,
      builder: (_) => const HighlightPickerDialog(),
    );

    if (!mounted) return;
    if (picked == null) return; // cancelled

    // Restore selection in case web dropped it while the dialog was open.
    if (saved.isValid) {
      controller.updateSelection(saved, ChangeSource.local);
    }

    // Always clear first so we never visually stack two background colors.
    controller.formatSelection(const BackgroundAttribute(null));
    if (picked != Colors.transparent) {
      controller.formatSelection(BackgroundAttribute(_colorToHex(picked)));
    }
  }

  /// Asks before leaving unsaved edits, with auto-save held while the
  /// prompt is open (#4110). Leaving them drops their draft too.
  Future<bool> _mayLeave() async {
    final leave = await _saves.confirmLeave(() => confirmLeaveUnsaved(context));
    if (!mounted) return leave;
    if (!leave) {
      unawaited(_askAboutConflict());
    } else if (_saves.hasUnsavedEdits) {
      _drafts.discard();
    }
    return leave;
  }
}

// Produces "#AARRGGBB" matching flutter_quill's BackgroundAttribute storage format.
String _colorToHex(Color color) {
  int ch(double v) => (v * 255).round() & 0xFF;
  return '#'
          '${ch(color.a).toRadixString(16).padLeft(2, '0')}'
          '${ch(color.r).toRadixString(16).padLeft(2, '0')}'
          '${ch(color.g).toRadixString(16).padLeft(2, '0')}'
          '${ch(color.b).toRadixString(16).padLeft(2, '0')}'
      .toUpperCase();
}
