import 'dart:async';

import 'package:quark/models/file_browser_view_mode.dart';
import 'package:quark/models/file_list_column.dart';
import 'package:quark/services/storage_service.dart';
import 'package:quark/widgets/file_browser/file_top_bar/file_top_bar_nav_buttons.dart';
import 'package:quark/widgets/file_browser/file_top_bar/file_top_bar_path_row.dart';
import 'package:quark/widgets/file_browser/file_top_bar/file_top_bar_search_area.dart';
import 'package:quark/widgets/file_browser/file_top_bar/file_top_bar_select_button.dart';
import 'package:quark/widgets/file_browser/file_top_bar/file_top_bar_upload_chip.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The Files page's top bar: the way up, then the breadcrumb for the current
/// folder with search and Select, on the same [QuarkAppBar] every other page wears (#2311).
///
/// Search lives here rather than in the page because the field owns a
/// controller, a focus node and a debounce. The second row is a
/// [FileTopBarPathRow], whose actions collapse into the bar's labeled menu on
/// a phone, or while search is open a [FileTopBarSearchArea], so the field
/// has the bar's whole width even on a phone (#3454).
///
/// [compact], below the split view's breakpoint, drops the way up and the
/// path row: the bar is one row of Search and Select, and the page puts the
/// path over its list (#4226). Search still opens its field in a second row,
/// so a compact bar's height follows [isSearchMode], which the page keeps
/// true from [onSearchOpened] until the field closes.
///
/// Probe keys: `file_top_bar_tree_view` (wide viewports), plus those of
/// [FileTopBarNavButtons], [FileTopBarSearchArea] and [FileTopBarPathRow].
class FileTopBar extends StatefulWidget implements PreferredSizeWidget {
  const FileTopBar({
    required this.currentPath,
    required this.rootPath,
    required this.viewMode,
    required this.isUnifiedView,
    required this.onToggleUnifiedView,
    required this.isSearchMode,
    required this.isUploading,
    required this.isCreatingFolder,
    this.disableNavigation = false,
    this.uploadTotal = 0,
    this.uploadCompleted = 0,
    required this.isRefreshing,
    required this.onGoHome,
    required this.onGoUp,
    this.onPathSelected,
    required this.onViewModeChanged,
    required this.onSearchChanged,
    this.onSearchDraft,
    required this.onSearchClosed,
    required this.onRefresh,
    required this.onUploadPressed,
    this.onUploadPhotosPressed,
    this.onUploadFolderPressed,
    this.onCancelUploadPressed,
    this.onShowUploadProgressPressed,
    required this.onCreateFolderPressed,
    required this.onNewFilePressed,
    this.onRecordPressed,
    this.onStartSelection,
    this.devices,
    this.activeDevicePaths,
    this.onDeviceToggled,
    this.columns = const {},
    this.onColumnToggled,
    this.compact = false,
    this.onSearchOpened,
    super.key,
  });

  /// Whether the bar is laid out for a phone list. See the class doc.
  final bool compact;

  /// Called when the search field opens, before anything is typed in it.
  final VoidCallback? onSearchOpened;

  /// Enters multi-select, for a pointer that cannot long-press (#2057).
  /// Null hides the control.
  final VoidCallback? onStartSelection;

  final String currentPath;

  /// The lowest folder the caller can open — empty for the real root. Up and
  /// the breadcrumb both stop here (#2139).
  final String rootPath;
  final FileBrowserViewMode viewMode;
  final bool isUnifiedView;
  final VoidCallback onToggleUnifiedView;
  final bool isSearchMode;
  final bool isUploading;
  final bool isCreatingFolder;
  final bool disableNavigation;
  final int uploadTotal;
  final int uploadCompleted;
  final bool isRefreshing;
  final VoidCallback onGoHome;
  final VoidCallback onGoUp;
  final ValueChanged<String>? onPathSelected;
  final ValueChanged<FileBrowserViewMode> onViewModeChanged;
  final ValueChanged<String> onSearchChanged;

  /// The trimmed field text, including `''` when the field is cleared.
  ///
  /// Called synchronously on every change, before the debounced
  /// [onSearchChanged], so a banner can follow what is being typed instead of
  /// the search that has not started yet.
  final ValueChanged<String>? onSearchDraft;

  final VoidCallback onSearchClosed;
  final VoidCallback onRefresh;
  final DeviceWriteCallback onUploadPressed;

  /// Photos library upload, when Files cannot see the Camera Roll.
  ///
  /// iOS only. Null everywhere else, where the ordinary file picker already
  /// includes photos. When set, Upload opens a chooser with Photos first.
  final DeviceWriteCallback? onUploadPhotosPressed;

  /// Folder upload, when the platform has a folder picker at all.
  ///
  /// It gets no button of its own: to the user "upload" is one action, and
  /// whether they are uploading a file or a folder is a property of what they
  /// pick, not a different feature. Null on mobile, which has no folder
  /// picker — there Upload goes straight to the file picker unless Photos
  /// is also offered.
  final DeviceWriteCallback? onUploadFolderPressed;

  /// Abandons an upload in progress.
  ///
  /// The chip stays live while uploading so this is reachable: a batch that is
  /// failing its way through a thousand files should not leave the user
  /// watching a disabled button.
  final VoidCallback? onCancelUploadPressed;

  /// Opens the Jobs tab, where each file's progress is shown (#3972).
  final VoidCallback? onShowUploadProgressPressed;
  final DeviceWriteCallback onCreateFolderPressed;
  final VoidCallback onNewFilePressed;

  /// Records a voice memo into this folder (#4930). Null leaves Record out,
  /// on a platform that does not record.
  final VoidCallback? onRecordPressed;
  final List<StorageDevice>? devices;
  final Set<String>? activeDevicePaths;
  final ValueChanged<String>? onDeviceToggled;

  /// The list columns currently shown, for the column picker.
  final Set<FileListColumn> columns;

  /// Shows or hides a list column. Null leaves the picker disabled.
  final FileListColumnToggle? onColumnToggled;

  /// One bar row, plus the path row or, while searching, the search row.
  @override
  Size get preferredSize => Size.fromHeight(
    kToolbarHeight + (compact && !isSearchMode ? 0 : QuarkAppBarBottom.height),
  );

  @override
  State<FileTopBar> createState() => _FileTopBarState();
}

class _FileTopBarState extends State<FileTopBar> {
  final _hiddenCrumbsController = MenuController();

  bool _searchExpanded = false;
  final _searchController = TextEditingController();
  final _searchFocusNode = FocusNode();
  Timer? _searchDebounce;

  @override
  void didUpdateWidget(FileTopBar old) {
    super.didUpdateWidget(old);
    // If the parent closed search externally (e.g. navigating to a folder),
    // collapse the inline field and clear it.
    if (!widget.isSearchMode && old.isSearchMode && _searchExpanded) {
      setState(() => _searchExpanded = false);
      _searchController.clear();
      _searchDebounce?.cancel();
    }
  }

  @override
  void dispose() {
    _searchController.dispose();
    _searchFocusNode.dispose();
    _searchDebounce?.cancel();
    super.dispose();
  }

  void _openSearch() {
    setState(() => _searchExpanded = true);
    widget.onSearchOpened?.call();
    // Focus after the frame, once the search row has built its field.
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _searchFocusNode.requestFocus(),
    );
  }

  void _closeSearch() {
    setState(() => _searchExpanded = false);
    _searchController.clear();
    _searchDebounce?.cancel();
    widget.onSearchDraft?.call('');
    widget.onSearchClosed();
  }

  void _onSearchChanged(String query) {
    final trimmed = query.trim();
    // Before the debounce, including when the field is cleared, so the banner
    // can follow the field instead of the previous search.
    widget.onSearchDraft?.call(trimmed);
    _searchDebounce?.cancel();
    if (trimmed.isEmpty) {
      // Empty query — close search immediately.
      widget.onSearchClosed();
      return;
    }
    // Debounce 350 ms so we don't fire on every keystroke.
    _searchDebounce = Timer(const Duration(milliseconds: 350), () {
      widget.onSearchChanged(trimmed);
    });
  }

  @override
  Widget build(BuildContext context) {
    final searchOpen = _searchExpanded || widget.isSearchMode;
    final searchArea = FileTopBarSearchArea(
      controller: _searchController,
      focusNode: _searchFocusNode,
      onChanged: _onSearchChanged,
      onClose: _closeSearch,
      onStartSelection: widget.onStartSelection,
    );
    if (widget.compact) {
      final onStartSelection = widget.onStartSelection;
      return QuarkAppBar(
        label: 'Files',
        icon: QuarkIcons.storage,
        onRefresh: widget.onRefresh,
        isRefreshing: widget.isRefreshing,
        actions: searchOpen
            ? const []
            : [
                QuarkBarIconButton(
                  key: const ValueKey('file_top_bar_search'),
                  icon: QuarkIcons.search,
                  tooltip: 'Search',
                  onPressed: _openSearch,
                ),
                if (onStartSelection != null)
                  FileTopBarSelectButton(onPressed: onStartSelection),
              ],
        bottom: searchOpen ? searchArea : null,
      );
    }
    return QuarkAppBar(
      label: 'Files',
      icon: QuarkIcons.storage,
      onRefresh: widget.onRefresh,
      isRefreshing: widget.isRefreshing,
      actions: [
        if (!searchOpen && !QuarkSplitView.isCollapsed(context))
          QuarkBarChip(
            key: const ValueKey('file_top_bar_tree_view'),
            icon: QuarkIcons.account_tree_rounded,
            label: 'Tree',
            tooltip: 'Tree view',
            active: widget.viewMode == FileBrowserViewMode.tree,
            onPressed: () => widget.onViewModeChanged(
              widget.viewMode == FileBrowserViewMode.tree
                  ? FileBrowserViewMode.list
                  : FileBrowserViewMode.tree,
            ),
          ),
      ],
      // The way up stays whole on a phone. Search and Select sit in the
      // second row, so the top row fits beside the app-wide controls (#3454).
      middleMinWidth: QuarkBarIconButton.tapTargetSize,
      middle: Align(
        alignment: AlignmentDirectional.centerStart,
        child: FileTopBarNavButtons(
          navEnabled: !widget.disableNavigation,
          currentPath: widget.currentPath,
          rootPath: widget.rootPath,
          onGoUp: widget.onGoUp,
        ),
      ),

      bottom: searchOpen
          ? searchArea
          : FileTopBarPathRow(
              currentPath: widget.currentPath,
              rootPath: widget.rootPath,
              navEnabled: !widget.disableNavigation,
              hiddenCrumbsController: _hiddenCrumbsController,
              viewMode: widget.viewMode,
              isUnifiedView: widget.isUnifiedView,
              isUploading: widget.isUploading,
              isCreatingFolder: widget.isCreatingFolder,
              uploadTotal: widget.uploadTotal,
              uploadCompleted: widget.uploadCompleted,
              onGoHome: widget.onGoHome,
              onViewModeChanged: widget.onViewModeChanged,
              onToggleUnifiedView: widget.onToggleUnifiedView,
              onUploadPressed: widget.onUploadPressed,
              onCreateFolderPressed: widget.onCreateFolderPressed,
              onNewFilePressed: widget.onNewFilePressed,
              onRecordPressed: widget.onRecordPressed,
              onPathSelected: widget.onPathSelected,
              onUploadPhotosPressed: widget.onUploadPhotosPressed,
              onUploadFolderPressed: widget.onUploadFolderPressed,
              onCancelUploadPressed: widget.onCancelUploadPressed,
              onShowUploadProgressPressed: widget.onShowUploadProgressPressed,
              devices: widget.devices,
              activeDevicePaths: widget.activeDevicePaths,
              onDeviceToggled: widget.onDeviceToggled,
              columns: widget.columns,
              onColumnToggled: widget.onColumnToggled,
              onStartSelection: widget.onStartSelection,
              onOpenSearch: _openSearch,
            ),
    );
  }
}
