import 'dart:async';
import 'dart:convert';

import 'package:data_table/data_sheet.dart';
import 'package:data_table/data_table.dart' as dt;
import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:quark/controllers/file_browser_cache.dart';
import 'package:quark/controllers/file_browser_controller.dart';
import 'package:quark/controllers/file_browser_events_controller.dart';
import 'package:quark/controllers/file_tags_controller.dart';
import 'package:quark/controllers/file_tree_controller.dart';
import 'package:quark/controllers/sidebar_controller.dart';
import 'package:quark/models/file_browser_view_mode.dart';
import 'package:quark/models/file_node.dart';
import 'package:quark/models/path_grant.dart';
import 'package:quark/pages/image_viewer_page.dart';
import 'package:quark/pages/svg_viewer_page.dart';
import 'package:quark/router.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/dropped_file_reader.dart';
import 'package:quark/models/upload_conflict.dart';
import 'package:quark/services/upload_manager.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/services/slides_service.dart';
import 'package:quark/services/sharing_service.dart';
import 'package:quark/services/health_service.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/services/storage_service.dart';
import 'package:quark/services/upload_chunk_source.dart';
import 'package:quark/services/voice_memo_recorder.dart';
import 'package:quark/services/client_thumbnails.dart';
import 'package:quark/utils/auto_refresh_mixin.dart';
import 'package:quark/utils/connection_error.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/file_kind.dart';
import 'package:quark/utils/files_route_path_utils.dart';
import 'package:quark/utils/file_browser_dialog_utils.dart';
import 'package:quark/utils/file_browser_drag_config.dart';
import 'package:quark/utils/file_browser_path_utils.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';
import 'package:quark/utils/upload_destination.dart';
import 'package:quark/utils/upload_tree_utils.dart';
import 'package:quark/widgets/device_upload_picker.dart';
import 'package:quark/widgets/file_browser/voice_memo_sheet.dart';
import 'package:quark/widgets/file_browser/archive_text_preview.dart';
import 'package:quark/widgets/file_browser/file_browser_view.dart';
import 'package:quark/widgets/file_browser/file_tree/file_browser_split_view.dart';
import 'package:quark/widgets/file_browser/upload_conflict_prompt.dart';
import 'package:quark/widgets/file_versions/file_versions_sheet.dart';
import 'package:quark/widgets/file_versions/folder_versions_sheet.dart';
import 'package:quark/widgets/file_browser/file_route_error_state.dart';
import 'package:quark/widgets/file_browser/file_storage_footer.dart';
import 'package:quark/widgets/file_browser/file_sort_view_row.dart';
import 'package:quark/widgets/file_browser/file_storage_footer_scope.dart';
import 'package:quark/widgets/file_browser/file_tag_filter_sheet.dart';
import 'package:quark/widgets/file_browser/file_tag_sheet.dart';
import 'package:quark/widgets/file_browser/file_tags_manage_sheet.dart';
import 'package:quark/widgets/file_browser/file_top_bar.dart';
import 'package:quark/widgets/file_browser/file_top_bar/file_top_bar_breadcrumb.dart';
import 'package:quark/widgets/file_browser/file_top_bar/file_top_bar_path_row.dart';
import 'package:quark/widgets/file_browser/file_top_bar/file_top_bar_upload_chip.dart';
import 'package:quark/widgets/file_browser/files_welcome_card.dart';
import 'package:quark/widgets/file_browser/folder_explainer.dart';
import 'package:quark/widgets/file_browser/folder_route_error_state.dart';
import 'package:quark/widgets/file_browser/new_file_dialog.dart';
import 'package:quark/widgets/file_browser/continue_watching_section.dart';
import 'package:quark/widgets/file_browser/recent_files_section.dart';
import 'package:quark/widgets/file_browser/route_resolution_loading_shell.dart';
import 'package:quark/widgets/file_browser/shared_roots_sheet.dart';
import 'package:quark/widgets/layout/app_drawer.dart';
import 'package:quark/widgets/layout/remote_access_pause_banner.dart';
import 'package:quark/widgets/quark_connect_form.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_slides/quark_slides.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The Files page: browse folders and archives on the Quark, upload by picker or drag-and-drop, create, move,
/// rename and delete, and open each file in its viewer or editor.
class FileBrowserPage extends StatefulWidget {
  /// Optional path to navigate to on load, e.g. 'photos/2024'.
  /// When non-null and non-empty, the browser opens at this path instead of root.
  final String? initialPath;

  /// The drive [initialPath] is on, from the URL's `serial`; empty when the
  /// URL names none. A path on a USB drive is stat'ed there and the listing
  /// narrows to that drive (#3727).
  final String deviceSerial;

  /// A file tags controller to use instead of the page's own, for tests.
  /// The page disposes it either way.
  @visibleForTesting
  final FileTagsController? fileTags;

  const FileBrowserPage({
    super.key,
    this.initialPath,
    this.deviceSerial = '',
    this.fileTags,
  });

  @override
  State<FileBrowserPage> createState() => _FileBrowserPageState();
}

class _FileBrowserPageState extends State<FileBrowserPage>
    with SafeSetStateMixin, WidgetsBindingObserver, AutoRefreshMixin {
  final _controller = const FileBrowserController();
  final _dropRegionKey = GlobalKey();
  final _fileBrowserScrollController = ScrollController();

  // FAB visibility — hidden when the user scrolls down, restored on scroll up.
  bool _fabVisible = true;
  double _lastScrollOffset = 0.0;
  Animation<double>? _coveredAnimation;

  /// Sentinel for "no listing has been issued yet". Deliberately never
  /// completes: a pre-resolved empty list here reads as a loaded, empty folder,
  /// and `FutureBuilder` carries that data forward onto the *next* future it is
  /// handed, so the real listing arrived already holding a snapshot that said
  /// the folder was empty. That flashed "No files yet" over every deep-linked
  /// folder between `statFile` answering and the listing landing (#1808).
  static final Future<List<FileNode>> _notLoaded =
      Completer<List<FileNode>>().future;

  Future<List<FileNode>> _filesFuture = _notLoaded;
  List<FileNode>? _cachedFiles; // last successful result, shown during refresh
  int _generation = 0; // incremented on each reload to discard stale fetches
  String _currentPath = '';

  /// Where the browser opens when the URL names no path, and the floor for
  /// Home, Up and the breadcrumb: a member's own files, an admin's real root
  /// (#2139). A path in the URL always wins over it.
  String _landingPath = '';

  /// True from mount until `/auth/status` settles when the URL names no
  /// path. Who is signed in decides [_landingPath], and the admin flag is not
  /// saved between launches, so listing before the answer listed an admin's
  /// home and then the root (#3211). Nothing is listed meanwhile; the loader
  /// shows instead.
  bool _awaitingAccount = false;

  /// If the deep-link URL pointed directly to a file, open its editor once
  /// the page has mounted. Only consumed once.
  String? _pendingFileOpen;

  bool _handlingPendingFile = false;

  _FilesRouteFailure? _routeFailure;
  late FileBrowserViewMode _viewMode =
      AppSettings.instance.fileBrowserViewMode.value;
  late FileBrowserViewMode _fallbackViewMode =
      _viewMode == FileBrowserViewMode.grid
      ? FileBrowserViewMode.grid
      : FileBrowserViewMode.list;
  final _treeSidebar = SidebarController(
    'files_tree',
    defaultWidth: QuarkSplitView.defaultSidebarWidth,
  );
  late final _fileTree = FileTreeController(fetchFiles: _controller.fetchFiles);
  final Set<String> _treeExtractingPaths = {};

  /// When true, files from all devices are shown merged (unified).
  /// When false, they are grouped by device with section headers.
  bool _isUnifiedView = true;

  /// What the listing is sorted by. The page owns it, so the phone's
  /// "Sort and view" row and the wide column headers share one sort (#4226).
  SortColumn _sortColumn = SortColumn.name;
  SortDirection _sortDirection = SortDirection.asc;

  /// Whether the search field is open with nothing typed in it yet. A phone's
  /// bar is one row until search needs a second (#4226).
  bool _searchFieldOpen = false;

  /// The hidden-crumbs menu of the breadcrumb over a phone's list.
  final _listCrumbsController = MenuController();

  // Device filter state (#801)
  List<StorageDevice> _allDevices = [];
  HealthStatus? _health;

  /// Tracks selected devices by devicePath (unique per device, unlike serial).
  Set<String> _activeDevicePaths = {};
  bool _isUploading = false;
  int _uploadTotal = 0;
  int _uploadCompleted = 0;
  int _landingStripsRefreshToken = 0;
  bool _isCreatingFolder = false;
  bool _isWebDragging = false;
  bool _isHoveringFolderDropTarget = false;
  bool _noHostSelected = false;
  Timer? _folderDragExitTimer;

  // Refreshes for events in the open folder, debounced (#2763).
  late final FileBrowserEventsController _events;
  StreamSubscription<FileEvent>? _tagEventSub;
  StreamSubscription<UploadBatchResult>? _uploadResultSub;

  /// The account's personal file tags and active tag filter (#337).
  late final FileTagsController _fileTags =
      widget.fileTags ?? FileTagsController();
  Future<List<FileNode>>? _tagFilterFuture;
  int _tagFilterGeneration = 0;

  bool _isSearchMode = false;
  Future<List<FileNode>>? _searchFuture;
  String? _searchQuery;

  /// Trimmed text in the search field, including `''` when it is clear.
  ///
  /// Updated before the debounced search, so the banner can follow the field
  /// while [_searchQuery] is still the previous one (#2098).
  String _searchDraft = '';

  // Multi-select / batch delete state (#986)
  bool _selectionMode = false;
  final Set<String> _selectedPaths = {};
  bool _movingSelection = false;
  List<FileNode> _allCurrentFiles = [];

  // Archive browser state — non-null when navigating inside an archive.
  _ArchiveContext? _archiveContext;

  /// The roots of what other accounts have shared with this one, which decides
  /// whether Shared with me is offered at all and what it opens (#2139).
  List<SharedRoot> _sharedRoots = const [];

  /// The shortcuts the browser offers, each with the path it opens, in the
  /// order they are rendered.
  ///
  /// They are how nobody has to walk through `users/` or `groups/`: those
  /// folders hold structure, not content, and a member can enter them without
  /// being able to use them. A listing of `groups/` already shows only the
  /// folders the caller's groups can reach, so Groups needs no list of its
  /// own.
  List<MapEntry<FileShortcut, String>> get _shortcuts {
    final home = homePath(AppSettings.instance.username);
    return [
      if (home.isNotEmpty)
        MapEntry(
          const FileShortcut(
            id: 'my_files',
            label: 'My files',
            icon: QuarkIcons.home,
          ),
          home,
        ),
      const MapEntry(
        FileShortcut(
          id: 'groups',
          label: 'Groups',
          icon: QuarkIcons.group_outlined,
        ),
        groupsPath,
      ),
      if (_sharedRoots.isNotEmpty)
        MapEntry(
          const FileShortcut(
            id: _sharedWithMeId,
            label: 'Shared with me',
            icon: QuarkIcons.folder_copy_outlined,
          ),
          // Where it leads depends on how many shares there are, so
          // `_openSharedWithMe` decides rather than this table.
          '',
        ),
      if (AppSettings.instance.isAdmin.value)
        const MapEntry(
          FileShortcut(
            id: 'all_files',
            label: 'All files',
            icon: QuarkIcons.folder,
          ),
          '',
        ),
      // Tags filter opens the tag picker sheet at every viewport width (#337).
      const MapEntry(
        FileShortcut(id: _tagsId, label: 'Tags', icon: QuarkIcons.photo_tag),
        '',
      ),
      // The drawer has no Trash row (#4153), so the way there is here, at
      // every width.
      const MapEntry(
        FileShortcut(
          id: _trashId,
          label: 'Trash',
          icon: QuarkIcons.delete_outline,
        ),
        '',
      ),
    ];
  }

  /// The shortcuts that open no fixed path.
  static const _sharedWithMeId = 'shared_with_me';
  static const _tagsId = 'tags';
  static const _trashId = 'trash';

  /// Lists what has been shared with this account, in a sheet to choose from.
  /// Ad-hoc shares land wherever their owner keeps them, so there is no one
  /// folder holding them to open instead. A single share is listed like any
  /// other: opening it without asking looked like a mis-tap, and a shared file
  /// dropped the reader straight into a viewer they never asked for.
  Future<void> _openSharedWithMe() async {
    final roots = _sharedRoots;
    if (roots.isEmpty) return;
    final picked = await showSharedRootsSheet(context, roots);
    if (picked == null || !mounted) return;
    // Its drive rides in the URL, so the stat and the listing ask that drive
    // rather than the internal one (#3727).
    context.go(
      AppRoutes.filesPath(
        normalizePath(picked.relPath),
        serial: picked.deviceSerial,
      ),
    );
  }

  /// Feeds the Shared with me shortcut. A failure leaves the shortcut out
  /// rather than showing a shortcut that opens nothing.
  Future<void> _loadSharedRoots() async {
    try {
      final roots = await SharingService.sharedWithMe();
      if (!mounted) return;
      setState(() => _sharedRoots = roots);
    } catch (e) {
      debugPrint('[file_browser_page.dart] Failed to load shared roots: $e');
      if (!mounted) return;
      setState(() => _sharedRoots = const []);
    }
  }

  /// The landing path for whoever is signed in right now.
  String _landingFor() => landingPath(
    isAdmin: AppSettings.instance.isAdmin.value,
    username: AppSettings.instance.username,
  );

  void _syncTreeConfig() {
    _fileTree.configure(
      rootPath: _currentPath,
      serials: _serialsForActiveDevices(),
      sortColumn: _sortColumn,
      sortDirection: _sortDirection,
    );
  }

  /// Selects [path] on [serial] inside the embedded right pane and refreshes its
  /// parent folder in the tree so newly created siblings appear right away.
  void _selectTreeFilePath(String path, String serial) {
    final normalized = normalizePath(path);
    if (normalized.isEmpty) return;
    final apiPath = toRootDir(normalized);
    _fileTree.selectFile(
      FileNode(
        name: apiPath.split('/').last,
        size: 0,
        isDir: false,
        deviceName: '',
        devicePath: '',
        deviceSerial: serial,
        dirPath: apiPath,
      ),
    );
    unawaited(_fileTree.loadFolder(parentPath(normalized)));
  }

  /// Dispatches a file context-menu action from a row in [FileTreePanel].
  void _dispatchTreeMenuAction(
    BuildContext menuContext,
    FileNode item,
    FileMenuAction action,
  ) {
    Future<void>.delayed(Duration.zero, () async {
      if (!menuContext.mounted) return;
      if (action == FileMenuAction.extractHere) {
        if (_treeExtractingPaths.contains(item.apiPath)) return;
        if (mounted) setState(() => _treeExtractingPaths.add(item.apiPath));
        try {
          await _handleFileMenuAction(item, action);
        } finally {
          if (mounted) {
            setState(() => _treeExtractingPaths.remove(item.apiPath));
          }
        }
      } else {
        await _handleFileMenuAction(item, action);
      }
    });
  }

  void _setViewMode(FileBrowserViewMode mode) {
    setState(() {
      _viewMode = mode;
      if (mode != FileBrowserViewMode.tree) {
        _fallbackViewMode = mode;
      }
      if (mode == FileBrowserViewMode.tree) {
        _syncTreeConfig();
        if (_cachedFiles != null) {
          _fileTree.syncRootFiles(_currentPath, _cachedFiles!);
        }
      }
    });
    unawaited(AppSettings.instance.setFileBrowserViewMode(mode));
  }

  String _treeRootLabel() {
    if (_currentPath.isEmpty) return 'Files';
    if (_currentPath == homePath(AppSettings.instance.username)) {
      return 'My files';
    }
    return _currentPath.split('/').last;
  }

  void _applyIncomingRoutePath(String? initialPath) {
    final requested = initialPath == null ? '' : normalizePath(initialPath);
    _landingPath = _landingFor();
    // A path in the URL is what the user asked for; only a bare /files falls
    // back to where this account starts.
    final normalized = requested.isEmpty ? _landingPath : requested;

    _archiveContext = null;
    _routeFailure = null;
    _clearSearchState();
    _fileTags.clearFilters();
    _tagFilterFuture = null;
    _currentPath = normalized;
    // Only a requested path can name a file. The landing path is a folder, so
    // resolving it would cost a stat call that can only answer "directory".
    _pendingFileOpen = requested.isEmpty ? null : requested;
    _cachedFiles = FileBrowserCache.instance.get(normalized);
  }

  /// The column picker changed the list's columns: the bar and the listing
  /// both read them.
  void _onFileListColumnsChanged() {
    if (mounted) {
      setState(() {});
    }
  }

  /// Points [_landingPath] at whoever is signed in now, taking the open
  /// folder along when it was the landing. Answers whether the folder moved.
  bool _followLanding() {
    final landing = _landingFor();
    if (landing == _landingPath) return false;
    final wasAtLanding = _currentPath == _landingPath;
    _landingPath = landing;
    if (!wasAtLanding) return false;
    _currentPath = landing;
    _cachedFiles = FileBrowserCache.instance.get(landing);
    return true;
  }

  /// The admin flag can still change after the first listing: a sign-in on
  /// another device promotes this account, or `/auth/status` failed at mount
  /// and a retry answers. Move to the landing the account should have, as
  /// long as the user has not navigated since. The first answer is
  /// [refresh]'s to apply, so the folder is listed once (#3211).
  void _onAdminFlagChanged() {
    if (!mounted || _awaitingAccount) {
      return;
    }
    setState(() {
      if (_followLanding()) {
        _syncTreeConfig();
        _reloadFiles();
      }
    });
  }

  /// Granted app ids changed live: rebuild so cross-app controls follow (#4119).
  void _onAppsChanged() {
    if (mounted) {
      setState(() {});
    }
  }

  /// A different Quark is a different tree: whatever folder was open belongs
  /// to the last one, so start over at this one's landing folder (#2230).
  void _onActiveHostChanged() {
    if (!mounted) {
      return;
    }
    // The listing is reissued here rather than left to the refresh, which
    // drops the call while one for the old Quark is still in flight.
    setState(() {
      _applyIncomingRoutePath(null);
      _syncTreeConfig();
      _fileTree.resetForHostChange();
      _reloadFiles();
    });
    manualRefresh();
  }

  @override
  void initState() {
    // Apply deep-link initial path before AutoRefreshMixin triggers the first load.
    _applyIncomingRoutePath(widget.initialPath);
    _syncTreeConfig();
    if (_cachedFiles != null) {
      _fileTree.syncRootFiles(_currentPath, _cachedFiles!);
    }
    // Only a bare /files opens at the landing; a path in the URL needs no
    // answer to be listed.
    _awaitingAccount = _pendingFileOpen == null;
    super
        .initState(); // AutoRefreshMixin.initState handles timer + initial load
    // A cold launch may still be reading the last listing off disk; show it
    // once it is in, unless the Quark has answered first (#1781).
    unawaited(
      FileBrowserCache.instance.hydrate().then((_) {
        if (!mounted || _cachedFiles != null) return;
        final kept = FileBrowserCache.instance.get(_currentPath);
        if (kept != null) {
          setState(() => _cachedFiles = kept);
          _fileTree.syncRootFiles(_currentPath, kept);
        }
      }),
    );
    _fileBrowserScrollController.addListener(_onScroll);
    AppSettings.instance.isAdmin.addListener(_onAdminFlagChanged);
    AppSettings.instance.apps.addListener(_onAppsChanged);
    AppSettings.instance.activeHostNotifier.addListener(_onActiveHostChanged);
    AppSettings.instance.fileListColumns.addListener(_onFileListColumnsChanged);
    EventsService.instance.start();
    // If the deep-link URL pointed at a file, open its editor after the first
    // frame so the folder content is loaded beneath it.
    if (_pendingFileOpen != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final pending = _pendingFileOpen;
        _pendingFileOpen = null;
        if (pending != null && mounted) {
          _openPendingFile(pending);
        }
      });
    }
    // A change in the open folder refreshes, and so does a reconnect, since
    // whatever changed while the socket was down sent no event we saw. Our
    // own upload does not: every file publishes an event, each refresh would
    // compete with the upload for the few connections a browser allows per
    // host, and the batch refreshes once when it drains.
    _events = FileBrowserEventsController(
      currentFolder: () => _currentPath,
      isBusy: () => UploadManager.instance.isUploading,
      onRefresh: manualRefresh,
    );
    _tagEventSub = EventsService.instance.events.listen((event) {
      if (event.kind == 'photo_tags_changed') {
        unawaited(_onTagsChangedRemotely());
      }
    });

    UploadManager.instance.addListener(_onUploadProgress);
    // The queue outlives this page, but the question it has to ask needs a
    // screen. Whichever file browser is open answers it; with none open, the
    // Quark's refusal stands and the file is reported as failed.
    UploadManager.instance.conflictResolver = _askAboutNameClash;
    _uploadResultSub = UploadManager.instance.results.listen((result) {
      if (!mounted) {
        return;
      }
      _refreshFileState();
      showMessage(
        context,
        _uploadReport(result),
        duration: result.hadFailures || result.endedEarly
            ? const Duration(seconds: 10)
            : null,
      );
    });
    // Assigned directly rather than through _onUploadProgress: this runs
    // during initState, where there is no build to schedule yet, and a page
    // opened mid-upload would otherwise call setState before its first frame.
    _isUploading = UploadManager.instance.isUploading;
    _uploadTotal = UploadManager.instance.total;
    _uploadCompleted = UploadManager.instance.completed;
  }

  /// Asks what to do about an upload whose name the Quark already has.
  ///
  /// Keeping both lands it under a free name; replacing overwrites the file
  /// that is there, which needs write access and leaves its owner as it was.
  Future<UploadConflictAnswer> _askAboutNameClash(
    String fileName, {
    required bool offerApplyToAll,
  }) async {
    if (!mounted) {
      return const UploadConflictAnswer(choice: null);
    }
    return showUploadConflictDialog(
      context,
      fileName,
      offerApplyToAll: offerApplyToAll,
    );
  }

  /// What to tell the user once a batch is over.
  ///
  /// A failure gets named, not just counted: "12 failed" leaves them guessing,
  /// and the reason is the difference between retrying and giving up.
  String _uploadReport(UploadBatchResult result) {
    final note = result.note;
    final suffix = note == null ? '' : ' — $note';

    if (result.cancelled) {
      final skipped = result.skipped > 0 ? ', ${result.skipped} skipped' : '';
      return 'Upload cancelled — ${result.succeeded} of ${result.total} '
          'uploaded$skipped';
    }

    if (result.stoppedEarly) {
      return 'Upload stopped after $kMaxConsecutiveUploadFailures failures in '
              'a row — ${result.succeeded} of ${result.total} uploaded, '
              '${result.skipped} not attempted. ${result.firstError ?? ''}'
          .trim();
    }

    final declined = result.declined > 0
        ? ', ${result.declined} not uploaded'
        : '';

    if (result.hadFailures) {
      final reason = result.firstError;
      return 'Uploaded ${result.succeeded} of ${result.total} '
          '(${result.failed} failed)$declined$suffix'
          '${reason == null ? '' : '. $reason'}';
    }

    if (result.declined > 0) {
      return 'Uploaded ${result.succeeded} of ${result.total}$declined$suffix';
    }

    return 'Uploaded ${result.total} files$suffix';
  }

  /// Mirrors the manager's progress into this page's state.
  ///
  /// The page renders an upload it does not own, so it may well be showing one
  /// that a different folder started — which is the point.
  void _onUploadProgress() {
    if (!mounted) {
      return;
    }
    final manager = UploadManager.instance;
    if (manager.isUploading == _isUploading &&
        manager.total == _uploadTotal &&
        manager.completed == _uploadCompleted) {
      return;
    }
    setState(() {
      _isUploading = manager.isUploading;
      _uploadTotal = manager.total;
      _uploadCompleted = manager.completed;
    });
  }

  @override
  void didUpdateWidget(covariant FileBrowserPage oldWidget) {
    super.didUpdateWidget(oldWidget);

    final oldPath = normalizePath(oldWidget.initialPath ?? '');
    final newPath = normalizePath(widget.initialPath ?? '');
    if (oldPath == newPath && oldWidget.deviceSerial == widget.deviceSerial) {
      return;
    }

    setState(() {
      _applyIncomingRoutePath(widget.initialPath);
      _activeDevicePaths = _urlDrive(_allDevices) ?? _activeDevicePaths;
      _syncTreeConfig();
      if (_cachedFiles != null) {
        _fileTree.syncRootFiles(_currentPath, _cachedFiles!);
      }
      _reloadFiles();
    });

    if (_pendingFileOpen != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final pending = _pendingFileOpen;
        _pendingFileOpen = null;
        if (pending != null && mounted) {
          _openPendingFile(pending);
        }
      });
    }
  }

  @override
  Future<void> refresh() async {
    // Deliberately not gated on UploadManager.isUploading. Gating it here made
    // the reload button dead for the rest of the session if an upload ever
    // failed to finish, and refreshing was never the expensive half: what
    // stalled a folder upload was a refresh per uploaded file, triggered by
    // our own server events, and that is guarded where it starts — in the
    // event listener in initState. A refresh the user asked for, or one every
    // fifteen seconds, is two requests, not two per file.
    _noHostSelected = AppSettings.instance.activeHost == null;
    if (_noHostSelected) {
      setState(() {
        // No Quark, no account to wait for: the connect form lists the
        // landing once there is one.
        _awaitingAccount = false;
        _filesFuture = Future.value(const <FileNode>[]);
      });
      return;
    }
    // Health is much slower than the listing and only feeds the footer, so it
    // lands on its own rather than holding up the files (#2189). The shared
    // roots only decide whether one shortcut is offered, so they land on their
    // own too.
    unawaited(_loadHealth());
    unawaited(_loadSharedRoots());
    // The account is settled alongside the devices, so holding the first
    // listing for it costs nothing the devices were not costing already.
    final (_, accountError) = await (
      _loadDevices(),
      _awaitingAccount ? _controller.settleAccount() : Future.value(),
    ).wait;
    if (!mounted) return;
    setState(() {
      if (_awaitingAccount) {
        _awaitingAccount = false;
        _followLanding();
      }
      _syncTreeConfig();
      if (_cachedFiles != null) {
        _fileTree.syncRootFiles(_currentPath, _cachedFiles!);
      }
      // Refetch the strips in place so they don't blink (#2080, #2446).
      _landingStripsRefreshToken++;
      _reloadFiles();
    });
    if (_viewMode == FileBrowserViewMode.tree && _archiveContext == null) {
      unawaited(_fileTree.refreshExpandedFolders());
    }
    // The member landing stands in, and the flag is retried on its own.
    if (accountError != null) {
      showMessage(context, Errors.message(accountError, 'check your account'));
    }
    // `_reloadFiles` may issue nothing while a deep link is still resolving.
    // Awaiting the sentinel would hang the refresh, and with it the mixin's
    // in-flight flag, for the rest of the session.
    if (!identical(_filesFuture, _notLoaded)) await _filesFuture;
  }

  /// Feeds the storage footer until the device list has loaded, and whenever
  /// it cannot (#2895). A failure keeps the last reading (or the
  /// placeholder, before the first one) rather than surfacing an error.
  Future<void> _loadHealth() async {
    try {
      final health = await HealthService.getHealth();
      if (!mounted) return;
      setState(() => _health = health);
    } catch (e) {
      debugPrint('[file_browser_page.dart] Failed to load health: $e');
    }
  }

  Future<void> _loadDevices() async {
    if (AppSettings.instance.activeHost == null) return;
    try {
      final devices = await StorageService.listDevices();
      if (!mounted) return;
      setState(() {
        _allDevices = devices;
        // Preserve existing selection if devices haven't changed;
        // otherwise select all.
        final newPaths = devices.map((d) => d.devicePath).toSet();
        if (!newPaths.containsAll(_activeDevicePaths) ||
            _activeDevicePaths.isEmpty) {
          _activeDevicePaths = _urlDrive(devices) ?? newPaths;
        }
        _syncTreeConfig();
      });
    } catch (e) {
      debugPrint('[file_browser_page.dart] Failed to load devices: $e');
    }
  }

  /// The device selection for the drive the URL names, or null when it names
  /// none or none of [devices] is that drive.
  Set<String>? _urlDrive(List<StorageDevice> devices) {
    if (widget.deviceSerial.isEmpty) return null;
    final drive = devices
        .where((d) => d.serial == widget.deviceSerial)
        .firstOrNull;
    return drive == null ? null : {drive.devicePath};
  }

  /// The `serial` filter for the selected device chips; null for all.
  List<String>? _serialsForActiveDevices() =>
      FileBrowserController.serialFilter(_allDevices, _activeDevicePaths);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Every viewer and editor opens as a route on top of this page, and the
    // scroll listener — the only thing that flips [_fabVisible] — cannot fire
    // while that route is up. secondaryAnimation is the notification that this
    // page has been covered and uncovered again (#1811).
    final covered = ModalRoute.of(context)?.secondaryAnimation;
    if (identical(covered, _coveredAnimation)) {
      return;
    }
    _coveredAnimation?.removeStatusListener(_onCoveredChanged);
    _coveredAnimation = covered?..addStatusListener(_onCoveredChanged);
  }

  void _onCoveredChanged(AnimationStatus status) {
    if (status == AnimationStatus.dismissed) {
      _resetFabVisibility();
    }
  }

  @override
  void dispose() {
    _coveredAnimation?.removeStatusListener(_onCoveredChanged);
    _events.dispose();
    _tagEventSub?.cancel();
    _fileTags.dispose();
    _uploadResultSub?.cancel();
    // Detaching only stops us watching — the upload itself keeps running.
    UploadManager.instance.removeListener(_onUploadProgress);
    if (UploadManager.instance.conflictResolver == _askAboutNameClash) {
      UploadManager.instance.conflictResolver = null;
    }
    _folderDragExitTimer?.cancel();
    AppSettings.instance.isAdmin.removeListener(_onAdminFlagChanged);
    AppSettings.instance.apps.removeListener(_onAppsChanged);
    AppSettings.instance.activeHostNotifier.removeListener(
      _onActiveHostChanged,
    );
    AppSettings.instance.fileListColumns.removeListener(
      _onFileListColumnsChanged,
    );
    _treeSidebar.dispose();
    _fileTree.dispose();
    _fileBrowserScrollController.dispose();
    super.dispose();
  }

  void _reloadFiles() {
    _noHostSelected = AppSettings.instance.activeHost == null;
    if (_noHostSelected) {
      _filesFuture = Future.value(const <FileNode>[]);
      return;
    }
    // [refresh] lists the landing once the account settles.
    if (_awaitingAccount) return;

    // Deep-linking to a file used to list the file itself as a directory —
    // `GET /files?rootDir=sheet.qsheet` — which 404s. Not once, either: this
    // page stays mounted under the pushed editor with `_currentPath` still on
    // the file, and AutoRefreshMixin's timer reissued the doomed request every
    // refresh interval for as long as the sheet was open. Leave the listing to
    // `_openPendingFileInner`, which stats the path and knows what it is.
    //
    // Whether `_currentPath` itself is listed is decided by exact state, never
    // a guess about the name — a folder called `My.Folder` is listed normally.
    // Two flags cover consecutive windows: `_pendingFileOpen` from mount
    // until the open is dispatched, and `_handlingPendingFile` across the
    // `statFile` await.
    //
    // While the stat is in flight, a path that looks like a file shows the
    // folder it sits in rather than nothing (#1564). The name only picks that
    // placeholder. A folder route gets none: listing its parent would flash
    // the folder the user just left.
    final resolving = _pendingFileOpen != null || _handlingPendingFile;
    if (resolving && !isLikelyFilePath(_currentPath)) {
      return;
    }
    final listPath = resolving ? parentPath(_currentPath) : _currentPath;

    if (_fileTags.hasFilter) {
      _reloadTagFilter();
      return;
    }

    final generation = ++_generation;
    final serials = _serialsForActiveDevices();
    final archive = _archiveContext;

    Future<List<FileNode>> fetchFuture;
    if (archive != null) {
      fetchFuture = FilesService.listArchiveEntries(
        archive.archivePath,
        subPath: archive.subPath,
        serial: serialOrNull(archive.archiveSerial),
      );
    } else {
      fetchFuture = _controller.fetchFiles(listPath, serials: serials);
    }

    _filesFuture = fetchFuture.then(
      (files) {
        if (mounted && _generation == generation) {
          setState(() {
            _cachedFiles = files;
            _allCurrentFiles = files;
          });
          // Cache the listing so rebuilt pages (from context.go navigation) can
          // display it instantly while a fresh fetch is in flight.
          if (archive == null) {
            FileBrowserCache.instance.put(listPath, files);
            _fileTree.syncRootFiles(listPath, files);
          }
        }
        return files;
      },
      onError: (Object error, StackTrace stackTrace) {
        if (mounted && _generation == generation && archive == null) {
          _fileTree.syncRootError(listPath, error);
        }
        Error.throwWithStackTrace(error, stackTrace);
      },
    );
  }

  Future<void> _refreshFileState() => manualRefresh();

  // Multi-select / batch delete (#986).

  void _onSelectionChanged(FileNode node) {
    setState(() {
      if (_selectedPaths.contains(node.apiPath)) {
        _selectedPaths.remove(node.apiPath);
      } else {
        _selectedPaths.add(node.apiPath);
      }
    });
  }

  void _exitSelectionMode() {
    setState(() {
      _selectionMode = false;
      _selectedPaths.clear();
    });
  }

  void _selectAll() {
    setState(() {
      _selectedPaths
        ..clear()
        ..addAll(_allCurrentFiles.map((n) => n.apiPath));
    });
  }

  Future<void> _deleteSelected() async {
    if (_selectedPaths.isEmpty) return;
    final nodes = _allCurrentFiles
        .where((n) => _selectedPaths.contains(n.apiPath))
        .toList();
    if (nodes.isEmpty) return;

    final confirmed = await confirmDelete(
      context,
      nodes.length == 1 ? nodes.single.name : '${nodes.length} items',
      count: nodes.length,
    );
    if (confirmed != true || !mounted) return;

    // Optimistic removal.
    final snapshot = _cachedFiles;
    setState(() {
      if (_cachedFiles != null) {
        _cachedFiles = _cachedFiles!
            .where((n) => !_selectedPaths.contains(n.apiPath))
            .toList();
        FileBrowserCache.instance.put(_currentPath, _cachedFiles!);
      }
    });
    _exitSelectionMode();

    try {
      await _controller.deleteNodes(nodes: nodes);
      if (mounted) {
        showMessage(
          context,
          'Deleted ${nodes.length} item${nodes.length == 1 ? "" : "s"}',
        );
      }
    } catch (e) {
      if (!mounted) return;
      if (snapshot != null) setState(() => _cachedFiles = snapshot);
      showMessage(
        context,
        Errors.message(
          e,
          nodes.length == 1 ? 'delete the item' : 'delete the items',
        ),
      );
    }
  }

  /// Moves the selection into a folder or onto a device. Cancel leaves the
  /// selection as it was. Selection mode ends only when every selected item
  /// moved (#3989).
  Future<void> _onTagsChangedRemotely() async {
    if (!_fileTags.hasLoaded && !_fileTags.hasFilter) return;
    await _fileTags.load();
    if (!mounted) return;
    if (_fileTags.hasFilter) {
      setState(_reloadTagFilter);
    } else if (_tagFilterFuture != null) {
      setState(() {
        _tagFilterFuture = null;
        _reloadFiles();
      });
    }
  }

  void _reloadTagFilter() {
    if (!_fileTags.hasFilter) {
      _tagFilterFuture = null;
      _reloadFiles();
      return;
    }
    final generation = ++_tagFilterGeneration;
    final serials = _serialsForActiveDevices();
    _tagFilterFuture = _fileTags.listMatchingFiles(serials: serials).then((
      files,
    ) {
      if (mounted && _tagFilterGeneration == generation) {
        setState(() => _allCurrentFiles = files);
      }
      return files;
    });
  }

  void _handleTagFilterChanged() {
    if (!mounted) return;
    if (_fileTags.hasFilter) {
      setState(() {
        _clearSearchState();
        _reloadTagFilter();
      });
    } else {
      setState(() {
        _tagFilterFuture = null;
        _reloadFiles();
      });
    }
  }

  Future<void> _openTagFilterSheet() => FileTagFilterSheet.show(
    context,
    controller: _fileTags,
    onFilterChanged: _handleTagFilterChanged,
    onManageTags: _openManageTagsSheet,
  );

  Future<void> _openManageTagsSheet() => FileTagsManageSheet.show(
    context,
    controller: _fileTags,
    onChanged: _handleTagFilterChanged,
  );

  Future<void> _tagSelected() async {
    if (_selectedPaths.isEmpty) return;
    final nodes = _allCurrentFiles
        .where((node) => _selectedPaths.contains(node.apiPath))
        .toList();
    if (nodes.isEmpty) return;
    final changed = await FileTagSheet.show(
      context,
      controller: _fileTags,
      files: [
        for (final node in nodes)
          (serial: node.deviceSerial, relPath: node.apiPath),
      ],
    );
    if (changed && mounted && _fileTags.hasFilter) {
      setState(_reloadTagFilter);
    }
  }

  Future<void> _moveSelected() async {
    if (_movingSelection || _selectedPaths.isEmpty) return;
    final nodes = _allCurrentFiles
        .where((node) => _selectedPaths.contains(node.apiPath))
        .toList();
    if (nodes.isEmpty) return;
    _movingSelection = true;
    try {
      final outcome = await _controller.moveSelection(
        context: context,
        nodes: nodes,
        devices: _allDevices,
        isAdmin: AppSettings.instance.isAdmin.value,
      );
      if (!mounted || outcome == null) return;
      if (outcome.moved > 0) unawaited(_refreshFileState());
      if (outcome.message.isNotEmpty) showMessage(context, outcome.message);
      if (outcome.leaveSelection) {
        _exitSelectionMode();
      } else {
        setState(() => _selectedPaths.removeAll(outcome.movedPaths));
      }
    } finally {
      _movingSelection = false;
    }
  }

  /// Immediately remove a node from the displayed list.
  /// If the server call fails, [_refreshFileState] will reconcile.
  void _optimisticRemove(FileNode node) {
    _fileTree.removeNodeOptimistically(node);
    final current = _cachedFiles;
    if (current == null) return;
    final updated = current.where((n) => n.apiPath != node.apiPath).toList();
    setState(() {
      _cachedFiles = updated;
    });
    FileBrowserCache.instance.put(_currentPath, updated);
  }

  /// Immediately add a placeholder folder to the displayed list.
  void _optimisticAddFolder(String folderName) {
    final current = _cachedFiles;
    _fileTree.addFolderOptimistically(
      _currentPath,
      folderName,
      template: current?.firstOrNull,
    );
    if (current == null) return;
    final placeholder = FileNode(
      name: folderName,
      size: 0,
      isDir: true,
      deviceName: current.isNotEmpty ? current.first.deviceName : '',
      devicePath: current.isNotEmpty ? current.first.devicePath : '',
      deviceSerial: current.isNotEmpty ? current.first.deviceSerial : '',
      dirPath: _currentPath.isEmpty
          ? '$folderName/'
          : '$_currentPath/$folderName/',
    );
    setState(() {
      _cachedFiles = [...current, placeholder];
    });
  }

  /// Uploads [pending] under [uploadPath], one request per directory.
  ///
  /// Structure travels through the nested upload route's rootDir, never
  /// through the multipart filename — the backend drops directories there on
  /// purpose as traversal protection, so a nested filename would silently
  /// flatten (the same collision as #1603).
  /// What the user should be told about a cap, once the upload is over.
  ///
  /// Not a prompt: they asked to upload a folder, so upload the folder. A cap
  /// is worth reporting, but not worth standing in the way first.
  String? _capNote(DropFlattenResult flattened) {
    if (flattened.truncated) {
      return 'Stopped at the first $kMaxUploadFiles files';
    }
    if (flattened.skippedTooDeep > 0) {
      return 'Skipped ${flattened.skippedTooDeep} folders nested deeper '
          'than $kMaxUploadDepth levels';
    }
    return null;
  }

  Future<void> _uploadPendingFiles(
    List<PendingUpload> pending,
    String uploadPath, {
    String? note,
    bool chooseDevice = false,
  }) async {
    if (pending.isEmpty) {
      return;
    }

    final serial = await _destinationSerial(
      'upload your files',
      chooseDevice: chooseDevice,
    );
    if (serial == null) return;

    // Handed off rather than run here: an upload outlives the folder the user
    // started it from, so it cannot be owned by this State. Progress arrives
    // back through the listener wired up in initState.
    UploadManager.instance.enqueue(
      uploads: pending,
      uploadPath: uploadPath,
      serial: serialOrNull(serial),
      note: note,
    );
  }

  /// The serial of the one device the view is filtered to, or null when it
  /// shows every device.
  String? _viewedSerial() {
    if (_allDevices.length < 2 || _activeDevicePaths.length != 1) return null;
    return _allDevices
        .where((d) => d.devicePath == _activeDevicePaths.single)
        .firstOrNull
        ?.serial;
  }

  /// The serial of the device an upload or a new folder goes to — `''` for
  /// built-in storage — or null when there is none: the user dismissed the
  /// picker, or the devices could not be listed and a message says it
  /// "Couldn't [action]" (#3191). [chooseDevice] asks even when there is a
  /// default storage device (#3194).
  Future<String?> _destinationSerial(
    String action, {
    bool chooseDevice = false,
  }) async {
    try {
      return await resolveUploadSerial(
        pick: (targets, initial, notice) async => mounted
            ? showDeviceUploadPicker(
                context,
                targets,
                initial: initial,
                notice: notice,
              )
            : null,
        viewedSerial: _viewedSerial(),
        chooseDevice: chooseDevice,
      );
    } catch (e) {
      debugPrint('[file_browser_page.dart] Failed to list devices: $e');
      if (mounted) showMessage(context, Errors.message(e, action));
      return null;
    }
  }

  Future<void> _handleUploadFolderPressed({bool chooseDevice = false}) async {
    if (_isUploading) {
      return;
    }

    try {
      final uploads = await _controller.pickUploadFolder();
      if (uploads.isEmpty) {
        return;
      }

      await _uploadPendingFiles(
        uploads,
        _currentPath,
        note: uploads.length >= kMaxUploadFiles
            ? 'Stopped at the first $kMaxUploadFiles files'
            : null,
        chooseDevice: chooseDevice,
      );
    } on MissingPluginException {
      if (!mounted) {
        return;
      }

      showMessage(
        context,
        'File picker plugin not available. Fully restart the app.',
      );
    } catch (e) {
      debugPrint('[file_browser_page.dart] Folder upload failed: $e');
      if (mounted) {
        showMessage(context, Errors.message(e, 'read the selected folder'));
      }
    }
  }

  Future<void> _handleUploadPhotosPressed({bool chooseDevice = false}) async {
    if (_isUploading) {
      return;
    }

    try {
      final selectedFiles = await _controller.pickUploadPhotos();
      if (selectedFiles.isEmpty) {
        return;
      }

      await _uploadPendingFiles(
        selectedFiles,
        _currentPath,
        chooseDevice: chooseDevice,
      );
    } on MissingPluginException {
      if (!mounted) {
        return;
      }

      showMessage(
        context,
        'File picker plugin not available. Fully restart the app.',
      );
    }
  }

  Future<void> _handleUploadPressed({bool chooseDevice = false}) async {
    if (_isUploading) {
      return;
    }

    try {
      final selectedFiles = await _controller.pickUploadFiles();
      if (selectedFiles.isEmpty) {
        return;
      }

      await _uploadPendingFiles(
        selectedFiles,
        _currentPath,
        chooseDevice: chooseDevice,
      );
    } on MissingPluginException {
      if (!mounted) {
        return;
      }

      showMessage(
        context,
        'File picker plugin not available. Fully restart the app.',
      );
    }
  }

  Future<void> _handleDroppedItems({
    required List<DropItem> droppedItems,
    required String uploadPath,
  }) async {
    // Drag-and-drop upload is currently web-only. The desktop_drop package
    // supports native desktop platforms too — native support can be enabled
    // here in a follow-up once it's been validated on macOS/Linux/Windows.
    if (!kIsWeb || droppedItems.isEmpty || _isUploading) {
      return;
    }

    try {
      // A dropped folder arrives as DropItemDirectory, a sibling of
      // DropItemFile rather than a subtype, with its contents in .children.
      // Walking into it is the difference between uploading a folder and
      // reporting "No files to upload" while holding the files (#1614).
      final flattened = flattenDroppedItems(
        droppedItems,
        buildUpload: (file, name) async {
          // Reached only below the chunking threshold. Above it the file goes
          // out slice by slice through the chunk source and is never read
          // whole (#1629).
          final bytes = await readDroppedFileBytes(file);
          if (bytes == null || bytes.isEmpty) {
            return null;
          }
          return _controller.multipartFileFromBytes(
            bytes: bytes,
            filename: name,
          );
        },
        openChunkSource: openDroppedFileChunkSource,
        renderThumbnail: renderDroppedFileThumbnail,
      );

      if (flattened.uploads.isEmpty) {
        showMessage(context, 'No files to upload');
        return;
      }

      await _uploadPendingFiles(
        flattened.uploads,
        uploadPath,
        note: _capNote(flattened),
      );
    } catch (e) {
      debugPrint('[file_browser_page.dart] Error in catch block: $e');
      if (mounted) {
        showMessage(context, Errors.message(e, 'read the dropped files'));
      }
    }
  }

  Future<void> _handleDropToCurrentFolder(DropDoneDetails details) {
    return _handleDroppedItems(
      droppedItems: details.files,
      uploadPath: _currentPath,
    );
  }

  Future<void> _handleDropToFolder(
    List<DropItem> droppedItems,
    String folderPath,
  ) {
    return _handleDroppedItems(
      droppedItems: droppedItems,
      uploadPath: folderPath,
    );
  }

  void _handleFolderDragEnter() {
    _folderDragExitTimer?.cancel();

    if (!mounted || _isHoveringFolderDropTarget) {
      return;
    }
    setStateSafely(() {
      // Only the folder-hover flag changes here. _isWebDragging tracks whether
      // the drag is anywhere over the page, and the page overlay is already
      // hidden while _isHoveringFolderDropTarget is set. Clearing it here
      // stranded it: a folder row sits inside the page's DropTarget, so the
      // pointer never leaves that target, onDragEntered never fires again, and
      // the page-level highlight stayed dead for the rest of the drag.
      _isHoveringFolderDropTarget = true;
    });
  }

  void _handleFolderDragExit() {
    _folderDragExitTimer?.cancel();
    _folderDragExitTimer = Timer(
      const Duration(
        milliseconds: FileBrowserDragConfig.folderHoverExitDebounceMs,
      ),
      () {
        if (!mounted || !_isHoveringFolderDropTarget) {
          return;
        }
        setStateSafely(() {
          _isHoveringFolderDropTarget = false;
        });
      },
    );
  }

  void _maybeAutoScrollDuringDrag(double localDy) {
    if (!_fileBrowserScrollController.hasClients) {
      return;
    }

    final viewportHeight = _dropRegionKey.currentContext?.size?.height;
    if (viewportHeight == null || viewportHeight <= 0) {
      return;
    }

    const edgeActivation = FileBrowserDragConfig.autoScrollEdgeActivationPx;
    const baseDelta = FileBrowserDragConfig.autoScrollBaseDeltaPx;
    const maxExtraDelta = FileBrowserDragConfig.autoScrollMaxExtraDeltaPx;

    double delta = 0;
    if (localDy < edgeActivation) {
      final strength = ((edgeActivation - localDy) / edgeActivation).clamp(
        0.0,
        1.0,
      );
      delta = -(baseDelta + maxExtraDelta * strength);
    } else if (localDy > viewportHeight - edgeActivation) {
      final strength =
          ((localDy - (viewportHeight - edgeActivation)) / edgeActivation)
              .clamp(0.0, 1.0);
      delta = baseDelta + maxExtraDelta * strength;
    }

    if (delta == 0) {
      return;
    }

    final position = _fileBrowserScrollController.position;
    final targetOffset = (position.pixels + delta).clamp(
      position.minScrollExtent,
      position.maxScrollExtent,
    );
    if (targetOffset == position.pixels) {
      return;
    }

    _fileBrowserScrollController.jumpTo(targetOffset);
  }

  Future<void> _handleCreateFolderPressed({bool chooseDevice = false}) async {
    if (_isCreatingFolder) {
      return;
    }

    final folderName = await _controller.promptFolderName(context);
    if (folderName == null) {
      return;
    }

    // The same destination an upload from here would take (#3191).
    final serial = await _destinationSerial(
      'create the folder',
      chooseDevice: chooseDevice,
    );
    if (serial == null) {
      return;
    }

    final snapshot = _cachedFiles;
    setState(() {
      _isCreatingFolder = true;
    });

    // Optimistically show the new folder immediately
    _optimisticAddFolder(folderName);

    try {
      await _controller.createFolder(
        currentPath: _currentPath,
        folderName: folderName,
        serial: serialOrNull(serial),
      );

      if (!mounted) {
        return;
      }

      showMessage(context, 'Created folder $folderName');
      // Belt-and-suspenders: refresh after a short delay in case the WebSocket
      // event is missed (dropped connection, buffering, etc.).
      Future.delayed(const Duration(seconds: 3), () {
        if (mounted) _refreshFileState();
      });
    } catch (e) {
      debugPrint('[file_browser_page.dart] Error in catch block: $e');
      if (!mounted) {
        return;
      }

      // Roll back optimistic folder
      if (snapshot != null) setState(() => _cachedFiles = snapshot);

      showMessage(context, Errors.message(e, 'create the folder'));
    } finally {
      if (mounted) {
        setState(() {
          _isCreatingFolder = false;
        });
      }
    }
  }

  /// Records a voice memo into the folder being viewed (#4930). The upload
  /// event refreshes every open listing; this one refreshes now.
  Future<void> _handleRecordPressed() async {
    final saved = await showVoiceMemoSheet(context, folder: _currentPath);
    if (saved == null || !mounted) return;
    showMessage(context, 'Saved ${saved.split('/').last}');
    _refreshFileState();
  }

  Future<void> _handleNewFilePressed() async {
    final fileName = await showNewFileDialog(context);
    if (fileName == null || !mounted) return;

    try {
      final kind = fileKindForName(fileName);
      final emptyContent = switch (kind) {
        FileKind.qsheet =>
          '{"tabs":[{"name":"Sheet 1","data":{"columns":[],"rows":[]}}]}',
        FileKind.qdoc => '{"ops":[{"insert":"\\n"}]}',
        FileKind.qslide => QslideCodec.encode(
          SlidesService.newPresentation(
            fileNameWithoutExtension(fileName, SlidesService.extension),
          ),
        ),
        _ => '',
      };
      final bytes = utf8.encode(emptyContent);

      await FilesService.uploadBytes(_currentPath, fileName, bytes);

      if (!mounted) return;

      showMessage(context, 'Created $fileName');

      final filePath = _currentPath.isEmpty
          ? fileName
          : '$_currentPath/$fileName';

      // Open the editor for the kinds we can edit; otherwise just refresh
      // the listing.
      _refreshFileState();
      if (!FileBrowserView.isCompactWidth(context) &&
          _viewMode == FileBrowserViewMode.tree) {
        _selectTreeFilePath(filePath, '');
        return;
      }
      switch (kind) {
        case FileKind.qdoc || FileKind.qsheet || FileKind.qslide:
          _openResolvedFile(filePath, kind, justCreated: true);
        case FileKind.text || FileKind.code:
          _goToEditor(filePath, AppRoutes.plaintextEditorPath(filePath));
        default:
          break;
      }
    } catch (e) {
      if (!mounted) return;
      showMessage(context, Errors.upload(e, 'create the file'));
    }
  }

  Future<void> _handleFileMenuAction(
    FileNode node,
    FileMenuAction action,
  ) async {
    // When inside an archive, handle download specially via the archive endpoint.
    if (_archiveContext != null && action == FileMenuAction.download) {
      try {
        final archive = _archiveContext!;
        final entryPath = archive.subPath.isEmpty
            ? node.name
            : '${archive.subPath}/${node.name}';
        final message = await _controller.saveArchiveEntry(
          archive.archivePath,
          entryPath,
          name: node.name,
          serial: serialOrNull(archive.archiveSerial),
        );
        if (mounted && message != null) showMessage(context, message);
      } catch (e) {
        if (mounted) {
          showMessage(
            context,
            _controller.failureMessage(FileMenuAction.download, e),
          );
        }
      }
      return;
    }

    // Snapshot the pre-mutation cache for rollback on failure
    final snapshot = _cachedFiles;
    try {
      // Tags: open personal tag editor for this file or folder (#337).
      if (action == FileMenuAction.tags) {
        final changed = await FileTagSheet.show(
          context,
          controller: _fileTags,
          files: [(serial: node.deviceSerial, relPath: node.apiPath)],
        );
        if (changed && mounted && _fileTags.hasFilter) {
          setState(_reloadTagFilter);
        }
        return;
      }

      // Delete: confirm → optimistic remove → network call
      if (action == FileMenuAction.delete) {
        final shouldDelete = await confirmDelete(
          context,
          node.name.replaceAll(RegExp(r'/+$'), ''),
        );
        if (!mounted || shouldDelete != true) return;
        _optimisticRemove(node);
        await _controller.deleteNode(node: node);
        if (mounted) showMessage(context, 'Deleted');
        return;
      }

      final outcome = await _controller.handleFileAction(
        node: node,
        action: action,
        context: context,
        devices: _allDevices,
      );

      if (!mounted || outcome == null) {
        return;
      }

      if (action == FileMenuAction.moveRename) {
        if (outcome.shouldRefresh) {
          _refreshFileState();
        }
        return;
      }

      _applyOutcome(outcome);
    } catch (e) {
      debugPrint('[file_browser_page.dart] $action failed: $e');
      if (!mounted) {
        return;
      }

      // Roll back the optimistic update on failure
      if (snapshot != null) {
        setState(() => _cachedFiles = snapshot);
      }
      if (action == FileMenuAction.delete &&
          _viewMode == FileBrowserViewMode.tree) {
        unawaited(_fileTree.refreshExpandedFolders(includeRoot: true));
      }

      showMessage(context, _controller.failureMessage(action, e));
    }
  }

  void _applyOutcome(FileMenuActionOutcome outcome) {
    if (!mounted) {
      return;
    }

    if (outcome.shouldRefresh) {
      _refreshFileState();
    }

    showMessage(context, outcome.message);
  }

  // CSV → .qsheet conversion (#1019).

  /// Asks before converting [node] to a .qsheet beside it. [original] names
  /// what is left alone: "CSV file" or "workbook".
  Future<bool?> _confirmConvert(FileNode node, String original) =>
      confirmAction(
        context,
        title: 'Convert to .qsheet?',
        message:
            'Would you like to convert "${node.name}" to a Quark '
            'spreadsheet (.qsheet)?\n\nThe original $original will not be '
            'modified or deleted.',
        confirmLabel: 'Convert',
      );

  Future<void> _handleCsvOpen(FileNode node) async {
    if (!mounted) return;

    final confirm = await _confirmConvert(node, 'CSV file');

    if (confirm != true || !mounted) return;

    try {
      final bytes = await FilesService.downloadFileBytes(
        node.apiPath,
        serial: serialOrNull(node.deviceSerial),
        fileName: node.name,
      );
      if (!mounted) return;
      if (bytes == null || bytes.isEmpty) {
        showMessage(context, Errors.couldNot('read ${node.name}'));
        return;
      }

      // Parse CSV into a DataTable via DataSheetController.
      final csvText = utf8.decode(bytes);
      final table = dt.DataTable([]);
      final controller = DataSheetController.fromTable(table);
      controller.loadFromCsv(csvText);

      // Serialize to .qsheet JSON envelope.
      final qsheetJson = jsonEncode({
        'tabs': [
          {
            'name': node.name.replaceAll(
              RegExp(r'\.csv$', caseSensitive: false),
              '',
            ),
            'data': table.toJson(),
          },
        ],
      });
      controller.dispose();

      // Derive the new file name and upload it alongside the original.
      final baseName = node.name.replaceAll(
        RegExp(r'\.csv$', caseSensitive: false),
        '',
      );
      final qsheetName = '$baseName.qsheet';
      final folder = parentPath(node.apiPath);
      await FilesService.uploadBytes(
        folder,
        qsheetName,
        utf8.encode(qsheetJson),
        serial: serialOrNull(node.deviceSerial),
        overwrite: true,
      );
      if (!mounted) return;

      // Refresh the file list so the new .qsheet appears.
      _refreshFileState();

      // Open the new .qsheet through the canonical files route, or keep the
      // user in the right-hand split pane when tree view is active.
      final qsheetPath = folder.isEmpty ? qsheetName : '$folder/$qsheetName';
      if (!FileBrowserView.isCompactWidth(context) &&
          _viewMode == FileBrowserViewMode.tree) {
        _selectTreeFilePath(qsheetPath, node.deviceSerial);
      } else {
        _openResolvedFile(
          qsheetPath,
          FileKind.qsheet,
          serial: serialOrNull(node.deviceSerial),
        );
      }
    } catch (e) {
      if (!mounted) return;
      showMessage(context, Errors.message(e, 'convert the file'));
    }
  }

  // .xlsx → .qsheet conversion (#1741).

  /// The name the workbook at [node] converts to.
  static String _qsheetNameFor(FileNode node) {
    final stem = node.name.replaceAll(
      RegExp(r'\.xls[xm]$', caseSensitive: false),
      '',
    );
    return '$stem.qsheet';
  }

  Future<void> _handleXlsxOpen(FileNode node) async {
    if (!mounted) return;

    final confirm = await _confirmConvert(node, 'workbook');

    if (confirm != true || !mounted) return;
    await _convertXlsx(node, overwrite: false);
  }

  /// Converts the workbook on the Quark, which reads it in place rather than
  /// downloading it here: a workbook is as large as the user made it, and the
  /// browser has no reason to hold one.
  Future<void> _convertXlsx(FileNode node, {required bool overwrite}) async {
    try {
      final qsheetPath = await FilesService.convertXlsxToQsheet(
        node.apiPath,
        serial: serialOrNull(node.deviceSerial),
        overwrite: overwrite,
      );
      if (!mounted) return;

      // Refresh the file list so the new .qsheet appears, then open it through
      // the canonical files route or the embedded split pane.
      _refreshFileState();
      if (!FileBrowserView.isCompactWidth(context) &&
          _viewMode == FileBrowserViewMode.tree) {
        _selectTreeFilePath(qsheetPath, node.deviceSerial);
      } else {
        _openResolvedFile(
          qsheetPath,
          FileKind.qsheet,
          serial: serialOrNull(node.deviceSerial),
        );
      }
    } on ApiException catch (e) {
      if (!mounted) return;
      if (e.statusCode == 409 && !overwrite) {
        await _handleXlsxConflict(node);
        return;
      }
      showMessage(context, Errors.message(e, 'convert the file'));
    } catch (e) {
      if (!mounted) return;
      showMessage(context, Errors.message(e, 'convert the file'));
    }
  }

  /// A .qsheet of that name is already there. Converting again would throw
  /// away whatever the user has done to it, so they choose.
  Future<void> _handleXlsxConflict(FileNode node) async {
    if (!mounted) return;
    final qsheetName = _qsheetNameFor(node);

    final choice = await showDialog<_XlsxConflictChoice>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Spreadsheet already exists'),
        content: Text(
          '"$qsheetName" is already here. Open it, or replace it with a '
          'fresh conversion of "${node.name}"?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(_XlsxConflictChoice.cancel),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(_XlsxConflictChoice.replace),
            child: const Text('Replace'),
          ),
          FilledButton(
            onPressed: () =>
                Navigator.of(ctx).pop(_XlsxConflictChoice.openExisting),
            child: const Text('Open existing'),
          ),
        ],
      ),
    );

    if (!mounted) return;
    switch (choice) {
      case _XlsxConflictChoice.replace:
        await _convertXlsx(node, overwrite: true);
      case _XlsxConflictChoice.openExisting:
        _openSiblingQsheet(node, qsheetName);
      case _XlsxConflictChoice.cancel:
      case null:
        break;
    }
  }

  /// Opens the .qsheet sitting beside [node]'s workbook.
  void _openSiblingQsheet(FileNode node, String qsheetName) {
    final folder = parentPath(node.apiPath);
    final qsheetPath = folder.isEmpty ? qsheetName : '$folder/$qsheetName';
    if (!FileBrowserView.isCompactWidth(context) &&
        _viewMode == FileBrowserViewMode.tree) {
      _selectTreeFilePath(qsheetPath, node.deviceSerial);
      return;
    }
    _openResolvedFile(
      qsheetPath,
      FileKind.qsheet,
      serial: serialOrNull(node.deviceSerial),
    );
  }

  Future<void> _handleOpenNode(FileNode node) async {
    // A deep link is still resolving over the parent listing; its viewer is
    // about to land, and a second open would race it.
    if (_handlingPendingFile) return;

    if (node.isDir) {
      _openDirectory(node);
      return;
    }

    // An entry inside an archive has no stable URL, so it stays a push over
    // the browser. Giving it one needs a route shape of its own (#2328).
    if (_archiveContext != null) {
      await _openArchiveFile(node);
      return;
    }

    final kind = fileKindForName(node.name);
    // The file opens on the device it is listed on, which in a view of more
    // than one drive is not the first one selected (#3337).
    final serial = serialOrNull(node.deviceSerial);
    switch (kind) {
      // Navigate into archives as virtual directories.
      case FileKind.archive:
        _openArchive(node);
        return;
      // CSV — offer to convert to .qsheet when Sheets is granted (#1019, #4119).
      case FileKind.csv when AppSettings.instance.hasApp(AppId.sheets):
        return _handleCsvOpen(node);
      // Excel workbooks — offer to convert to .qsheet when Sheets is granted
      // (#1741, #4119).
      case FileKind.xlsx when AppSettings.instance.hasApp(AppId.sheets):
        return _handleXlsxOpen(node);
      default:
        break;
    }

    // Everything else: the listing already says what the file is, so open
    // its viewer now rather than routing to the file's URL and waiting on a
    // stat first (#1564).
    _openResolvedFile(node.apiPath, kind, serial: serial);
  }

  Future<void> _openArchiveFile(FileNode node) async {
    final archive = _archiveContext!;
    final entryPath = archive.subPath.isEmpty
        ? node.name
        : '${archive.subPath}/${node.name}';

    try {
      final kind = fileKindForName(node.name);
      final mayPreview = switch (kind) {
        FileKind.image ||
        FileKind.svg ||
        FileKind.text ||
        FileKind.code => true,
        _ => false,
      };
      if (!mayPreview) {
        // Nothing to preview, so stream it to disk instead of fetching the
        // whole entry into memory first (#2226).
        final message = await _controller.saveArchiveEntry(
          archive.archivePath,
          entryPath,
          name: node.name,
          serial: serialOrNull(archive.archiveSerial),
        );
        if (mounted && message != null) showMessage(context, message);
        return;
      }

      final entry = await FilesService.downloadArchiveFileBytes(
        archive.archivePath,
        entryPath,
        serial: serialOrNull(archive.archiveSerial),
        convertImages: true,
      );
      if (!mounted) return;
      final bytes = entry.bytes;

      // An image previews when Flutter decodes it itself or the Quark sent a
      // JPEG of it (#1851). Anything else — a RAW entry, or an older Quark
      // that ignored format=jpeg — downloads.
      final canDecode =
          entry.isJpeg ||
          clientDecodedImageExtensions.contains(fileExtension(node.name));
      final Widget? preview = switch (kind) {
        FileKind.image when canDecode => ImageViewerPage(
          bytes: bytes,
          name: node.name,
        ),
        FileKind.svg => SvgViewerPage(bytes: bytes, name: node.name),
        FileKind.text || FileKind.code => ArchiveTextPreview(
          name: node.name,
          text: utf8.decode(bytes, allowMalformed: true),
        ),
        _ => null,
      };
      if (preview != null) {
        Navigator.of(context).push(MaterialPageRoute(builder: (_) => preview));
        return;
      }

      // An image nothing could decode: its bytes are already here.
      final message = await _controller.saveBytes(bytes, node.name);
      if (mounted && message != null) showMessage(context, message);
    } catch (e) {
      if (mounted) showMessage(context, Errors.message(e, 'open the file'));
    }
  }

  void _openDirectory(FileNode node) {
    if (!node.isDir) {
      return;
    }

    // If we're inside an archive, directory taps descend further into it.
    if (_archiveContext != null) {
      _descendIntoArchiveDir(node);
      return;
    }

    _setPath(
      _controller.nextPathForOpenDirectory(
        currentPath: _currentPath,
        node: node,
      ),
    );
  }

  /// Enter an archive file as a virtual directory.
  void _openArchive(FileNode node) {
    setState(() {
      _archiveContext = _ArchiveContext(
        archivePath: node.apiPath,
        subPath: '',
        archiveSerial: node.deviceSerial,
      );
      _clearSearchState();
      _reloadFiles();
    });
  }

  /// Descend into a subdirectory inside the current archive.
  void _descendIntoArchiveDir(FileNode node) {
    final ctx = _archiveContext!;
    final newSubPath = ctx.subPath.isEmpty
        ? node.name
        : '${ctx.subPath}/${node.name}';
    setState(() {
      _archiveContext = _ArchiveContext(
        archivePath: ctx.archivePath,
        subPath: newSubPath,
        archiveSerial: ctx.archiveSerial,
      );
      _reloadFiles();
    });
  }

  /// Exit the current archive, returning to the real filesystem.
  void _exitArchive() {
    setState(() {
      _archiveContext = null;
      _reloadFiles();
    });
  }

  void _handleSearchDraft(String query) {
    if (query == _searchDraft) {
      return;
    }
    setState(() => _searchDraft = query);
  }

  void _handleSearchChanged(String query) {
    // The field may have been cleared while this debounce was in flight.
    // Starting the search anyway would bring the banner back for a query the
    // user already dismissed.
    if (_searchDraft != query) {
      return;
    }
    setState(() {
      _fileTags.clearFilters();
      _tagFilterFuture = null;
      _isSearchMode = true;
      _searchFuture = FilesService.searchFiles(
        query,
        serials: _serialsForActiveDevices(),
      );
      _searchQuery = query;
      // Keep the draft on the query this search is for, so a completed future
      // does not leave the banner pending.
      _searchDraft = query;
    });
  }

  void _handleSearchClosed() {
    setState(_clearSearchState);
  }

  /// Drops search mode and the query still being typed.
  ///
  /// The draft has to go too: a non-empty one that outlives [_searchQuery]
  /// keeps the banner on "searching" after the field is gone (#2098).
  void _clearSearchState() {
    _searchFieldOpen = false;
    _isSearchMode = false;
    _searchFuture = null;
    _searchQuery = null;
    _searchDraft = '';
  }

  void _navigateToFolder(FileNode node) {
    // Use the node's API path to determine the containing folder and switch to it.
    final parent = parentPath(node.apiPath);
    setState(() {
      _clearSearchState();
      _fileTags.clearFilters();
      _tagFilterFuture = null;
    });
    _setPath(parent);
  }

  void _goUpOneLevel() {
    final archive = _archiveContext;
    if (archive != null) {
      if (archive.subPath.isEmpty) {
        // At archive root — exit back to the real filesystem.
        _exitArchive();
      } else {
        // Ascend one level inside the archive.
        final parent = archive.subPath.contains('/')
            ? archive.subPath.substring(0, archive.subPath.lastIndexOf('/'))
            : '';
        setState(() {
          _archiveContext = _ArchiveContext(
            archivePath: archive.archivePath,
            subPath: parent,
            archiveSerial: archive.archiveSerial,
          );
          _reloadFiles();
        });
      }
      return;
    }

    // `users/` is a waypoint a member cannot use, so up stops at their home.
    if (_currentPath.isEmpty || _currentPath == _landingPath) {
      return;
    }

    _setPath(_controller.nextPathForGoUp(_currentPath));
  }

  void _setPath(String path) {
    final normalized = normalizePath(path);
    if (normalized == _currentPath) {
      if (_fileTags.hasFilter || _tagFilterFuture != null) {
        setState(() {
          _fileTags.clearFilters();
          _tagFilterFuture = null;
          _reloadFiles();
        });
      }
      return;
    }
    if (_fileTags.hasFilter || _tagFilterFuture != null) {
      _fileTags.clearFilters();
      _tagFilterFuture = null;
    }
    context.go(AppRoutes.filesPath(normalized));
  }

  void _goHome() {
    if (_archiveContext != null) {
      _exitArchive();
      return;
    }

    if (_fileBrowserScrollController.hasClients) {
      _fileBrowserScrollController.jumpTo(0);
    }

    if (_currentPath == _landingPath) {
      setState(() {
        _clearSearchState();
        _activeDevicePaths = _allDevices.map((d) => d.devicePath).toSet();
        _reloadFiles();
      });
      return;
    }

    _setPath(_landingPath);
  }

  Future<void> _retryRouteFailure(_FilesRouteFailure failure) async {
    if (!mounted) {
      return;
    }

    setState(() {
      _routeFailure = null;
    });

    if (failure.isFileRoute) {
      await _openPendingFile(failure.requestedPath);
      return;
    }

    await _refreshFileState();
  }

  /// Every file opens at its own `/docs`, `/sheets`, `/edit` or `/view` URL
  /// rather than over this page, so a reload reopens the file instead of the
  /// folder (#2078, #2328). Arriving from the file's own `/files` URL replaces
  /// that history entry: left in place, browser back would land on it and
  /// bounce straight into the viewer again. The drive's serial is part of
  /// that URL; comparing without it left the file entry under the viewer.
  void _goToEditor(
    String filePath,
    String route, {
    Object? extra,
    String serial = '',
  }) {
    final current = AppRoutes.canonicalRoute(
      GoRouter.of(context).routeInformationProvider.value.uri.toString(),
    );
    void go() => context.go(route, extra: extra);
    if (current ==
        AppRoutes.canonicalRoute(
          AppRoutes.filesPath(filePath, serial: serial),
        )) {
      Router.neglect(context, go);
    } else {
      go();
    }
  }

  /// Shows [path] as a folder once resolution is over, whether the stat said
  /// "directory" or failed on a path that cannot name a file.
  ///
  /// `_setPath` alone is not enough: it no-ops when the route already points
  /// here, which it does for every deep link and every tap that routed us
  /// here, and the listing was deliberately skipped on the way in. That left
  /// the spinner up until the refresh timer came round — which is what a
  /// member saw opening `groups`, a folder they may list but may not stat,
  /// since their grant sits on the group's folder rather than on `groups`.
  ///
  /// A failed stat comes here too, when the path cannot name a file: the
  /// listing is then what reports the folder missing, and its error state
  /// offers the way out. Without it, a link to a folder that is not there sat
  /// on "Opening folder" forever (#2073).
  void _showFolder(String path) {
    // Resolution is over, so drop the in-flight flag first: it is what
    // suppresses listings while the type is unknown, and every caller here
    // needs one. `_openPendingFile` clears it again in its `finally`.
    _handlingPendingFile = false;
    if (normalizePath(path) == _currentPath) {
      setState(_reloadFiles);
    } else {
      _setPath(path);
    }
  }

  /// Opens a deep-linked path in the appropriate viewer after mount.
  /// Asks the backend what the path actually is (file vs. directory, and file
  /// type) so that e.g. a folder named "things.qdoc" is opened as a folder
  /// rather than being launched in the document editor.
  Future<void> _openPendingFile(String filePath) async {
    if (!mounted) return;
    _handlingPendingFile = true;
    try {
      await _openPendingFileInner(filePath);
    } finally {
      _handlingPendingFile = false;
    }
  }

  Future<void> _openPendingFileInner(String filePath) async {
    if (!mounted) return;

    // Stat the backend to learn whether the path is a folder.
    late final bool isDir;
    late final String fileName;
    try {
      final stat = await FilesService.statFile(
        filePath,
        serial: widget.deviceSerial,
      );
      isDir = stat.isDir;
      fileName = stat.name.isEmpty ? filePath.split('/').last : stat.name;
    } on FilesRequestException catch (error) {
      if (!mounted) return;
      if (isLikelyFilePath(filePath)) {
        setState(() {
          _routeFailure = _FilesRouteFailure(
            requestedPath: filePath,
            isFileRoute: true,
            isUnauthorized: error.statusCode == 401 || error.statusCode == 403,
          );
        });
        return;
      }
      _showFolder(filePath);
      return;
    } catch (error) {
      if (!mounted) return;
      if (isLikelyFilePath(filePath)) {
        setState(() {
          _routeFailure = _FilesRouteFailure(
            requestedPath: filePath,
            isFileRoute: true,
            isUnreachable: isQuarkUnreachableError(error),
          );
        });
        return;
      }
      _showFolder(filePath);
      return;
    }

    if (!mounted) return;

    if (isDir) {
      // The "things.qdoc is really a folder" case this stat exists to catch.
      _showFolder(filePath);
      return;
    }

    await _openResolvedFile(
      filePath,
      fileKindForName(fileName),
      serial: serialOrNull(widget.deviceSerial),
    );
  }

  /// Opens the viewer for a file of [kind], classified from its name — after a
  /// stat on a deep link, or straight from the listing on a click. Every
  /// viewer opens before anything about the file is downloaded, so it can
  /// show its own loading state (#1564).
  ///
  /// [serial] is the device the file is on, null for the built-in drive. It
  /// comes from the file itself, never from which devices the view shows: a
  /// file on a second drive opened against the first one 404s (#3337).
  Future<void> _openResolvedFile(
    String filePath,
    FileKind kind, {
    String? serial,
    bool justCreated = false,
  }) async {
    if (!mounted) return;

    // The slide editor leaves for the Slides list unless told where it was
    // opened from (#2403).
    final drive = serial ?? '';
    final route = viewerRouteFor(
      filePath,
      serial: serial,
      from: AppRoutes.containingFolder(filePath, serial: drive),
    );
    if (route != null) {
      // `extra: true` opens a doc just created editable (#1568).
      _goToEditor(
        filePath,
        route,
        extra: kind == FileKind.qdoc ? justCreated : null,
        serial: drive,
      );
      return;
    }

    switch (kind) {
      // Every kind with an in-app viewer opens at its own /view URL, so a
      // reload or a shared link reopens it (#2328). Types with no viewer of
      // their own get download + "Open with…" there, which beats the "No
      // supported editor" dead end they used to hit (#1184).
      case FileKind.image ||
          FileKind.svg ||
          FileKind.video ||
          FileKind.audio ||
          FileKind.pdf ||
          FileKind.qdoc ||
          FileKind.qsheet ||
          FileKind.qslide:
      case _ when usesGenericFileViewer(kind):
        _goToEditor(
          filePath,
          AppRoutes.viewFilePath(filePath, serial: serial),
          serial: drive,
        );
        return;

      default:
        setState(() {
          _routeFailure = _FilesRouteFailure(
            requestedPath: filePath,
            isFileRoute: true,
            isUnsupported: !hasSupportedFilesEditorForType(kind),
          );
        });
        break;
    }
  }

  /// Shows the FAB again and resyncs the offset the scroll listener compares
  /// against, so a page uncovered mid-list does not immediately re-hide it.
  void _resetFabVisibility() {
    if (!mounted) return;
    if (_fileBrowserScrollController.hasClients) {
      _lastScrollOffset = _fileBrowserScrollController.offset;
    }
    if (!_fabVisible) setState(() => _fabVisible = true);
  }

  void _onScroll() {
    if (!_fileBrowserScrollController.hasClients) return;
    final current = _fileBrowserScrollController.offset;
    final delta = current - _lastScrollOffset;
    _lastScrollOffset = current;
    final visible = QuarkCreateFab.visibleAfterScroll(
      offset: current,
      delta: delta,
      visible: _fabVisible,
    );
    if (visible != _fabVisible) setState(() => _fabVisible = visible);
  }

  void _showCreateBottomSheet() {
    // A long press on an upload or New folder asks which device to write to,
    // when there is more than one (#3194).
    final canChooseDevice = _allDevices.length > 1;
    showQuarkSheet<void>(
      context,
      title: 'Add to this folder',
      builder: (ctx) {
        VoidCallback run(
          DeviceWriteCallback action, {
          bool chooseDevice = false,
        }) => () {
          Navigator.of(ctx).pop();
          action(chooseDevice: chooseDevice);
        };
        VoidCallback? choose(DeviceWriteCallback action) =>
            canChooseDevice ? run(action, chooseDevice: true) : null;

        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (_controller.isPhotoUploadSupported)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(QuarkIcons.photo_library),
                title: const Text('Upload photos'),
                enabled: !_isUploading,
                onTap: _isUploading ? null : run(_handleUploadPhotosPressed),
                onLongPress: _isUploading
                    ? null
                    : choose(_handleUploadPhotosPressed),
              ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: _isUploading
                  ? const QuarkLoader(size: 24)
                  : const Icon(QuarkIcons.upload_rounded),
              title: Text(
                _isUploading
                    ? (_uploadTotal > 0
                          ? 'Uploading $_uploadCompleted/$_uploadTotal…'
                          : 'Uploading…')
                    : 'Upload files',
              ),
              enabled: !_isUploading,
              onTap: _isUploading ? null : run(_handleUploadPressed),
              onLongPress: _isUploading ? null : choose(_handleUploadPressed),
            ),
            if (_controller.isFolderUploadSupported)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(QuarkIcons.drive_folder_upload_outlined),
                title: const Text('Upload folder'),
                enabled: !_isUploading,
                onTap: _isUploading ? null : run(_handleUploadFolderPressed),
                onLongPress: _isUploading
                    ? null
                    : choose(_handleUploadFolderPressed),
              ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(QuarkIcons.create_new_folder_outlined),
              title: const Text('New folder'),
              enabled: !_isCreatingFolder,
              onTap: _isCreatingFolder ? null : run(_handleCreateFolderPressed),
              onLongPress: _isCreatingFolder
                  ? null
                  : choose(_handleCreateFolderPressed),
            ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(QuarkIcons.edit_document),
              title: const Text('New file'),
              onTap: () {
                Navigator.of(ctx).pop();
                _handleNewFilePressed();
              },
            ),
            if (VoiceMemoRecorder.isSupported)
              ListTile(
                key: const ValueKey('files_create_record'),
                contentPadding: EdgeInsets.zero,
                leading: const Icon(QuarkIcons.mic),
                title: const Text('Record a voice memo'),
                onTap: () {
                  Navigator.of(ctx).pop();
                  _handleRecordPressed();
                },
              ),
          ],
        );
      },
    );
  }

  void _setSort(SortColumn column, SortDirection direction) => setState(() {
    _sortColumn = column;
    _sortDirection = direction;
    _syncTreeConfig();
  });

  /// Shows or hides one drive's files (#801). Hiding the last one shows them
  /// all again rather than an empty listing.
  void _toggleDevice(String devicePath) {
    setState(() {
      if (_activeDevicePaths.contains(devicePath)) {
        _activeDevicePaths.remove(devicePath);
        if (_activeDevicePaths.isEmpty) {
          _activeDevicePaths = _allDevices.map((d) => d.devicePath).toSet();
        }
      } else {
        _activeDevicePaths.add(devicePath);
      }
      _syncTreeConfig();
      _reloadFiles();
    });
  }

  @override
  Widget build(BuildContext context) {
    final routeFailure = _routeFailure;
    // Typing counts as search for the chrome. Otherwise closing the banner
    // while the debounce is still running cannot collapse the field, and the
    // deferred search comes back (#2098).
    final searchActive = _isSearchMode || _searchDraft.isNotEmpty;
    // When inside an archive, show the archive path as the breadcrumb.
    final archive = _archiveContext;
    final displayPath = archive != null
        ? (archive.subPath.isEmpty
              ? archive.archivePath
              : '${archive.archivePath}/${archive.subPath}')
        : _currentPath;
    final disableNavigation =
        _handlingPendingFile && isLikelyFilePath(_currentPath);
    // Inside an archive every crumb is the archive's own, so nothing is out
    // of reach there.
    final rootPath = archive != null ? '' : _landingPath;
    final onGoHome = archive != null ? _exitArchive : _goHome;
    final onPathSelected = archive != null ? null : _setPath;
    final devices = _allDevices.length > 1 ? _allDevices : null;
    void toggleUnifiedView() =>
        setState(() => _isUnifiedView = !_isUnifiedView);
    // A phone's list is one line per file, with the path and the sort over
    // it rather than in the bar (#4226).
    final compact = FileBrowserView.isCompactWidth(context);
    final tagFilterActive = _fileTags.hasFilter;
    final filterOrSearchActive = searchActive || tagFilterActive;
    final showTreeView =
        !compact &&
        !filterOrSearchActive &&
        archive == null &&
        !_selectionMode &&
        !_noHostSelected &&
        routeFailure == null &&
        _viewMode == FileBrowserViewMode.tree;
    final effectiveIsGrid =
        (_viewMode == FileBrowserViewMode.tree
            ? _fallbackViewMode
            : _viewMode) ==
        FileBrowserViewMode.grid;
    // Not a QuarkPageScaffold: selecting drops the bar altogether, so the
    // page picks the edge for its drawer and its create button itself (#1812).
    final leftHanded = QuarkHandedness.isLeftHanded(context);
    const drawer = AppDrawer(activeSection: QuarkDrawerSection.files);
    return Scaffold(
      drawer: leftHanded ? null : drawer,
      endDrawer: leftHanded ? drawer : null,
      // Selection swaps the bar for FileSelectionBar in the body, as the
      // trash does.
      appBar: _selectionMode
          ? null
          : FileTopBar(
              currentPath: displayPath,
              rootPath: rootPath,
              viewMode: _viewMode,
              // An open field counts too, so a phone's bar keeps its second
              // row for it before anything is typed.
              isSearchMode: searchActive || _searchFieldOpen,
              compact: compact,
              onSearchOpened: () => setState(() => _searchFieldOpen = true),
              isUploading: _isUploading,
              isCreatingFolder: _isCreatingFolder,
              disableNavigation: disableNavigation,
              isRefreshing: isRefreshing,
              onGoHome: onGoHome,
              onGoUp: _goUpOneLevel,
              onPathSelected: onPathSelected,
              isUnifiedView: _isUnifiedView,
              onViewModeChanged: _setViewMode,
              onToggleUnifiedView: toggleUnifiedView,
              onSearchChanged: _handleSearchChanged,
              onSearchDraft: _handleSearchDraft,
              onSearchClosed: _handleSearchClosed,
              onRefresh: _refreshFileState,
              onUploadPressed: _handleUploadPressed,
              onUploadPhotosPressed: _controller.isPhotoUploadSupported
                  ? _handleUploadPhotosPressed
                  : null,
              onUploadFolderPressed: _controller.isFolderUploadSupported
                  ? _handleUploadFolderPressed
                  : null,
              onCancelUploadPressed: UploadManager.instance.cancel,
              onShowUploadProgressPressed: () =>
                  context.go(AppRoutes.adminTab(AdminTab.jobs)),
              onCreateFolderPressed: _handleCreateFolderPressed,
              onNewFilePressed: _handleNewFilePressed,
              onRecordPressed: VoiceMemoRecorder.isSupported
                  ? _handleRecordPressed
                  : null,
              uploadTotal: _uploadTotal,
              uploadCompleted: _uploadCompleted,
              // Inside an archive there is nothing to select: the entries
              // are read-only and batch delete does not reach them.
              onStartSelection: archive == null
                  ? () => setState(() {
                      _selectionMode = true;
                      _selectedPaths.clear();
                    })
                  : null,
              devices: devices,
              activeDevicePaths: _activeDevicePaths,
              onDeviceToggled: _toggleDevice,
              columns: AppSettings.instance.fileListColumns.value,
              onColumnToggled: AppSettings.instance.setFileListColumnVisible,
            ),
      body: Column(
        children: [
          const RemoteAccessPauseBanner(),
          if (_selectionMode)
            FileSelectionBar(
              selectedCount: _selectedPaths.length,
              totalCount: _allCurrentFiles.length,
              onSelectAll: _selectAll,
              onDeselectAll: () => setState(() => _selectedPaths.clear()),
              onCancel: _exitSelectionMode,
              onDelete: _selectedPaths.isNotEmpty ? _deleteSelected : null,
              actions: [
                QuarkBarIconButton(
                  key: const ValueKey('file_selection_tag'),
                  icon: QuarkIcons.photo_tag,
                  tooltip: 'Tags',
                  onPressed: _selectedPaths.isNotEmpty ? _tagSelected : null,
                ),
                QuarkBarIconButton(
                  key: const ValueKey('file_selection_move'),
                  icon: QuarkIcons.drive_file_move_outlined,
                  tooltip: 'Move selected',
                  onPressed: _selectedPaths.isNotEmpty ? _moveSelected : null,
                ),
              ],
            ),
          if (compact && !_noHostSelected)
            FileSortViewRow(
              lead: FileTopBarBreadcrumb(
                currentPath: displayPath,
                rootPath: rootPath,
                navEnabled: !disableNavigation,
                hiddenCrumbsController: _listCrumbsController,
                onGoHome: onGoHome,
                onPathSelected: onPathSelected,
              ),
              sortColumn: _sortColumn,
              sortDirection: _sortDirection,
              isGridView: effectiveIsGrid,
              isUnifiedView: _isUnifiedView,
              onSortChanged: _setSort,
              onToggleView: () => _setViewMode(
                effectiveIsGrid
                    ? FileBrowserViewMode.list
                    : FileBrowserViewMode.grid,
              ),
              onToggleUnifiedView: toggleUnifiedView,
              devices: devices,
              activeDevicePaths: _activeDevicePaths,
              onDeviceToggled: _toggleDevice,
            ),
          if (!_selectionMode && !searchActive && !_noHostSelected)
            FileShortcutBar(
              shortcuts: [for (final s in _shortcuts) s.key],
              onSelected: (id) {
                switch (id) {
                  case _sharedWithMeId:
                    unawaited(_openSharedWithMe());
                  case _tagsId:
                    unawaited(_openTagFilterSheet());
                  case _trashId:
                    context.go(AppRoutes.trash);
                  default:
                    _setPath(
                      _shortcuts.firstWhere((s) => s.key.id == id).value,
                    );
                }
              },
            ),

          if (!_selectionMode && !searchActive && !_noHostSelected)
            ListenableBuilder(
              listenable: _fileTags,
              builder: (context, _) {
                final activeFilters = _fileTags.activeFilterItems;
                if (activeFilters.isEmpty) return const SizedBox.shrink();
                final tokens = QuarkTokens.of(context);
                return Padding(
                  padding: EdgeInsets.fromLTRB(
                    tokens.spacingMd,
                    0,
                    tokens.spacingMd,
                    tokens.spacingSm,
                  ),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: PhotoFilterBar(
                      filters: activeFilters,
                      onClear: (id) {
                        _fileTags.clearFilterTag(int.parse(id));
                        _handleTagFilterChanged();
                      },
                      onClearAll: () {
                        _fileTags.clearFilters();
                        _handleTagFilterChanged();
                      },
                    ),
                  ),
                );
              },
            ),

          FutureBuilder<List<FileNode>>(
            future: _isSearchMode
                ? (_searchFuture ?? Future.value(const <FileNode>[]))
                : _filesFuture,
            builder: (context, snapshot) {
              // The field can be ahead of [_searchQuery], and a finished
              // future still carries the previous count. Either one is pending.
              final pending =
                  (_searchDraft.isNotEmpty && _searchDraft != _searchQuery) ||
                  (_isSearchMode &&
                      snapshot.connectionState != ConnectionState.done);
              return FileBrowserHeader(
                isSearchMode: _isSearchMode || pending,
                isPending: pending,
                resultCount: pending ? null : snapshot.data?.length,
                searchQuery: pending ? _searchDraft : _searchQuery,
                onClose: () {
                  setState(() {
                    _clearSearchState();
                    _reloadFiles();
                  });
                },
              );
            },
          ),

          // The greeting after setup or an explicit sign-in (#2022). Unlike
          // Recent Files it shows at every width.
          if (!showTreeView &&
              !filterOrSearchActive &&
              _currentPath == _landingPath &&
              !_noHostSelected)
            FilesWelcomeCard(
              onUpload: _handleUploadPressed,
              onCreateFolder: _handleCreateFolderPressed,
              canChooseDevice: _allDevices.length > 1,
              onOpenVault: AppSettings.instance.hasApp(AppId.vault)
                  ? () => context.go(AppRoutes.vault)
                  : null,
              onConnectPhone: kIsWeb
                  ? () => context.push(AppRoutes.connectPhone)
                  : null,
            ),

          // What users, groups and groups/everyone are for (#2476).
          if (!showTreeView &&
              !filterOrSearchActive &&
              _archiveContext == null &&
              !_noHostSelected)
            FolderExplainer(
              serial: _serialsForActiveDevices()?.firstOrNull ?? '',
              path: _currentPath,
            ),

          // Videos started and not finished (#2985). Unlike Recent Files it
          // shows at every width: a phone is where most of them get watched,
          // and it takes no space until there is something to resume.
          if (!showTreeView &&
              !filterOrSearchActive &&
              _currentPath == _landingPath &&
              !_awaitingAccount &&
              !_noHostSelected)
            ContinueWatchingSection(
              refreshToken: _landingStripsRefreshToken,
              onOpen: (video) => _openResolvedFile(
                video.relPath,
                fileKindForName(video.name),
                serial: serialOrNull(video.deviceSerial),
              ),
            ),

          // Hide Recent Files on mobile — show only on tablet/desktop (#959).
          if (!showTreeView &&
              !filterOrSearchActive &&
              _currentPath == _landingPath &&
              !_awaitingAccount &&
              !_noHostSelected &&
              MediaQuery.sizeOf(context).width >= 600)
            RecentFilesSection(
              refreshToken: _landingStripsRefreshToken,
              onOpenFile: _handleOpenNode,
              onNavigateToFolder: _setPath,
            ),

          Expanded(
            child: _noHostSelected
                ? Center(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 32,
                        vertical: 24,
                      ),
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 400),
                        child: QuarkConnectForm(
                          onConnected: () {
                            setState(() {
                              _noHostSelected =
                                  AppSettings.instance.activeHost == null;
                              if (!_noHostSelected) _reloadFiles();
                            });
                          },
                        ),
                      ),
                    ),
                  )
                : routeFailure != null
                ? FileRouteErrorState(
                    requestedPath: routeFailure.requestedPath,
                    isUnreachable: routeFailure.isUnreachable,
                    isUnsupported: routeFailure.isUnsupported,
                    isUnauthorized: routeFailure.isUnauthorized,
                    onRetry: () => _retryRouteFailure(routeFailure),
                    onManageHosts: () =>
                        context.go(AppRoutes.settingsTab(SettingsTab.general)),
                    onOpenPath: _setPath,
                    onGoHome: _goHome,
                  )
                : DropTarget(
                    key: _dropRegionKey,
                    enable: kIsWeb && !_isSearchMode && !_isUploading,
                    onDragEntered: (_) {
                      if (!mounted) {
                        return;
                      }
                      setStateSafely(() {
                        _isWebDragging = true;
                      });
                    },
                    onDragExited: (_) {
                      if (!mounted) {
                        return;
                      }
                      setStateSafely(() {
                        _isWebDragging = false;
                      });
                    },
                    onDragUpdated: (details) {
                      _maybeAutoScrollDuringDrag(details.localPosition.dy);
                    },
                    onDragDone: (details) async {
                      _folderDragExitTimer?.cancel();
                      // A drop ends the drag, so reset every drag flag here.
                      // Cancelling the timer alone stranded the folder flag:
                      // a folder's own onDragDone schedules that timer to
                      // clear it, and cancelling it left the flag set, which
                      // hid the page overlay for the whole of the next drag.
                      // Read it first -- it says whether a folder took this
                      // drop.
                      final droppedOnFolder = _isHoveringFolderDropTarget;
                      if (mounted) {
                        setStateSafely(() {
                          _isWebDragging = false;
                          _isHoveringFolderDropTarget = false;
                        });
                      }

                      if (droppedOnFolder) {
                        return;
                      }

                      await _handleDropToCurrentFolder(details);
                    },
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        if (showTreeView)
                          ListenableBuilder(
                            listenable: Listenable.merge([
                              _treeSidebar,
                              _fileTree,
                              AppSettings.instance.isAdmin,
                              AppSettings.instance.apps,
                            ]),
                            builder: (context, _) => FileBrowserSplitView(
                              controller: _fileTree,
                              rootLabel: _treeRootLabel(),
                              sidebarWidth: _treeSidebar.width,
                              isSidebarCollapsed: _treeSidebar.isCollapsed,
                              onSidebarWidthChanged: _treeSidebar.setWidth,
                              onSidebarCollapsedChanged:
                                  _treeSidebar.setCollapsed,
                              isInitialLoad: isInitialLoad,
                              isAdmin: AppSettings.instance.isAdmin.value,
                              extractingPaths: _treeExtractingPaths,
                              deviceSerials: [
                                for (final device in _allDevices) device.serial,
                              ],
                              onToggleFolder: (folder) =>
                                  unawaited(_fileTree.toggleFolder(folder)),
                              onSelectFile: _fileTree.selectFile,
                              onDispatchMenuAction: _dispatchTreeMenuAction,
                              onVersionHistory: (node) => node.isDir
                                  ? showFolderVersionsSheet(
                                      context,
                                      relPath: node.apiPath,
                                      name: node.name,
                                    )
                                  : showFileVersionsSheet(
                                      context,
                                      relPath: node.apiPath,
                                      name: node.name,
                                      size: node.size,
                                    ),
                              onRetryRoot: _refreshFileState,
                              errorBuilder: (context, error) =>
                                  FolderRouteErrorState(
                                    error: error,
                                    currentPath: _currentPath,
                                    onRetry: _refreshFileState,
                                    onManageHosts: () => context.go(
                                      AppRoutes.settingsTab(
                                        SettingsTab.general,
                                      ),
                                    ),
                                    onOpenPath: _setPath,
                                    onGoHome: _goHome,
                                  ),
                              onOpenFullPage: (file) => _openResolvedFile(
                                file.apiPath,
                                fileKindForName(file.name),
                                serial: serialOrNull(file.deviceSerial),
                              ),
                              onBrowseArchive: _openArchive,
                              onConvertSpreadsheet: (file) =>
                                  fileKindForName(file.name) == FileKind.csv
                                  ? _handleCsvOpen(file)
                                  : _handleXlsxOpen(file),
                              onSelectFilePath: _selectTreeFilePath,
                              onFileDeleted: () {
                                _fileTree.clearSelection();
                                unawaited(_refreshFileState());
                              },
                            ),
                          )
                        else
                          // A phone's bar has no refresh button, so the
                          // listing pulls to refresh (#4150).
                          RefreshIndicator(
                            onRefresh: manualRefresh,
                            child: ListenableBuilder(
                              listenable: Listenable.merge([
                                AppSettings.instance.isAdmin,
                                AppSettings.instance.apps,
                              ]),
                              builder: (context, _) => FileBrowserView(
                                isAdmin: AppSettings.instance.isAdmin.value,
                                filesFuture: _isSearchMode
                                    ? (_searchFuture ??
                                          Future.value(const <FileNode>[]))
                                    : tagFilterActive
                                    ? (_tagFilterFuture ??
                                          Future.value(const <FileNode>[]))
                                    : _filesFuture,
                                initialData: _isSearchMode || tagFilterActive
                                    ? null
                                    : _cachedFiles,
                                isInitialLoad: isInitialLoad,
                                emptyBuilder: tagFilterActive
                                    ? (_) => const EmptyStateWidget(
                                        icon: QuarkIcons.photo_tag,
                                        headline: 'No files with those tags',
                                        subtext:
                                            "Open a file's menu and choose Tags to add one, or clear a tag filter.",
                                      )
                                    : null,
                                onFileMenuAction: _handleFileMenuAction,
                                onOpenDirectory: _handleOpenNode,
                                isGridView: effectiveIsGrid,
                                isUnifiedView: _isUnifiedView,
                                deviceSerials: [
                                  for (final device in _allDevices)
                                    device.serial,
                                ],
                                compact: compact,
                                sortColumn: _sortColumn,
                                sortDirection: _sortDirection,
                                onSortChanged: _setSort,
                                columns:
                                    AppSettings.instance.fileListColumns.value,
                                isSearchMode: _isSearchMode || tagFilterActive,
                                searchQuery: _searchQuery,
                                onNavigateToFolder: _navigateToFolder,
                                onVersionHistory: (node) => node.isDir
                                    ? showFolderVersionsSheet(
                                        context,
                                        relPath: node.apiPath,
                                        name: node.name,
                                      )
                                    : showFileVersionsSheet(
                                        context,
                                        relPath: node.apiPath,
                                        name: node.name,
                                        size: node.size,
                                      ),
                                currentPath: _currentPath,
                                errorBuilder: (context, error) =>
                                    FolderRouteErrorState(
                                      error: error,
                                      currentPath: _currentPath,
                                      onRetry: _refreshFileState,
                                      onManageHosts: () => context.go(
                                        AppRoutes.settingsTab(
                                          SettingsTab.general,
                                        ),
                                      ),
                                      onOpenPath: _setPath,
                                      onGoHome: _goHome,
                                    ),
                                loadingBuilder: _currentPath.isNotEmpty
                                    ? (context) => RouteResolutionLoadingShell(
                                        path: _currentPath,
                                      )
                                    : null,
                                onDropToFolder: _handleDropToFolder,
                                onFolderDragEnter: _handleFolderDragEnter,
                                onFolderDragExit: _handleFolderDragExit,
                                scrollController: _fileBrowserScrollController,
                                inArchive: _archiveContext != null,
                                selectionMode: _selectionMode,
                                selectedPaths: _selectedPaths,
                                onSelectionChanged: _onSelectionChanged,
                              ),
                            ),
                          ),
                        if (_isWebDragging && !_isHoveringFolderDropTarget)
                          IgnorePointer(
                            child: Container(
                              decoration: BoxDecoration(
                                border: Border.all(
                                  color: Theme.of(context).colorScheme.primary,
                                  width: 1.5,
                                ),
                                color: Theme.of(context)
                                    .colorScheme
                                    .primaryContainer
                                    .withValues(alpha: 0.20),
                              ),
                              alignment: Alignment.topCenter,
                              padding: const EdgeInsets.only(top: 10),
                            ),
                          ),
                        // Mobile create FAB — inside the file-list Stack so it
                        // sits above the footer rather than over the whole page.
                        if (MediaQuery.of(context).size.width <
                            FileTopBarPathRow.collapseBreakpointFor(
                              _allDevices,
                              canRecord: VoiceMemoRecorder.isSupported,
                            ))
                          Positioned(
                            left: leftHanded ? 16 : null,
                            right: leftHanded ? null : 16,
                            bottom: 16,
                            child: QuarkCreateFab(
                              key: const ValueKey('files_create_fab'),
                              tooltip: 'Create',
                              visible: _fabVisible,
                              onPressed: _showCreateBottomSheet,
                            ),
                          ),
                      ],
                    ),
                  ),
          ),
          if (!_noHostSelected)
            FileStorageFooter(
              compact: compact,
              scope: FileStorageFooterScope.of(
                devices: _allDevices,
                activeDevicePaths: _activeDevicePaths,
                health: _health,
              ),
            ),
        ],
      ),
    );
  }
}

/// What the user chose when a conversion would have replaced a .qsheet that
/// was already there (#1741).
enum _XlsxConflictChoice { cancel, replace, openExisting }

class _FilesRouteFailure {
  const _FilesRouteFailure({
    required this.requestedPath,
    required this.isFileRoute,
    this.isUnauthorized = false,
    this.isUnsupported = false,
    this.isUnreachable = false,
  });

  final String requestedPath;
  final bool isFileRoute;
  final bool isUnauthorized;
  final bool isUnsupported;

  /// The stat never reached the Quark, so nothing is known about the file
  /// itself — "File not found" would be an invented cause (#1637).
  final bool isUnreachable;
}

/// Tracks the state when the user has navigated inside an archive file.
class _ArchiveContext {
  const _ArchiveContext({
    required this.archivePath,
    required this.subPath,
    required this.archiveSerial,
  });

  /// Path to the archive file, relative to the device files directory.
  final String archivePath;

  /// Current virtual subdirectory inside the archive. Empty string = root.
  final String subPath;

  /// Device serial of the device that holds the archive.
  final String archiveSerial;
}
