import 'dart:async';
import 'dart:convert';

import 'package:data_table/data_sheet.dart';
import 'package:data_table/data_table.dart';
import 'package:material_ui/material_ui.dart' hide DataTable, DataRow, DataCell;
import 'package:quark/utils/file_browser_dialog_utils.dart';
import 'package:quark/widgets/layout/chrome_app_bar.dart';
import 'package:go_router/go_router.dart';
import 'package:quark/models/file_node.dart';
import 'package:quark/router.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/utils/auto_save_scheduler.dart';
import 'package:quark/utils/connection_error.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/file_browser_path_utils.dart';
import 'package:quark/utils/files_route_path_utils.dart';
import 'package:quark/utils/rename_doc_sheet.dart';
import 'package:quark/utils/sheet_config.dart';
import 'package:quark/utils/sheet_tab_names.dart';
import 'package:quark/widgets/layout/leave_pop_scope.dart';
import 'package:quark/widgets/spreadsheet_editor/sheet_tab_view.dart';
import 'package:quark/widgets/spreadsheet_editor/spreadsheet_more_menu.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:quark/services/app_settings.dart';

class _SheetTab {
  String name;
  final DataTable table;
  final DataSheetController controller;

  _SheetTab({
    required this.name,
    required this.table,
    required this.controller,
  });

  void dispose() => controller.dispose();

  Map<String, dynamic> toJson() => {
    'name': name,
    'data': table.toJson(),
    ...controller.layoutToJson(),
  };
}

/// The editor for one spreadsheet: a tab per sheet, which can be added, renamed or deleted, all saved back to the
/// Quark. Once the sheet has loaded, the title renames the file itself, and the control bar exports every tab as one
/// Excel workbook.
///
/// On a phone (#4229) the title carries the sheet and its save state under the name, the bar holds Undo and a More
/// menu (Redo, Save, Export Excel workbook), and the grid edits in its formula bar.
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

  List<_SheetTab> _tabs = [];
  int _selected = 0;

  static const _autoSaveDelay = Duration(seconds: 2);
  late final AutoSaveScheduler _autoSave = AutoSaveScheduler(
    delay: _autoSaveDelay,
    onFire: _doSave,
  );

  String get _displayName =>
      fileNameWithoutExtension(widget.filePath, '.qsheet');

  /// The editor's own way out when nothing was pushed underneath it.
  ///
  /// [AppBar] implies a back button only when the navigator can pop. The
  /// sheets list, a search hit and the file browser all open a sheet at its own
  /// URL (#2078), so nothing is underneath it and this is the button every
  /// entry point gets.
  Widget? _backButton() =>
      Navigator.of(context).canPop() ? null : BackButton(onPressed: _leave);

  /// Closes a sheet that has no history behind it, landing on the page it was
  /// opened from (#2403). A sheet reached by a link has none, and lands in the
  /// folder that holds it rather than the home folder (#1749). Unsaved edits
  /// are asked about first.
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

  /// Asks before leaving unsaved edits, with auto-save held while the
  /// prompt is open (#4110).
  Future<bool> _mayLeave() => _autoSave.confirmLeave(
    isDirty: () => _dirty,
    ask: () => confirmLeaveUnsaved(context),
  );

  @override
  void initState() {
    super.initState();
    _loadFile();
  }

  @override
  void dispose() {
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

      final tabs = _parseTabs(bytes);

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

  List<_SheetTab> _parseTabs(List<int>? bytes) {
    if (bytes == null || bytes.isEmpty) return [_makeEmptyTab('Sheet 1')];

    final jsonData =
        jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>? ?? {};
    final tabsJson = jsonData['tabs'] as List<dynamic>? ?? [];
    if (tabsJson.isEmpty) return [_makeEmptyTab('Sheet 1')];

    return tabsJson
        .map((t) => _tabFromJson(t as Map<String, dynamic>))
        .toList();
  }

  _SheetTab _tabFromJson(Map<String, dynamic> tabMap) {
    final name = (tabMap['name'] as String?) ?? 'Sheet';
    final dataMap = tabMap['data'] as Map<String, dynamic>? ?? {};
    final table = DataTable.fromJson(dataMap);
    // An empty sheet opens as a blank grid, not a single cell (#2779).
    if (table.rows.isEmpty) {
      table.rows.addAll(
        List.generate(
          SheetConfig.startingRows,
          (_) => DataRow(
            List.generate(SheetConfig.startingColumns, (_) => DataCell('')),
          ),
        ),
      );
    }
    // Sizes and freeze sit beside the data; older sheets without them load
    // with the defaults.
    final controller = DataSheetController.fromLayoutJson(table, tabMap);
    return _SheetTab(name: name, table: table, controller: controller);
  }

  _SheetTab _makeEmptyTab(String name) => _tabFromJson({'name': name});

  List<String> get _tabNames => [for (final tab in _tabs) tab.name];

  /// Puts [tab] at [index], selects it, and saves through the autosave.
  void _insertTab(int index, _SheetTab tab) {
    tab.controller.addListener(_onSheetChanged);
    setState(() {
      _tabs.insert(index, tab);
      _selected = index;
    });
    _onSheetChanged();
  }

  void _addTab() =>
      _insertTab(_tabs.length, _makeEmptyTab(nextSheetName(_tabNames)));

  /// A deep copy, made by round-tripping the tab through its saved form.
  void _duplicateTab(int index) {
    final json =
        jsonDecode(jsonEncode(_tabs[index].toJson())) as Map<String, dynamic>;
    json['name'] = copySheetName(_tabs[index].name, _tabNames);
    _insertTab(index + 1, _tabFromJson(json));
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

  /// Saves every tab as one Excel workbook, through the platform's save
  /// dialog or the browser's download (#2696).
  ///
  /// The Quark builds the workbook from the file, so a dirty sheet is saved
  /// first; [_doSave] reports a failure itself and leaves the sheet dirty, so
  /// a failed save stops here instead of exporting stale content.
  Future<void> _exportXlsx() async {
    if (_exporting) return;
    _exporting = true;
    try {
      if (_dirty) {
        _autoSave.cancel();
        await _doSave();
        if (!mounted || _dirty) return;
      }
      await FilesService.saveSheetAsXlsx(
        widget.filePath,
        serial: serialOrNull(widget.deviceSerial),
        fileName: '$_displayName.xlsx',
      );
    } catch (e) {
      if (!mounted) return;
      showMessage(context, Errors.message(e, 'export the sheet'));
    } finally {
      _exporting = false;
    }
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
      if (_dirty) {
        _autoSave.cancel();
        await _doSave();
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
      context.go(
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
    final title = Text(_displayName);
    final error = _error;
    final phone = QuarkAppBar.isCompact(context);
    final Widget page;

    if (_loading) {
      page = Scaffold(
        appBar: ChromeAppBar(leading: _backButton(), title: title),
        body: const Center(child: QuarkLoader()),
      );
    } else if (error != null) {
      page = Scaffold(
        appBar: ChromeAppBar(leading: _backButton(), title: title),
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
          leading: _backButton(),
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
                        onExportXlsx: _exportXlsx,
                      ),
                    ]
                  : [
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
          onExportXlsx: phone ? null : _exportXlsx,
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
