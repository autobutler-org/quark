import 'package:quark/models/file_device.dart';
import 'package:quark/models/file_list_column.dart';
import 'package:quark/models/file_node.dart';
import 'package:quark/utils/connection_error.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/widgets/file_browser/file_browser_view/file_browser_list_tile.dart';
import 'package:quark/widgets/file_browser/file_browser_view/file_device_group.dart';
import 'package:quark/widgets/file_browser/file_browser_view/file_grid_layout.dart';
import 'package:quark/widgets/file_browser/file_browser_view/file_grid_tile.dart';
import 'package:quark/widgets/file_browser/file_browser_view/file_grid_sort_header.dart';
import 'package:quark/widgets/file_browser/file_browser_view/file_menu.dart';
import 'package:quark/widgets/file_browser/file_browser_view/file_node_display.dart';
import 'package:quark/widgets/file_browser/file_browser_view/file_sort_header.dart';
import 'package:quark/widgets/file_browser/file_browser_view/folder_drop_wrapper.dart';
import 'package:desktop_drop/desktop_drop.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

// SortColumn lives beside FileListColumn, which names the column each one
// sorts; it is still part of this file's surface.
export 'package:quark/models/file_list_column.dart' show SortColumn;

enum FileMenuAction {
  download,
  moveRename,
  delete,
  navigateToFolder,
  extractHere,

  /// Opens the share sheet for a file or folder (#1911).
  share,

  /// Puts a trashed item back where it was deleted from.
  restore,

  /// Deletes a trashed item for good.
  deletePermanently,

  /// Converts a video to another format or a smaller size (#2277).
  convertVideo,

  /// Imports a PowerPoint file as a presentation and opens it (#1171).
  openAsPresentation,

  /// Saves every photo in a phone backup folder into this phone's photo
  /// library (#4167).
  restoreToPhone,

  /// Imports a Google Takeout export of Google Photos, with its dates and
  /// albums, into a "Google Photos" folder beside it (#4446).
  importGooglePhotos,
}

enum SortDirection { asc, desc }

/// The body of the Files page: the listing of one folder, with sorting, selection, context menus and
/// drag-and-drop.
class FileBrowserView extends StatefulWidget {
  const FileBrowserView({
    required this.filesFuture,
    required this.onFileMenuAction,
    required this.onOpenDirectory,
    required this.isGridView,
    this.menuActions = defaultMenuActions,
    this.subtitleFor,
    this.emptyBuilder,
    required this.currentPath,
    this.initialData,
    this.isUnifiedView = true,
    this.onDropToFolder,
    this.onFolderDragEnter,
    this.onFolderDragExit,
    this.scrollController,
    this.showFileSizeAndMenu = true,
    this.isSearchMode = false,
    this.isAdmin = false,
    this.searchQuery,
    this.onNavigateToFolder,
    this.onVersionHistory,
    this.inArchive = false,
    this.isInitialLoad = false,
    this.errorBuilder,
    this.loadingBuilder,
    this.selectionMode = false,
    this.selectedPaths = const {},
    this.onSelectionChanged,
    this.columns = defaultColumns,
    this.compact = false,
    this.sortColumn,
    this.sortDirection,
    this.onSortChanged,
    this.deviceSerials = const [],
    super.key,
  });

  /// The serials of the drives attached to the Quark, in its order (`''` is
  /// the internal drive). They pick each drive's tag color, so a drive keeps
  /// its color in every folder and no two drives share one (#3936). Drives
  /// the listing names but this lacks are colored after them.
  final List<String> deviceSerials;

  /// Whether the listing is laid out for a phone: one line of name over one
  /// muted line per row, and no column header (#4226). The caller sorts
  /// through [onSortChanged] instead, from a `FileSortViewRow`.
  final bool compact;

  /// What the listing is sorted by, when the caller owns the sort. Null, with
  /// [sortDirection], leaves the sort to the view, starting at Name.
  final SortColumn? sortColumn;

  /// Which way [sortColumn] runs.
  final SortDirection? sortDirection;

  /// Called with the sort a column header asks for. Set it whenever
  /// [sortColumn] is set: the view then only reports a header tap.
  final void Function(SortColumn column, SortDirection direction)?
  onSortChanged;

  /// Whether a listing in [context] is laid out for a phone ([compact]):
  /// narrower than [QuarkSplitView.collapseBreakpoint] (#4226).
  static bool isCompactWidth(BuildContext context) =>
      MediaQuery.sizeOf(context).width < QuarkSplitView.collapseBreakpoint;

  /// The list columns of a listing that offers no choice of them: the trash
  /// and the folder picker.
  static const Set<FileListColumn> defaultColumns = {
    FileListColumn.device,
    FileListColumn.size,
  };

  /// The columns the list view shows after Name. Size is left out, chosen or
  /// not, when [showFileSizeAndMenu] is false. The grid ignores this.
  final Set<FileListColumn> columns;

  final Future<List<FileNode>> filesFuture;

  /// The listing the caller already holds for this folder — the last one
  /// fetched, or one read off disk at a cold launch (#1781) — or null when it
  /// holds none. Shown until [filesFuture] answers, whenever it arrives, and
  /// kept on screen when [filesFuture] fails because the Quark could not be
  /// reached. An error the Quark answered with still replaces it.
  final List<FileNode>? initialData;

  /// What the Files page offers on a file or folder.
  static const Set<FileMenuAction> defaultMenuActions = {
    FileMenuAction.download,
    FileMenuAction.moveRename,
    FileMenuAction.share,
    FileMenuAction.delete,
    FileMenuAction.extractHere,
    FileMenuAction.convertVideo,
    FileMenuAction.openAsPresentation,
    FileMenuAction.restoreToPhone,
    FileMenuAction.importGooglePhotos,
    FileMenuAction.navigateToFolder,
  };

  final Future<void> Function(FileNode, FileMenuAction) onFileMenuAction;

  /// Opens a file or folder. Null leaves rows inert outside selection mode —
  /// the trash lists items it will not open.
  final void Function(FileNode)? onOpenDirectory;
  final bool isGridView;

  /// The entries each item's menu may offer; an entry that does not apply to
  /// an item (Extract on a non-archive) is still left out.
  final Set<FileMenuAction> menuActions;

  /// A second line under each list row, or null for none. The grid has no
  /// room for one and ignores it.
  final String? Function(FileNode node)? subtitleFor;

  /// Replaces the "No files yet" state for an empty listing.
  final WidgetBuilder? emptyBuilder;

  /// When true (default), files from all devices are shown merged.
  /// When false, files are grouped by device with a section header per device.
  final bool isUnifiedView;
  final String currentPath;
  final Future<void> Function(List<DropItem> droppedItems, String targetPath)?
  onDropToFolder;
  final VoidCallback? onFolderDragEnter;
  final VoidCallback? onFolderDragExit;
  final ScrollController? scrollController;
  final bool showFileSizeAndMenu;
  final bool isSearchMode;

  /// Whether the viewer is an admin; a member's menu leaves Move/Rename and
  /// Delete off a home folder itself. See [FileMenu.isAdmin].
  final bool isAdmin;

  /// What the user searched for, so an empty result can name it. Null outside
  /// search mode, and null is survivable inside it — the copy drops the
  /// quoted term rather than quoting nothing.
  final String? searchQuery;

  final void Function(FileNode)? onNavigateToFolder;

  /// Opens a file's version history (#2992). Null, as in the trash and the
  /// folder picker, leaves the entry out of every menu.
  final void Function(FileNode)? onVersionHistory;

  /// When true, we are browsing inside an archive — only download is available
  /// for files (no move/rename/delete).
  final bool inArchive;

  /// When true, show a spinner unless [initialData] has a listing to show —
  /// used during the initial page load before any data has been fetched.
  /// Without this, the pre-resolved empty default future would immediately
  /// show "No files yet" instead of a spinner.
  final bool isInitialLoad;
  final Widget Function(BuildContext context, Object error)? errorBuilder;
  final WidgetBuilder? loadingBuilder;

  /// When true, items show checkboxes and taps toggle selection instead of
  /// opening the file/folder.
  final bool selectionMode;

  /// The set of `FileNode.apiPath` values currently selected. The parent
  /// widget owns this state; [FileBrowserView] reflects it.
  final Set<String> selectedPaths;

  /// Called when the user taps an item in selection mode. The argument is the
  /// tapped [FileNode]. The parent widget should toggle the path in its own
  /// set and rebuild. Selection mode is entered from the toolbar, never from
  /// a row: a long press opens the row's menu instead (#2245).
  final void Function(FileNode node)? onSelectionChanged;

  @override
  State<FileBrowserView> createState() => _FileBrowserViewState();
}

class _FileBrowserViewState extends State<FileBrowserView> {
  SortColumn _ownSortColumn = SortColumn.name;
  SortDirection _ownSortDirection = SortDirection.asc;
  final Set<String> _extractingPaths = {};

  SortColumn get _sortColumn => widget.sortColumn ?? _ownSortColumn;
  SortDirection get _sortDirection => widget.sortDirection ?? _ownSortDirection;

  void _toggleSort(SortColumn column) {
    final direction =
        _sortColumn == column && _sortDirection == SortDirection.asc
        ? SortDirection.desc
        : SortDirection.asc;
    final onSortChanged = widget.onSortChanged;
    if (onSortChanged != null) {
      onSortChanged(column, direction);
      return;
    }
    setState(() {
      _ownSortColumn = column;
      _ownSortDirection = direction;
    });
  }

  /// The group a node naming no device is listed under.
  static const _unknownDevice = FileDevice(serial: '', name: 'Unknown Device');

  /// A node with no modification time sorts as the oldest there is.
  static final _noTime = DateTime.fromMillisecondsSinceEpoch(0);

  List<FileNode> _sorted(List<FileNode> files) {
    final sorted = List<FileNode>.from(files);
    sorted.sort((a, b) {
      // Directories always first.
      final dirCmp = (b.isDir ? 1 : 0) - (a.isDir ? 1 : 0);
      if (dirCmp != 0) return dirCmp;

      final byName = a.name.toLowerCase().compareTo(b.name.toLowerCase());
      final byColumn = switch (_sortColumn) {
        SortColumn.name => byName,
        SortColumn.type => fileKindText(a).compareTo(fileKindText(b)),
        SortColumn.modified => (a.modifiedAt ?? _noTime).compareTo(
          b.modifiedAt ?? _noTime,
        ),
        SortColumn.size => a.size.compareTo(b.size),
        SortColumn.device => a.deviceName.toLowerCase().compareTo(
          b.deviceName.toLowerCase(),
        ),
      };
      // Many files share a kind or a device: name settles the tie, so equal
      // rows do not land in whatever order the sort left them.
      final cmp = byColumn != 0 ? byColumn : byName;
      return _sortDirection == SortDirection.asc ? cmp : -cmp;
    });
    return sorted;
  }

  void _dispatchMenuAction(
    BuildContext context,
    FileNode item,
    FileMenuAction action,
  ) {
    Future<void>.delayed(Duration.zero, () async {
      if (!context.mounted) return;
      if (action == FileMenuAction.extractHere) {
        if (_extractingPaths.contains(item.apiPath)) return;
        if (mounted) setState(() => _extractingPaths.add(item.apiPath));
        try {
          await widget.onFileMenuAction(item, action);
        } finally {
          if (mounted) setState(() => _extractingPaths.remove(item.apiPath));
        }
      } else {
        await widget.onFileMenuAction(item, action);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);

    return FutureBuilder<List<FileNode>>(
      future: widget.filesFuture,
      initialData: widget.initialData,
      builder: (context, snapshot) {
        // Read here rather than left to the FutureBuilder, which takes its
        // initialData once: a listing read off disk can arrive a frame late.
        final kept = widget.initialData;
        if (kept == null &&
            (widget.isInitialLoad ||
                (snapshot.connectionState == ConnectionState.waiting &&
                    !snapshot.hasData))) {
          if (widget.loadingBuilder != null) {
            return widget.loadingBuilder!(context);
          }
          return const Center(child: QuarkLoader());
        }

        // A Quark that never answered leaves what was last seen on screen;
        // one that answered with an error has said the listing is wrong.
        if (snapshot.hasError &&
            (kept == null || !isQuarkUnreachableError(snapshot.error!))) {
          final error = snapshot.error!;
          if (widget.errorBuilder != null) {
            return widget.errorBuilder!(context, error);
          }
          return Center(
            child: Text(
              Errors.message(error, 'load your files'),
              style: Theme.of(context).textTheme.bodyMedium,
            ),
          );
        }

        final raw = snapshot.data ?? kept ?? const <FileNode>[];
        if (raw.isEmpty) {
          if (widget.emptyBuilder != null) {
            return widget.emptyBuilder!(context);
          }
          // A search that matched nothing is not an empty library, and
          // "upload something" is the wrong advice for it (#2058).
          if (widget.isSearchMode) {
            final query = widget.searchQuery?.trim() ?? '';
            return EmptyStateWidget(
              icon: QuarkIcons.search,
              headline: 'No matches',
              subtext: query.isEmpty
                  ? 'Nothing here matches your search. Try fewer words.'
                  : 'Nothing here matches "$query". Try fewer words, or '
                        'check another device.',
            );
          }
          return const EmptyStateWidget(
            icon: QuarkIcons.folder_open,
            headline: 'No files yet',
            subtext:
                'Upload files using the button above, or drag and drop here.',
          );
        }

        final files = _sorted(raw);
        // One color per drive across the whole listing (#3936): the Quark's
        // drives in their order, then any the listing names that it lacks.
        final listed = {
          for (final f in files)
            for (final d in f.onDevices) d.serial,
        }.toList()..sort();
        final deviceColors = DeviceTag.colorsFor(context, [
          ...widget.deviceSerials,
          ...listed,
        ]);
        final columns = [
          for (final column in FileListColumn.values)
            if (widget.columns.contains(column) &&
                (column != FileListColumn.size || widget.showFileSizeAndMenu))
              column,
        ];

        Widget listItem(FileNode item) => FolderDropWrapper(
          key: fileThumbnailKey(item),
          item: item,
          currentPath: widget.currentPath,
          onDropToFolder: widget.onDropToFolder,
          onFolderDragEnter: widget.onFolderDragEnter,
          onFolderDragExit: widget.onFolderDragExit,
          child: FileBrowserListTile(
            item: item,
            isSelected: widget.selectedPaths.contains(item.apiPath),
            extractingPaths: _extractingPaths,
            showFileSizeAndMenu: widget.showFileSizeAndMenu,
            columns: columns,
            inArchive: widget.inArchive,
            isSearchMode: widget.isSearchMode,
            isAdmin: widget.isAdmin,
            selectionMode: widget.selectionMode,
            onDispatchMenuAction: _dispatchMenuAction,
            onOpenDirectory: widget.onOpenDirectory,
            menuActions: widget.menuActions,
            subtitle: widget.subtitleFor?.call(item),
            onNavigateToFolder: widget.onNavigateToFolder,
            onVersionHistory: widget.onVersionHistory,
            onSelectionChanged: widget.onSelectionChanged,
            compact: widget.compact,
            deviceColors: deviceColors,
          ),
        );

        Widget gridItem(FileNode item) => FolderDropWrapper(
          key: fileThumbnailKey(item),
          item: item,
          currentPath: widget.currentPath,
          onDropToFolder: widget.onDropToFolder,
          onFolderDragEnter: widget.onFolderDragEnter,
          onFolderDragExit: widget.onFolderDragExit,
          child: FileGridTile(
            item: item,
            menu: FileMenu(
              item: item,
              menuActions: widget.menuActions,
              extractingPaths: _extractingPaths,
              inArchive: widget.inArchive,
              isSearchMode: widget.isSearchMode,
              isAdmin: widget.isAdmin,
              onDispatchMenuAction: _dispatchMenuAction,
              onNavigateToFolder: widget.onNavigateToFolder,
              onVersionHistory: widget.onVersionHistory,
            ),
            isSelected: widget.selectedPaths.contains(item.apiPath),
            selectionMode: widget.selectionMode,
            showFileSizeAndMenu: widget.showFileSizeAndMenu,
            deviceColors: deviceColors,
            onTap: widget.selectionMode
                ? () => widget.onSelectionChanged?.call(item)
                : widget.onOpenDirectory == null
                ? null
                : () => widget.onOpenDirectory!(item),
          ),
        );

        final gridDelegate = FileGridLayout.delegateFor(
          MediaQuery.sizeOf(context).width,
        );

        final Widget body;
        if (!widget.isUnifiedView) {
          // A folder on several drives is listed under each of them (#1868);
          // search results are grouped the same way (#1870).
          final groups = <FileDevice, List<FileNode>>{};
          for (final f in files) {
            final devices = f.onDevices;
            for (final device in devices.isEmpty ? [_unknownDevice] : devices) {
              groups.putIfAbsent(device, () => []).add(f);
            }
          }
          body = ListView(
            controller: widget.scrollController,
            children: [
              for (final MapEntry(key: device, value: items) in groups.entries)
                FileDeviceGroup(
                  device: device,
                  color: deviceColors[device.serial],
                  itemCount: items.length,
                  children: widget.isGridView
                      ? [
                          GridView.builder(
                            shrinkWrap: true,
                            physics: const NeverScrollableScrollPhysics(),
                            padding: const EdgeInsets.all(
                              FileGridLayout.padding,
                            ),
                            itemCount: items.length,
                            gridDelegate: gridDelegate,
                            itemBuilder: (context, index) =>
                                gridItem(items[index]),
                          ),
                        ]
                      : [
                          for (var i = 0; i < items.length; i++) ...[
                            if (i > 0) Divider(height: 1, color: tokens.border),
                            listItem(items[i]),
                          ],
                        ],
                ),
            ],
          );
        } else if (widget.isGridView) {
          body = GridView.builder(
            controller: widget.scrollController,
            padding: const EdgeInsets.all(FileGridLayout.padding),
            itemCount: files.length,
            gridDelegate: gridDelegate,
            itemBuilder: (context, index) => gridItem(files[index]),
          );
        } else {
          body = ListView.separated(
            controller: widget.scrollController,
            itemCount: files.length,
            separatorBuilder: (_, _) =>
                Divider(height: 1, color: tokens.border),
            itemBuilder: (context, index) => listItem(files[index]),
          );
        }

        if (widget.compact) return body;
        return Column(
          children: [
            if (widget.isGridView)
              FileGridSortHeader(
                sortColumn: _sortColumn,
                sortDirection: _sortDirection,
                onToggleSort: _toggleSort,
              )
            else
              FileSortHeader(
                sortColumn: _sortColumn,
                sortDirection: _sortDirection,
                onToggleSort: _toggleSort,
                showFileSizeAndMenu: widget.showFileSizeAndMenu,
                columns: columns,
              ),
            Expanded(child: body),
          ],
        );
      },
    );
  }
}
