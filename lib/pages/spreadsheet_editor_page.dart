import 'dart:async';
import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:quark/utils/file_browser_dialog_utils.dart';
import 'package:quark/widgets/layout/chrome_app_bar.dart';
import 'package:go_router/go_router.dart';
import 'package:quark/models/file_node.dart';
import 'package:quark/models/qsheet_tab.dart';
import 'package:quark/router.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/utils/auto_save_scheduler.dart';
import 'package:quark/utils/connection_error.dart';
import 'package:quark/utils/copy_download.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/file_browser_path_utils.dart';
import 'package:quark/utils/file_page_navigation.dart';
import 'package:quark/utils/files_route_path_utils.dart';
import 'package:quark/utils/rename_doc_sheet.dart';
import 'package:quark/utils/sheet_tab_names.dart';
import 'package:quark/widgets/layout/embedded_file_pane_scope.dart';
import 'package:quark/widgets/layout/embedded_file_viewer_header.dart';
import 'package:quark/widgets/layout/leave_pop_scope.dart';
import 'package:quark/widgets/sharing/share_file_button.dart';
import 'package:quark/widgets/spreadsheet_editor/sheet_tab_view.dart';
import 'package:quark/widgets/spreadsheet_editor/spreadsheet_more_menu.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:quark/services/app_settings.dart';

/// The editor for one spreadsheet: a tab per sheet, which can be added, renamed or deleted, all saved back to the
/// Quark. Once the sheet has loaded, the title renames the file itself, and the control bar downloads every tab as
/// one Excel workbook.
///
/// On a phone (#4229) the title carries the sheet and its save state under the name, the bar holds Undo and a More
/// menu (Redo, Save, Download), and the grid edits in its formula bar.
class SpreadsheetEditorPage extends StatefulWidget {
  final String filePath;
  final String deviceSerial;

  const SpreadsheetEditorPage({
    required this.filePath,
    this.deviceSerial = '',
    super.key,
  });

  @override
  State<SpreadsheetEditorPage> createState() => _SpreadsheetEditorPageState();
}

class _SpreadsheetEditorPageState extends State<SpreadsheetEditorPage> {
  bool _loading = true;
  bool _saving = false;
  bool _dirty = false;
  bool _renaming = false;
  bool _exporting = false;

  /// The thrown object, not its message — the render decides whether it means
  /// "your Quark is unreachable" or "the request failed" (#1637).
  Object? _error;

  List<QsheetTab> _tabs = [];
  int _selected = 0;

  static const _autoSaveDelay = Duration(seconds: 2);
  late final AutoSaveScheduler _autoSave = AutoSaveScheduler(
    delay: _autoSaveDelay,
    onFire: _doSave,
  );

  String get _displayName =>
      fileNameWithoutExtension(widget.filePath, '.qsheet');

  /// Closes a sheet that has no history behind it, landing on the page it was
  /// opened from (#2403). A sheet reached by a link has none, and lands in the
  /// folder that holds it rather than the home folder (#1749). Unsaved edits
  /// are asked about first.
  Future<void> _leave() async {
    if (!await _mayLeave() || !mounted) return;
    leaveFilePage(context, widget.filePath, serial: widget.deviceSerial);
  }

  /// Asks before leaving unsaved edits, with auto-save held while the
  /// prompt is open (#4110).
  Future<bool> _mayLeave() => _autoSave.confirmLeave(
    isDirty: () => _dirty,
    ask: () => confirmLeaveUnsaved(context),
  );

  @override
  void initState() {
    super.initState();
    AppSettings.instance.downloadFormatRevision.addListener(_relabelDownload);
    _loadFile();
  }

  @override
  void dispose() {
    AppSettings.instance.downloadFormatRevision.removeListener(
      _relabelDownload,
    );
    _autoSave.dispose();
    for (final tab in _tabs) {
      tab.dispose();
    }
    super.dispose();
  }

  Future<void> _loadFile() async {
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

      final tabs = QsheetTab.decodeAll(bytes);

      for (final tab in tabs) {
        tab.controller.addListener(_onSheetChanged);
      }

      setState(() {
        _tabs = tabs;
        _selected = 0;
        _loading = false;
        _dirty = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e;
      });
    }
  }

  List<String> get _tabNames => [for (final tab in _tabs) tab.name];

  /// Puts [tab] at [index], selects it, and saves through the autosave.
  void _insertTab(int index, QsheetTab tab) {
    tab.controller.addListener(_onSheetChanged);
    setState(() {
      _tabs.insert(index, tab);
      _selected = index;
    });
    _onSheetChanged();
  }

  void _addTab() =>
      _insertTab(_tabs.length, QsheetTab.empty(nextSheetName(_tabNames)));

  /// A deep copy, made by round-tripping the tab through its saved form.
  void _duplicateTab(int index) {
    final json =
        jsonDecode(jsonEncode(_tabs[index].toJson())) as Map<String, dynamic>;
    json['name'] = copySheetName(_tabs[index].name, _tabNames);
    _insertTab(index + 1, QsheetTab.fromJson(json));
  }

  void _moveTab(int from, int to) {
    setState(() {
      _tabs.insert(to, _tabs.removeAt(from));
      _selected = to;
    });
    _onSheetChanged();
  }

  /// Opens the rename dialog. A refused name shows in the open dialog.
  Future<void> _renameTab(int index) async {
    final tab = _tabs[index];
    String? error;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) => QuarkNameDialog(
          title: 'Rename ${tab.name}',
          label: 'Sheet name',
          submitLabel: 'Rename',
          initialName: tab.name,
          error: error,
          onCancel: () => Navigator.of(dialogContext).pop(),
          onSubmit: (name) {
            final refusal = sheetNameError(name, _tabNames, index);
            if (refusal != null) {
              setDialogState(() => error = refusal);
              return;
            }
            Navigator.of(dialogContext).pop();
            if (name == tab.name) return;
            setState(() => tab.name = name);
            _onSheetChanged();
          },
        ),
      ),
    );
  }

  Future<void> _deleteTab(int index) async {
    final tab = _tabs[index];
    final confirmed = await confirmDestructive(
      context,
      title: 'Delete ${tab.name}?',
      body: 'Everything on this sheet is deleted with it.',
      keyPrefix: 'delete_sheet',
    );
    if (!confirmed || !mounted) return;
    setState(() {
      _tabs.removeAt(index);
      if (_selected > index || _selected == _tabs.length) _selected--;
    });
    // The grid showing it lets go of the controller on the next frame.
    WidgetsBinding.instance.addPostFrameCallback((_) => tab.dispose());
    _onSheetChanged();
  }

  void _onSheetChanged() {
    if (!_dirty && mounted) setState(() => _dirty = true);
    _autoSave.schedule();
  }

  /// Saves, tracked so a leave prompt waits for it to land (#4110).
  Future<void> _doSave() => _autoSave.track(_save());

  Future<void> _save() async {
    if (_saving || !mounted) return;
    setState(() => _saving = true);
    try {
      final jsonStr = jsonEncode({
        'tabs': _tabs.map((t) => t.toJson()).toList(),
      });
      final bytes = utf8.encode(jsonStr);
      final fileName = '$_displayName.qsheet';
      final parentDir = parentPath(widget.filePath);
      await FilesService.uploadBytes(
        parentDir,
        fileName,
        bytes,
        serial: serialOrNull(widget.deviceSerial),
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
      showMessage(context, Errors.message(e, 'save the sheet'));
    }
  }

  Future<void> _manualSave() async {
    _autoSave.cancel();
    try {
      await _doSave();
      if (!mounted) return;
      showMessage(context, 'Saved');
    } catch (e) {
      if (!mounted) return;
      showMessage(context, Errors.message(e, 'save the sheet'));
    }
  }

  /// Downloads every tab as one Excel workbook, or as what was picked last
  /// (#2696, #5875): a CSV holds the tab on screen (#6095).
  ///
  /// The Quark builds the copy from the file, so a dirty sheet is saved
  /// first.
  Future<void> _download() async {
    if (_exporting) return;
    _exporting = true;
    try {
      await downloadCopy(
        context,
        path: widget.filePath,
        serial: serialOrNull(widget.deviceSerial),
        beforeSaving: _storeEdits,
        openTab: () => (
          index: _selected,
          name: _tabs[_selected].name,
          count: _tabs.length,
        ),
      );
    } finally {
      _exporting = false;
    }
  }

  /// Shows a newly picked format in the Download label (#6095).
  void _relabelDownload() {
    if (mounted) setState(() {});
  }

  /// **Other formats…**: [_download] in a format picked first (#6095).
  Future<void> _downloadOtherFormat() async {
    if (await pickDownloadFormat(context, widget.filePath) == null) return;
    await _download();
  }

  /// Saves a dirty sheet, for an action that reads the stored file. False when
  /// it could not be: [_doSave] reports that itself and leaves the sheet dirty,
  /// so the action stops instead of using stale content.
  Future<bool> _storeEdits() async {
    if (!mounted || !_dirty) return true;
    _autoSave.cancel();
    await _doSave();
    return mounted && !_dirty;
  }

  /// Renames the spreadsheet file from the title.
  ///
  /// A dirty sheet is saved first. [_doSave] reports a failure itself and
  /// leaves the sheet dirty, so a failed save stops here instead of renaming.
  /// Cancelling the dialog leaves the sheet where it is.
  Future<void> _renameSpreadsheet() async {
    if (_renaming) return;
    _renaming = true;
    try {
      if (!await _storeEdits() || !mounted) return;

      final List<FileNode> siblings;
      try {
        final serial = serialOrNull(widget.deviceSerial);
        siblings = await FilesService.getFiles(
          parentPath(widget.filePath),
          serials: serial == null ? null : [serial],
        );
      } catch (e) {
        if (!mounted) return;
        showMessage(context, Errors.message(e, 'rename the sheet'));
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
      replaceFilePage(
        GoRouter.of(context),
        AppRoutes.sheetFile(
          renamed,
          serial: widget.deviceSerial.isEmpty ? null : widget.deviceSerial,
          from: AppRoutes.editorOrigin(context),
        ),
      );
    } finally {
      _renaming = false;
    }
  }

  /// The save state under a phone's title.
  String get _saveStatus => _saving
      ? 'Saving…'
      : _dirty
      ? 'Unsaved changes'
      : 'Saved';

  @override
  Widget build(BuildContext context) {
    final embedded = EmbeddedFilePaneScope.maybeOf(context) != null;
    final title = Text(_displayName);
    final error = _error;
    final phone = !embedded && QuarkAppBar.isCompact(context);

    if (embedded) {
      final Widget contentBody;
      if (_loading) {
        contentBody = const Center(child: QuarkLoader());
      } else if (error != null) {
        contentBody = isQuarkUnreachableError(error)
            ? QuarkDisconnectedView(
                hostAddress: AppSettings.instance.activeHost,
                onRetry: _loadFile,
              )
            : Center(child: Text(Errors.message(error, 'load the sheet')));
      } else {
        final tab = _tabs[_selected];
        contentBody = SheetTabView(
          key: ObjectKey(tab),
          controller: tab.controller,
          table: tab.table,
          onDownload: _download,
          downloadLabel: downloadLabelFor(widget.filePath),
          onOtherFormats: _downloadOtherFormat,
        );
      }

      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          EmbeddedFileViewerHeader(
            title: _dirty ? '$_displayName •' : _displayName,
            fileNameForIcon: widget.filePath.split('/').last,
            actions: [
              if (!_loading && error == null) ...[
                ShareFileButton(
                  path: widget.filePath,
                  deviceSerial: widget.deviceSerial,
                  beforeSharing: _storeEdits,
                ),
                QuarkBarChip(
                  key: const ValueKey('spreadsheet_editor_save'),
                  icon: QuarkIcons.save,
                  label: _saving ? 'Saving...' : 'Save',
                  onPressed: _saving ? null : _manualSave,
                ),
              ],
            ],
          ),
          Expanded(child: contentBody),
          if (!_loading && error == null)
            SheetTabStrip(
              tabNames: _tabNames,
              selectedIndex: _selected,
              onSelect: (index) => setState(() => _selected = index),
              onAdd: _addTab,
              onRename: _renameTab,
              onDuplicate: _duplicateTab,
              onMoveLeft: (index) => _moveTab(index, index - 1),
              onMoveRight: (index) => _moveTab(index, index + 1),
              onDelete: _deleteTab,
            ),
        ],
      );
    }

    final Widget page;

    if (_loading) {
      page = Scaffold(
        appBar: ChromeAppBar(
          leading: BackButton(onPressed: _leave),
          title: title,
        ),
        body: const Center(child: QuarkLoader()),
      );
    } else if (error != null) {
      page = Scaffold(
        appBar: ChromeAppBar(
          leading: BackButton(onPressed: _leave),
          title: title,
        ),
        body: isQuarkUnreachableError(error)
            ? QuarkDisconnectedView(
                hostAddress: AppSettings.instance.activeHost,
                onRetry: _loadFile,
              )
            : Center(child: Text(Errors.message(error, 'load the sheet'))),
      );
    } else {
      final tab = _tabs[_selected];
      page = Scaffold(
        appBar: ChromeAppBar(
          leading: BackButton(onPressed: _leave),
          title: QuarkBarTitle(
            key: const ValueKey('sheet_rename_title'),
            title: _displayName,
            status: phone ? '${tab.name} · $_saveStatus' : null,
            tooltip: 'Rename',
            onTap: _renameSpreadsheet,
          ),
          actions: [
            Row(
              mainAxisSize: MainAxisSize.min,
              spacing: QuarkTokens.of(context).spacingSm,
              children: phone
                  ? [
                      ListenableBuilder(
                        listenable: tab.controller,
                        builder: (context, _) => QuarkBarIconButton(
                          key: const ValueKey('spreadsheet_editor_undo'),
                          icon: QuarkIcons.undo,
                          tooltip: 'Undo',
                          onPressed: tab.controller.canUndo
                              ? tab.controller.undo
                              : null,
                        ),
                      ),
                      SpreadsheetMoreMenu(
                        controller: tab.controller,
                        isSaving: _saving,
                        onSave: _manualSave,
                        onShare: () => shareOpenFile(
                          context,
                          path: widget.filePath,
                          deviceSerial: widget.deviceSerial,
                          beforeSharing: _storeEdits,
                        ),
                        onDownload: _download,
                        downloadLabel: downloadLabelFor(widget.filePath),
                        onOtherFormats: _downloadOtherFormat,
                      ),
                    ]
                  : [
                      ShareFileButton(
                        path: widget.filePath,
                        deviceSerial: widget.deviceSerial,
                        beforeSharing: _storeEdits,
                      ),
                      QuarkBarChip(
                        key: const ValueKey('spreadsheet_editor_save'),
                        icon: QuarkIcons.save,
                        label: _saving ? 'Saving...' : 'Save',
                        onPressed: _saving ? null : _manualSave,
                      ),
                    ],
            ),
          ],
        ),
        body: SheetTabView(
          key: ObjectKey(tab),
          controller: tab.controller,
          table: tab.table,
          // A phone exports from the More menu.
          onDownload: phone ? null : _download,
          downloadLabel: downloadLabelFor(widget.filePath),
          onOtherFormats: phone ? null : _downloadOtherFormat,
        ),
        bottomNavigationBar: SafeArea(
          top: false,
          child: SheetTabStrip(
            tabNames: _tabNames,
            selectedIndex: _selected,
            onSelect: (index) => setState(() => _selected = index),
            onAdd: _addTab,
            onRename: _renameTab,
            onDuplicate: _duplicateTab,
            onMoveLeft: (index) => _moveTab(index, index - 1),
            onMoveRight: (index) => _moveTab(index, index + 1),
            onDelete: _deleteTab,
          ),
        ),
      );
    }

    return LeavePopScope(
      onLeave: _leave,
      dirty: _dirty,
      mayLeave: _mayLeave,
      child: page,
    );
  }
}
