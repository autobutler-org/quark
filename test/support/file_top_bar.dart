import 'package:material_ui/material_ui.dart';
import 'package:quark/models/file_browser_view_mode.dart';
import 'package:quark/models/file_list_column.dart';
import 'package:quark/widgets/file_browser/file_top_bar.dart';

/// A [FileTopBar] on `/docs` at the root, idle, with every callback it
/// requires a no-op, so a test passes only the part it is about.
///
/// The optional callbacks stay null unless a test passes them, as they do in
/// [FileTopBar] itself.
FileTopBar testFileTopBar({
  String currentPath = '/docs',
  FileBrowserViewMode? viewMode,
  bool isGridView = false,
  bool isUnifiedView = false,
  ValueChanged<FileBrowserViewMode>? onViewModeChanged,
  bool isSearchMode = false,
  bool isUploading = false,
  int uploadTotal = 0,
  int uploadCompleted = 0,
  ValueChanged<String>? onPathSelected,
  ValueChanged<String>? onSearchChanged,
  ValueChanged<String>? onSearchDraft,
  VoidCallback? onSearchClosed,
  VoidCallback? onUploadPressed,
  VoidCallback? onUploadPhotosPressed,
  VoidCallback? onUploadFolderPressed,
  VoidCallback? onCancelUploadPressed,
  VoidCallback? onShowUploadProgressPressed,
  VoidCallback? onStartSelection,
  VoidCallback? onRecordPressed,
  Set<FileListColumn> columns = const {},
  FileListColumnToggle? onColumnToggled,
  bool compact = false,
  VoidCallback? onSearchOpened,
}) => FileTopBar(
  currentPath: currentPath,
  rootPath: '',
  viewMode:
      viewMode ??
      (isGridView ? FileBrowserViewMode.grid : FileBrowserViewMode.list),
  isUnifiedView: isUnifiedView,
  onToggleUnifiedView: () {},
  isSearchMode: isSearchMode,
  isUploading: isUploading,
  isCreatingFolder: false,
  uploadTotal: uploadTotal,
  uploadCompleted: uploadCompleted,
  isRefreshing: false,
  onGoHome: () {},
  onGoUp: () {},
  onPathSelected: onPathSelected,
  onViewModeChanged: onViewModeChanged ?? (_) {},
  onSearchChanged: onSearchChanged ?? (_) {},
  onSearchDraft: onSearchDraft,
  onSearchClosed: onSearchClosed ?? () {},
  onRefresh: () {},
  // A plain press: a test about choosing a device builds the chip itself.
  onUploadPressed: ({chooseDevice = false}) => onUploadPressed?.call(),
  onUploadPhotosPressed: onUploadPhotosPressed == null
      ? null
      : ({chooseDevice = false}) => onUploadPhotosPressed(),
  onUploadFolderPressed: onUploadFolderPressed == null
      ? null
      : ({chooseDevice = false}) => onUploadFolderPressed(),
  onCancelUploadPressed: onCancelUploadPressed,
  onShowUploadProgressPressed: onShowUploadProgressPressed,
  onCreateFolderPressed: ({chooseDevice = false}) {},
  onNewFilePressed: () {},
  onRecordPressed: onRecordPressed,
  onStartSelection: onStartSelection,
  columns: columns,
  onColumnToggled: onColumnToggled,
  compact: compact,
  onSearchOpened: onSearchOpened,
);
