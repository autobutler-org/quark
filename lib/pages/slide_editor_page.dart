import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:go_router/go_router.dart';
import 'package:quark/controllers/sidebar_controller.dart';
import 'package:quark/controllers/slide_editor_controller.dart';
import 'package:quark/router.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/slides_service.dart';
import 'package:quark/utils/copy_download.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/file_browser_dialog_utils.dart';
import 'package:quark/utils/file_page_navigation.dart';
import 'package:quark/utils/file_browser_path_utils.dart';
import 'package:quark/utils/files_route_path_utils.dart';
import 'package:quark/widgets/file_versions/file_versions_sheet.dart';
import 'package:quark/widgets/layout/embedded_file_pane_scope.dart';
import 'package:quark/widgets/layout/embedded_file_viewer_header.dart';
import 'package:quark/widgets/layout/leave_pop_scope.dart';
import 'package:quark/widgets/sharing/show_share_sheet.dart';
import 'package:quark/widgets/slides/find/slide_find_controller.dart';
import 'package:quark/widgets/slides/find/slide_find_layout.dart';
import 'package:quark/widgets/slides/chart/slide_chart_picker.dart';
import 'package:quark/widgets/slides/export/slide_export_button.dart';
import 'package:quark/widgets/slides/insert/slide_quark_image_dialog.dart';
import 'package:quark/widgets/slides/notes/slide_notes_panel.dart';
import 'package:quark/widgets/slides/properties/slide_properties_panel.dart';
import 'package:quark/widgets/slides/slide_panel.dart';
import 'package:quark/widgets/slides/shortcuts/slide_shortcuts_dialog.dart';
import 'package:quark/widgets/slides/shortcuts/slide_shortcuts_help.dart';
import 'package:quark/widgets/slides/slide_editor_bar_bottom.dart';
import 'package:quark/widgets/slides/slide_editor_body.dart';
import 'package:quark/widgets/slides/slide_save_status.dart';
import 'package:quark/widgets/slides/slide_share_bar_button.dart';
import 'package:quark/widgets/slides/slide_versions_bar_button.dart';
import 'package:quark/widgets/slides/slide_view_only_badge.dart';
import 'package:quark/widgets/slides/table/slide_table_picker.dart';
import 'package:quark/widgets/slides/theme/slide_layout_control.dart';
import 'package:quark/widgets/slides/theme/slide_theme_control.dart';
import 'package:quark/widgets/slides/transition/slide_transition_control.dart';
import 'package:quark/widgets/slides/toolbar/slide_editor_more_menu.dart';
import 'package:quark/widgets/slides/toolbar/slide_phone_toolbar.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_slides/quark_slides.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The editor for one presentation, at `/slides/<path>?serial=` (#1161): the
/// slide panel to add, duplicate, delete (with an Undo snack bar, #2897) and
/// reorder slides, the canvas editing the selected slide in the middle
/// (#1153) with its zoom in the bar's second row, undo and redo from the
/// bar or the keyboard, and an autosave whose state the bar shows. A failed save says so and keeps the
/// edits for a retry. Each slide's speaker notes are typed under the canvas
/// (#1166).
///
/// Under the bar, the toolbar (#1167) picks drawing tools and formats the
/// selection, and the properties panel sets its position, size and alt
/// text — beside the canvas on a wide screen, in a sheet
/// the page opens on a phone. Pictures (#1158) come from this device,
/// uploaded beside the presentation, or from the Quark through a folder
/// picker the page shows; a failure is a snack bar in the app's words.
///
/// The bar's Present chip, and a slide's "Present from this slide", open
/// the presentation full-window at `/slides/<path>/present` (#1165). The
/// presentation as it is on screen goes along, so nothing waits for the
/// save the chip starts on the way. Ending it comes back at
/// `/slides/<path>?slide=N`, open on the slide the show ended on (#2900).
///
/// The bar's export button saves the presentation as a PowerPoint file
/// (#1172), saving unsaved edits first; a failure is a snack bar.
///
/// Themes and layouts (#1163): the toolbar's Theme and Layout chips and
/// the properties panel pick the presentation's theme and the slide's
/// layout; on a phone, "Theme" and "Slide layout" in the Format menu open
/// the same pickers in a bottom sheet.
///
/// Find and replace (#1176): Ctrl or Cmd F opens the find bar along the
/// bottom of the editor and Ctrl or Cmd H opens it with the replace row; the
/// tool row's Find and replace button and a phone's "Find and replace" in
/// the Format menu open it too. Matches are highlighted on the canvas and
/// Escape closes the bar.
///
/// Sharing and view-only (#1170): the bar's Share button (on a wide window), and "Share" in a
/// phone's Format menu, open the Quark's share sheet for the presentation.
/// A reader's save is refused, which turns the editor view only: the
/// "View only" indicator replaces the save chip, nothing is autosaved, and
/// the edit tools, the properties fields, the slide panel's add, delete and
/// reorder, the notes field and the canvas's editing are off. Selecting
/// slides, zoom, find (without replace), Present and Export keep working,
/// and the canvas still selects elements and table cells, copies, pans
/// and zooms (`SlideCanvasInteraction.selectOnly`).
///
/// Tables (#1160): the tool row's table button, or "Table" in a phone's
/// Insert menu (a sheet), picks a size on a grid or with steppers, then
/// draws the table on the slide or inserts it in the middle. With a table
/// selected the toolbar's Table group — a phone's Format > Table — edits
/// its rows, columns, merges, style, cell color and borders, the text
/// controls format its cells, and the properties panel shows its size and
/// style.
///
/// Charts (#1160): the tool row's chart button, or "Chart" in a phone's
/// Insert menu (a sheet), picks a kind from small live previews, then
/// draws the chart on the slide or inserts it, with sample data, in the
/// middle. With a chart selected the toolbar's Chart group — a phone's
/// Format > Chart — changes its kind, title, legend, data labels,
/// gridlines and series colors, and "Edit data" (or Enter on the canvas)
/// opens its data sheet; the properties panel shows its kind and title.
///
/// Version history (#4714): the bar's history button on a wide window, and
/// "Version history" in a phone's Format and More menus, open the same sheet
/// Files does ([showFileVersionsSheet]) for a presentation on the Quark's
/// own storage. Unsaved edits are saved first, so the history's current
/// version is what is on screen; a save that fails says so and opens
/// nothing. A restore reloads the presentation from the Quark on the slide
/// it was showing, with its undo history empty: the way back is the "Before
/// restore" version the restore saved (see [SlideEditorController.load]).
///
/// `?` or F1 anywhere in the editor, the toolbar's keyboard button, or
/// "Keyboard shortcuts" in a phone's Format menu opens the shortcuts dialog
/// (#1168).
///
/// On a phone (#4230) the bar is the back arrow, the title over "Slide 1 of
/// 4 · Saved", Present and More ([SlideEditorMoreMenu]), which holds redo,
/// the save, the speaker notes (in a sheet), the Insert and Format menus,
/// Share and the download. The slide fills the width with a strip of
/// thumbnails under it and a bottom toolbar of Text, Image, Shape, Layout
/// and Undo; see [SlideEditorBody].
///
/// Nothing is pushed underneath it when it opens at its own URL, so its back
/// button and a system back land on the page it was opened from (#2403), and
/// for a link, which has none, in the Slides list at `/slides` (#2896).
class SlideEditorPage extends StatefulWidget {
  /// Opens the presentation at [filePath] on the device [deviceSerial].
  const SlideEditorPage({
    required this.filePath,
    this.deviceSerial = '',
    this.startIndex = 0,
    this.controller,
    super.key,
  });

  /// The presentation's path, relative to the device's files root.
  final String filePath;

  /// The device the file is on; empty for the Quark's own storage.
  final String deviceSerial;

  /// The slide to open at, counting from 0: where a presentation ended
  /// (#2900), or the start.
  final int startIndex;

  /// The page's state, for tests that pass fake services; built from
  /// [filePath], [deviceSerial] and [startIndex] when null.
  final SlideEditorController? controller;

  @override
  State<SlideEditorPage> createState() => _SlideEditorPageState();
}

class _SlideEditorPageState extends State<SlideEditorPage> {
  late final SlideEditorController _controller =
      widget.controller ??
      SlideEditorController(
        filePath: widget.filePath,
        deviceSerial: widget.deviceSerial,
        startIndex: widget.startIndex,
      );

  /// The wide layout's slide panel and properties panel widths, and whether
  /// the slide panel is hidden, kept per device (#4294).
  final _slidePane = SidebarController(
    'slides_list',
    defaultWidth: SlidePanel.sideWidth,
  );
  final _propertiesPane = SidebarController(
    'slides_properties',
    defaultWidth: SlidePropertiesPanel.sideWidth,
  );

  late final SlideFindController _find = SlideFindController.forEditor(
    _controller,
  );

  @override
  void initState() {
    super.initState();
    _controller
      ..onSaveFailed = _reportFailure('save the presentation')
      ..onImageInsertFailed = _reportFailure('add the picture')
      ..onDownload = () => downloadCopy(
        context,
        path: widget.filePath,
        serial: serialOrNull(widget.deviceSerial),
        // Change can still be tapped after the editor is gone.
        beforeSaving: () async => !mounted || await _controller.save(),
      );
    AppSettings.instance.downloadFormatRevision.addListener(_relabelDownload);
    _controller.load();
  }

  /// **Other formats…** (#6095): the download in a format picked first.
  Future<void> _downloadInOtherFormat() async {
    if (await pickDownloadFormat(context, widget.filePath) == null) return;
    await _controller.download();
  }

  /// Shows a newly picked format in the Download label (#6095).
  void _relabelDownload() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    AppSettings.instance.downloadFormatRevision.removeListener(
      _relabelDownload,
    );
    _slidePane.dispose();
    _propertiesPane.dispose();
    _controller.onSaveFailed = null;
    _controller.onImageInsertFailed = null;
    _controller.onDownload = null;
    _find.dispose();
    if (widget.controller == null) _controller.dispose();
    super.dispose();
  }

  /// A failure handler that says, in a snack bar, the app couldn't [action].
  void Function(Object error) _reportFailure(String action) => (error) {
    if (!mounted) return;
    showMessage(context, Errors.message(error, action));
  };

  void _leave() => leavePageFor(
    context,
    AppRoutes.editorOrigin(context) ?? AppRoutes.slides,
  );

  void _present(String slideId) {
    // Saving first writes notes still waiting for a pause into the
    // presentation handed over.
    unawaited(_controller.save());
    final presentation = _controller.presentation;
    if (presentation == null) return;
    replaceFilePage(
      GoRouter.of(context),
      AppRoutes.slidePresent(
        widget.filePath,
        serial: widget.deviceSerial,
        slide: presentation.indexOfSlide(slideId) + 1,
        from: GoRouter.maybeOf(context) != null
            ? AppRoutes.editorOrigin(context)
            : null,
      ),
      extra: presentation,
    );
  }

  /// Deletes the slide [slideId] and says so in a snack bar whose Undo puts
  /// it back while nothing else has changed (#2897).
  void _deleteSlide(String slideId) {
    _controller.deleteSlide(slideId);
    if (!_controller.canUndoDeleteSlide) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: const Text('Slide deleted'),
          action: SnackBarAction(
            key: const ValueKey('slide_delete_undo'),
            label: 'Undo',
            onPressed: _controller.undoDeleteSlide,
          ),
        ),
      );
  }

  Future<void> _insertImageFromQuark() async {
    final path = await SlideQuarkImageDialog.show(
      context,
      startPath: _controller.folderPath,
      listFolder: _controller.listImageFolder,
    );
    if (path != null) await _controller.insertImageFromQuark(path);
  }

  /// Opens the share sheet. A copy sent from it is made from the presentation
  /// as saved, so unsaved edits are saved first.
  Future<void> _share() async {
    await _controller.save();
    if (!mounted) return;
    await showShareSheet(
      context,
      deviceSerial: widget.deviceSerial,
      relPath: widget.filePath,
      name: fileNameWithoutExtension(widget.filePath, SlidesService.extension),
    );
  }

  /// Saves unsaved edits, then opens the file's version history; a restore
  /// in it reloads the presentation on the slide it was showing.
  Future<void> _openVersions() async {
    if (!await _controller.save() || !mounted) return;
    await showFileVersionsSheet(
      context,
      relPath: widget.filePath,
      name: widget.filePath.split('/').last,
      size: _controller.savedSize,
      onRestored: () => _controller.load(at: _controller.selectedIndex),
    );
  }

  void _showShortcuts() => SlideShortcutsDialog.show(context);

  void _openSheet(String title, Widget Function() builder) =>
      showQuarkSheet<void>(
        context,
        title: title,
        builder: (_) => ListenableBuilder(
          listenable: _controller,
          builder: (_, _) => builder(),
        ),
      );

  void _openPropertiesSheet() => _openSheet(
    'Properties',
    () => SlidePropertiesPanel(controller: _controller),
  );

  /// The table picker in a sheet, for a phone's Insert menu (#1160): a
  /// pick closes the sheet, then arms the table tool or inserts the table.
  Future<void> _openTableSheet() async {
    final pick = await showQuarkSheet<(bool, int, int)>(
      context,
      title: 'Insert table',
      builder: (sheet) => SlideTablePicker(
        onDraw: (r, c) => Navigator.of(sheet).pop((false, r, c)),
        onInsert: (r, c) => Navigator.of(sheet).pop((true, r, c)),
      ),
    );
    if (pick == null) return;
    final (insert, rows, columns) = pick;
    insert
        ? _controller.insertTable(rows, columns)
        : _controller.useTool(SlideCanvasTool.table(rows, columns));
  }

  /// The chart picker in a sheet, for a phone's Insert menu (#1160): a
  /// pick closes the sheet, then arms the chart tool or inserts the chart.
  Future<void> _openChartSheet() async {
    final pick = await showQuarkSheet<(bool, ChartKind)>(
      context,
      title: 'Insert chart',
      builder: (sheet) => SlideChartPicker(
        theme: _controller.theme,
        onDraw: (kind) => Navigator.of(sheet).pop((false, kind)),
        onInsert: (kind) => Navigator.of(sheet).pop((true, kind)),
      ),
    );
    if (pick == null) return;
    final (insert, kind) = pick;
    insert
        ? _controller.insertChart(kind)
        : _controller.useTool(SlideCanvasTool.chart(kind));
  }

  void _openThemeSheet() =>
      _openSheet('Theme', () => SlideThemeControl(controller: _controller));

  void _openLayoutSheet() => _openSheet(
    'Slide layout',
    () => SlideLayoutControl(controller: _controller),
  );

  void _openTransitionSheet() => _openSheet(
    'Transition',
    () => SlideTransitionControl(controller: _controller),
  );

  void _openNotesSheet() => _openSheet(
    'Speaker notes',
    () => SlideNotesPanel(
      header: false,
      notes: _controller.notes,
      open: true,
      onToggle: _controller.toggleNotes,
      onChanged: _controller.editNotes,
      readOnly: _controller.isReadOnly,
    ),
  );

  @override
  Widget build(BuildContext context) {
    final embedded = EmbeddedFilePaneScope.maybeOf(context) != null;
    final content = ListenableBuilder(
      listenable: Listenable.merge([_controller, _slidePane, _propertiesPane]),
      builder: (context, _) {
        final present = QuarkBarChip(
          key: const ValueKey('slide_editor_present'),
          icon: QuarkIcons.play_arrow,
          label: 'Present',
          tooltip: 'Present from the first slide',
          onPressed: _controller.slides.isEmpty
              ? null
              : () => _present(_controller.slides.first.id),
        );
        final wideActions = <Widget>[
          QuarkBarIconButton(
            key: const ValueKey('slide_editor_undo'),
            icon: QuarkIcons.undo,
            tooltip: 'Undo',
            onPressed: _controller.canUndo ? _controller.undo : null,
          ),
          QuarkBarIconButton(
            key: const ValueKey('slide_editor_redo'),
            icon: QuarkIcons.redo,
            tooltip: 'Redo',
            onPressed: _controller.canRedo ? _controller.redo : null,
          ),
          if (_controller.isReadOnly)
            const SlideViewOnlyBadge()
          else
            SlideSaveStatus(
              state: _controller.saveState,
              onSave: _controller.save,
            ),
          SlideExportButton(
            isExporting: _controller.isExporting,
            label: downloadLabelFor(widget.filePath),
            onPressed: _controller.presentation == null
                ? null
                : _controller.download,
            onOtherFormats: _controller.presentation == null
                ? null
                : _downloadInOtherFormat,
          ),
          SlideShareBarButton(
            onPressed: _controller.presentation == null ? null : _share,
          ),
          if (_controller.hasVersionHistory)
            SlideVersionsBarButton(
              onPressed: _controller.presentation == null
                  ? null
                  : _openVersions,
            ),
          present,
        ];
        final editorBody = SafeArea(
          top: false,
          child: SlideShortcutsHelp(
            child: SlideFindLayout(
              controller: _find,
              child: SlideEditorBody(
                controller: _controller,
                onPresent: _present,
                onImageFromDevice: _controller.insertImageFromDevice,
                onImageFromQuark: _insertImageFromQuark,
                onShowShortcuts: _showShortcuts,
                onDeleteSlide: _deleteSlide,
                onOpenLayout: _openLayoutSheet,
                slidePane: _slidePane,
                propertiesPane: _propertiesPane,
              ),
            ),
          ),
        );
        final bottomBar = _controller.presentation == null
            ? null
            : SlideEditorBarBottom(
                position:
                    'Slide ${_controller.selectedIndex + 1} of '
                    '${_controller.slides.length}'
                    '${_controller.isReadOnly ? SlideViewOnlyBadge.suffix : ''}',
                zoomPercent: _controller.zoomPercent,
                onZoomIn: _controller.canZoomIn ? _controller.zoomIn : null,
                onZoomOut: _controller.canZoomOut ? _controller.zoomOut : null,
                onFit: _controller.zoomToFit,
                phoneTools: embedded
                    ? null
                    : SlidePhoneToolbar(
                        controller: _controller,
                        onImageFromDevice: _controller.insertImageFromDevice,
                        onImageFromQuark: _insertImageFromQuark,
                        onOpenProperties: _openPropertiesSheet,
                        onShowShortcuts: _showShortcuts,
                        onOpenTheme: _openThemeSheet,
                        onOpenLayout: _openLayoutSheet,
                        onOpenTransition: _openTransitionSheet,
                        onFind: _find.open,
                        onOpenTable: _openTableSheet,
                        onOpenChart: _openChartSheet,
                        onShare: _controller.presentation == null
                            ? null
                            : _share,
                        onOpenVersions: _controller.hasVersionHistory
                            ? _openVersions
                            : null,
                      ),
              );

        if (embedded) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              EmbeddedFileViewerHeader(
                title: fileNameWithoutExtension(
                  widget.filePath,
                  SlidesService.extension,
                ),
                fileNameForIcon: widget.filePath.split('/').last,
                actions: wideActions,
              ),
              ?bottomBar,
              Expanded(child: editorBody),
            ],
          );
        }

        final status = _controller.isReadOnly
            ? SlideViewOnlyBadge.label
            : SlideSaveStatus.statusOf(_controller.saveState);
        return QuarkEditorScaffold(
          onBack: _leave,
          title: fileNameWithoutExtension(
            widget.filePath,
            SlidesService.extension,
          ),
          subtitle: _controller.presentation == null
              ? null
              : 'Slide ${_controller.selectedIndex + 1} of '
                    '${_controller.slides.length} · $status',
          actions: wideActions,
          compactActions: [
            present,
            SlideEditorMoreMenu(
              controller: _controller,
              onImageFromDevice: _controller.insertImageFromDevice,
              onImageFromQuark: _insertImageFromQuark,
              onOpenProperties: _openPropertiesSheet,
              onShowShortcuts: _showShortcuts,
              onOpenTheme: _openThemeSheet,
              onOpenLayout: _openLayoutSheet,
              onOpenTransition: _openTransitionSheet,
              onFind: _find.open,
              onOpenTable: _openTableSheet,
              onOpenChart: _openChartSheet,
              onOpenNotes: _openNotesSheet,
              onShare: _controller.presentation == null ? null : _share,
              onOpenVersions: _controller.hasVersionHistory
                  ? _openVersions
                  : null,
              downloadLabel: downloadLabelFor(widget.filePath),
              onOtherFormats: _downloadInOtherFormat,
            ),
          ],
          bottom: bottomBar,
          body: editorBody,
        );
      },
    );

    if (embedded) return content;
    return LeavePopScope(onLeave: _leave, child: content);
  }
}
