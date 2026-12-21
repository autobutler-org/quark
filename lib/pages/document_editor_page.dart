import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/utils/file_browser_dialog_utils.dart';
import 'package:quark/widgets/layout/chrome_app_bar.dart';
import 'package:flutter/services.dart';
import 'package:flutter_quill/flutter_quill.dart';
import 'package:flutter_quill_to_pdf/flutter_quill_to_pdf.dart';
import 'package:go_router/go_router.dart';
import 'package:printing/printing.dart';
import 'package:quark/models/file_node.dart';
import 'package:quark/router.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/utils/auto_save_scheduler.dart';
import 'package:quark/utils/document_markdown_shortcuts.dart';
import 'package:quark/utils/editor_focus_restore.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/file_browser_path_utils.dart';
import 'package:quark/utils/files_route_path_utils.dart';
import 'package:quark/utils/rename_doc_sheet.dart';
import 'package:quark/widgets/document_editor/document_editor_body.dart';
import 'package:quark/widgets/document_editor/document_more_sheet.dart';
import 'package:quark/widgets/document_editor/highlight_picker_dialog.dart';
import 'package:quark/widgets/layout/embedded_file_pane_scope.dart';
import 'package:quark/widgets/layout/embedded_file_viewer_header.dart';
import 'package:quark/widgets/layout/leave_pop_scope.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/settings_service.dart';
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
  bool _saving = false;
  bool _dirty = false;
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
  static const _autoSaveDelay = Duration(seconds: 2);
  late final AutoSaveScheduler _autoSave = AutoSaveScheduler(
    delay: _autoSaveDelay,
    onFire: _autoSaveSilently,
  );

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

  String get _displayName => _nameFromPath(widget.filePath);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _controller = QuillController.basic();
    _prepareController(_controller);
    AppSettings.instance.documentDarkPage.addListener(_onPrefsChanged);
    AppSettings.instance.documentAutoSave.addListener(_onPrefsChanged);
    _loadDocument();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    AppSettings.instance.documentDarkPage.removeListener(_onPrefsChanged);
    AppSettings.instance.documentAutoSave.removeListener(_onPrefsChanged);
    _autoSave.dispose();
    _hintTimer?.cancel();
    _wordCountTimer?.cancel();
    _docChanges?.cancel();
    _wordCount.dispose();
    _controller.dispose();
    _editorFocus.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  String _nameFromPath(String path) => fileNameWithoutExtension(path, '.qdoc');

  /// The editor's own way out when nothing was pushed underneath it.
  ///
  /// [AppBar] implies a back button only when the navigator can pop. The
  /// docs list, a search hit and the file browser all open a doc at its own
  /// URL (#2078), so nothing is underneath it and this is the button every
  /// entry point gets.
  Widget? _backButton() =>
      Navigator.of(context).canPop() ? null : BackButton(onPressed: _leave);

  /// Closes a doc that has no history behind it, landing on the page it was
  /// opened from (#2403). A doc reached by a link has none, and lands in the
  /// folder that holds it rather than the home folder (#1749).
  Future<void> _leave() async {
    if (!await _mayLeave() || !mounted) return;
    context.go(
      AppRoutes.leaveFile(
        context,
        widget.filePath,
        serial: widget.deviceSerial,
      ),
    );
  }

  void _onPrefsChanged() {
    if (!_autoSaveEnabled) {
      _autoSave.cancel();
    }
    setState(() {});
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
    _controller.readOnly = true;
    setState(() => _isReadOnly = true);
    _editorFocus.unfocus();
    if (_dirty) {
      _autoSave.cancel();
      await _autoSaveSilently();
    }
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

  Future<void> _loadDocument() async {
    setState(() {
      _loading = true;
      _error = null;
    });

    try {
      final bytes = await FilesService.downloadFileBytes(
        widget.filePath,
        serial: serialOrNull(widget.deviceSerial),
      );

      if (!mounted) return;

      if (bytes == null || bytes.isEmpty) {
        setState(() {
          _loading = false;
          _dirty = false;
        });
        _listenForEdits();
        if (!_isReadOnly) _focusEditor();
        return;
      }

      final jsonString = utf8.decode(bytes);
      final jsonData = jsonDecode(jsonString) as Map<String, dynamic>?;

      Document doc;
      if (jsonData != null && jsonData['ops'] is List) {
        doc = Document.fromJson(jsonData['ops'] as List);
      } else {
        doc = Document();
      }

      if (!mounted) return;
      final controller = QuillController(
        document: doc,
        selection: const TextSelection.collapsed(offset: 0),
      );
      _prepareController(controller);
      setState(() {
        _controller = controller;
        _loading = false;
        _dirty = false;
      });
      _wordCount.value = _countWords(doc.toPlainText());
      _listenForEdits();
      if (!_isReadOnly) _focusEditor();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e;
      });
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
    if (!_dirty) setState(() => _dirty = true);
    _wordCountTimer?.cancel();
    _wordCountTimer = Timer(_wordCountDelay, _recountWords);
    if (_autoSaveEnabled) {
      _autoSave.schedule();
    }
  }

  void _recountWords() {
    if (!mounted) return;
    _wordCount.value = _countWords(_controller.document.toPlainText());
  }

  Future<void> _autoSaveSilently() async {
    if (!_dirty || _saving || !mounted) return;
    try {
      await _doSave();
    } catch (e) {
      if (!mounted) return;
      showMessage(
        context,
        Errors.message(e, 'auto-save'),
        duration: const Duration(seconds: 3),
      );
    }
  }

  Future<void> _saveDocument() async {
    _autoSave.cancel();
    try {
      await _doSave();
      if (!mounted) return;
      showMessage(context, 'Saved');
    } catch (e) {
      if (!mounted) return;
      showMessage(context, Errors.message(e, 'save the document'));
    }
  }

  /// Saves, tracked so a leave prompt waits for it to land (#4110).
  Future<void> _doSave() => _autoSave.track(_save());

  Future<void> _save() async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      final ops = _controller.document.toDelta().toJson();
      final bytes = utf8.encode(jsonEncode({'ops': ops}));
      final fileName = '$_displayName.qdoc';
      final parentDir = parentPath(widget.filePath);
      final serial = serialOrNull(widget.deviceSerial);
      await FilesService.uploadBytes(
        parentDir,
        fileName,
        bytes,
        serial: serial,
        overwrite: true,
      );
      if (!mounted) return;
      setState(() {
        _saving = false;
        _dirty = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      rethrow;
    }
  }

  /// Renames the document file from the title.
  ///
  /// A dirty document is saved first, and a failed save stops here instead of
  /// renaming. Cancelling the dialog leaves the document where it is.
  Future<void> _renameDocument() async {
    if (_renaming) return;
    _renaming = true;
    try {
      if (_dirty) {
        _autoSave.cancel();
        try {
          await _doSave();
        } catch (e) {
          if (!mounted) return;
          showMessage(context, Errors.message(e, 'save the document'));
          return;
        }
        if (!mounted || _dirty) return;
      }

      final List<FileNode> siblings;
      try {
        final serial = serialOrNull(widget.deviceSerial);
        siblings = await FilesService.getFiles(
          parentPath(widget.filePath),
          serials: serial == null ? null : [serial],
        );
      } catch (e) {
        if (!mounted) return;
        showMessage(context, Errors.message(e, 'rename the document'));
        return;
      }
      if (!mounted) return;

      final apiPath = widget.filePath.trim().replaceAll(RegExp(r'^/+|/+$'), '');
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
      _autoSave.cancel();
      context.go(
        AppRoutes.docFile(
          renamed,
          serial: widget.deviceSerial.isEmpty ? null : widget.deviceSerial,
          from: AppRoutes.editorOrigin(context),
        ),
      );
    } finally {
      _renaming = false;
    }
  }

  Future<Uint8List?> _buildPdfBytes() async {
    final converter = PDFConverter(
      document: _controller.document.toDelta(),
      pageFormat: PDFPageFormat.a4,
      fallbacks: const [],
      // ignore: experimental_member_use
      isWeb: kIsWeb,
    );
    final doc = await converter.createDocument();
    return doc?.save();
  }

  Future<void> _exportPdf() async {
    if (_exporting) return;
    setState(() => _exporting = true);
    try {
      final bytes = await _buildPdfBytes();
      if (!mounted) return;
      if (bytes == null) {
        showMessage(context, Errors.couldNot('export the document'));
        return;
      }
      await Printing.sharePdf(bytes: bytes, filename: '$_displayName.pdf');
    } catch (e) {
      if (!mounted) return;
      showMessage(context, Errors.message(e, 'export the document'));
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  Future<void> _printDocument() async {
    if (_exporting) return;
    setState(() => _exporting = true);
    try {
      final bytes = await _buildPdfBytes();
      if (!mounted) return;
      if (bytes == null) {
        showMessage(context, Errors.couldNot('print the document'));
        return;
      }
      await Printing.layoutPdf(onLayout: (_) => bytes);
    } catch (e) {
      if (!mounted) return;
      showMessage(context, Errors.message(e, 'print the document'));
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  /// The one-word state a phone's title shows under the name.
  String get _statusWord {
    if (_isReadOnly) return 'Read-only';
    if (_saving) return 'Saving';
    return _dirty ? 'Unsaved' : 'Saved';
  }

  @override
  Widget build(BuildContext context) {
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
      dirty: _dirty,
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
                    title: _dirty ? '$_displayName •' : _displayName,
                    fileNameForIcon: widget.filePath.split('/').last,
                    actions: _desktopActions(context, compact: false),
                  ),
                  Expanded(child: body),
                ],
              )
            : Scaffold(
                appBar: ChromeAppBar(
                  leading: _backButton(),
                  title: QuarkBarTitle(
                    key: const ValueKey('doc_rename_title'),
                    // A phone has no status strip, so its title carries the
                    // mode and save state instead of a trailing dot (#4228).
                    title: _dirty && !compact
                        ? '$_displayName •'
                        : _displayName,
                    status: compact ? _statusWord : null,
                    tooltip: 'Rename',
                    onTap: _loading || _error != null ? null : _renameDocument,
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
      dirty: _dirty,
      mayLeave: _mayLeave,
      child: shortcuts,
    );
  }

  List<Widget> _desktopActions(BuildContext context, {required bool compact}) {
    final tokens = QuarkTokens.of(context);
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
      more,
      if (!_isReadOnly)
        QuarkBarChip(
          key: const ValueKey('document_editor_save'),
          icon: QuarkIcons.save,
          label: _saving ? 'Saving...' : 'Save',
          onPressed: _dirty && !_saving ? _saveDocument : null,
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
      title: compact ? 'More' : 'Export or print',
      builder: (_) => DocumentMoreSheet(
        showDocumentDetails: compact,
        onSave: _isReadOnly ? null : _saveDocument,
        autoSave: AppSettings.instance.documentAutoSave,
        onAutoSaveChanged: _setAutoSaveEnabled,
        darkPage: AppSettings.instance.documentDarkPage,
        onToggleDarkPage: _toggleDarkPage,
        wordCount: _wordCount,
        onExportPdf: _exportPdf,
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
  /// prompt is open (#4110).
  Future<bool> _mayLeave() => _autoSave.confirmLeave(
    isDirty: () => _dirty,
    ask: () => confirmLeaveUnsaved(context),
    resume: _autoSaveEnabled,
  );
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
