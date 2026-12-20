import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:quark/controllers/feed_state_controller.dart';
import 'package:quark/controllers/notifications_controller.dart';
import 'package:quark/models/feed.dart';
import 'package:quark/models/group.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/services/feed_offline_cache.dart';
import 'package:quark/services/feeds_service.dart';
import 'package:quark/services/groups_service.dart';
import 'package:quark/utils/connection_error.dart';
import 'package:quark_widgets/quark_widgets.dart'
    show PrincipalItem, PrincipalKind;

/// Which top-level collection is selected in the feed library sidebar (#3716).
enum FeedLibraryFilterKind { allUnread, allArticles, starred, folder, feed }

/// Entry-list status filter pills.
enum FeedEntryFilter { unread, all, starred }

/// Active drill-down screen when the viewport is narrower than
/// `QuarkSplitView.collapseBreakpoint`.
enum FeedNarrowPane { library, entries, article }

/// Selected scope in the feed library.
@immutable
class FeedSelection {
  const FeedSelection._({required this.kind, this.folderName, this.feedId});

  /// Smart view showing every unread entry across all subscriptions.
  const FeedSelection.allUnread()
    : this._(kind: FeedLibraryFilterKind.allUnread);

  /// Smart view showing every synced entry newest-first.
  const FeedSelection.allArticles()
    : this._(kind: FeedLibraryFilterKind.allArticles);

  /// Smart view showing every starred entry.
  const FeedSelection.starred() : this._(kind: FeedLibraryFilterKind.starred);

  /// All subscriptions filed inside [folderName].
  const FeedSelection.folder(String folderName)
    : this._(kind: FeedLibraryFilterKind.folder, folderName: folderName);

  /// A single subscription identified by [feedId].
  const FeedSelection.feed(int feedId)
    : this._(kind: FeedLibraryFilterKind.feed, feedId: feedId);

  /// Kind of library view.
  final FeedLibraryFilterKind kind;

  /// Folder name when [kind] is [FeedLibraryFilterKind.folder].
  final String? folderName;

  /// Subscription ID when [kind] is [FeedLibraryFilterKind.feed].
  final int? feedId;

  @override
  bool operator ==(Object other) =>
      other is FeedSelection &&
      other.kind == kind &&
      other.folderName == folderName &&
      other.feedId == feedId;

  @override
  int get hashCode => Object.hash(kind, folderName, feedId);
}

/// One folder group in the library sidebar with its feeds and aggregated unread
/// and failing-feed status.
@immutable
class FeedFolderGroup {
  /// Creates a folder group.
  const FeedFolderGroup({
    required this.name,
    required this.feeds,
    required this.unreadCount,
    required this.hasFailing,
  });

  /// Folder display name.
  final String name;

  /// Feeds inside this folder, sorted alphabetically.
  final List<FeedSubscription> feeds;

  /// Total unread entries across [feeds].
  final int unreadCount;

  /// Whether at least one feed in this folder is currently failing sync.
  final bool hasFailing;
}

/// Coordinates the feed reader page (#3716): library folders, unread counts,
/// offline reading cache, mark-as-read on open, mark-all-read, failing-feed
/// visibility, per-feed remote image policy, and live `EventsService` updates.
///
/// Feeds an admin published to the account's groups (#5175) show beside the
/// account's own; one the account hid stays out of the library, smart views and
/// counts and is listed in [hiddenFeeds]. [isAdmin] decides which of their
/// actions apply, and [publishGroups] lists the groups an admin publishes to.
class FeedsController extends ChangeNotifier {
  /// Builds a feed reader controller. Tests inject fake collaborators.
  FeedsController({
    FeedStateController? stateController,
    FeedOfflineCache? offlineCache,
    Future<FeedEntryListResult> Function({
      int? feedId,
      String? folder,
      bool unreadOnly,
      bool starredOnly,
      int? limit,
      int? offset,
    })?
    listEntries,
    Future<FeedSubscription> Function({
          required String url,
          String name,
          String folder,
          bool discover,
          List<int> groupIds,
        })
        addFeed =
        FeedsService.addFeed,
    Future<FeedSubscription> Function(
          int id, {
          String? name,
          String? folder,
          FeedNotifyMode? notifyMode,
          List<int>? groupIds,
        })
        updateFeed =
        FeedsService.updateFeed,
    Future<void> Function(int id) deleteFeed = FeedsService.deleteFeed,
    Future<void> Function(int id) hideFeed = FeedsService.hideFeed,
    Future<void> Function(int id) showFeed = FeedsService.showFeed,
    bool Function()? isAdmin,
    Future<List<Group>> Function() listGroups = GroupsService.list,
    Future<FeedSyncRunSummary> Function() syncAllFeeds =
        FeedsService.syncAllFeeds,
    Future<FeedSyncSummary> Function(int id) syncFeed = FeedsService.syncFeed,
    Future<Uint8List> Function(int entryId, String imageKey) fetchEntryImage =
        FeedsService.fetchEntryImage,
    Future<Uint8List> Function() exportOpml = FeedsService.exportOpml,
    Future<OpmlPreviewResult> Function(Uint8List bytes) previewOpmlImport =
        FeedsService.previewOpmlImport,
    Future<OpmlImportResult> Function(Uint8List bytes) importOpml =
        FeedsService.importOpml,
    Future<void> Function({int? feedId})? dismissNotifications,
    Stream<FileEvent>? events,
  }) : _state = stateController ?? FeedStateController.instance,
       _offlineCache = offlineCache ?? FeedOfflineCache.instance,
       _listEntries =
           listEntries ??
           (stateController == null ? FeedsService.listEntries : null),
       _addFeed = addFeed,
       _updateFeed = updateFeed,
       _deleteFeed = deleteFeed,
       _hideFeed = hideFeed,
       _showFeed = showFeed,
       _isAdmin = isAdmin ?? (() => AppSettings.instance.isAdmin.value),
       _listGroups = listGroups,
       _syncAllFeeds = syncAllFeeds,
       _syncFeed = syncFeed,
       _fetchEntryImage = fetchEntryImage,
       _exportOpml = exportOpml,
       _previewOpmlImport = previewOpmlImport,
       _importOpml = importOpml,
       _dismissNotifications =
           dismissNotifications ??
           (stateController == null ? _defaultDismissFeedNotifications : null),
       _eventStream = events {
    _state.addListener(_onStateChanged);
    _eventsSub = (_eventStream ?? EventsService.instance.events).listen(
      _onEvent,
    );
  }

  /// Number of entries requested on global refresh and cached offline.
  static const int defaultFetchLimit = 200;

  final FeedStateController _state;
  final FeedOfflineCache _offlineCache;
  final Future<FeedEntryListResult> Function({
    int? feedId,
    String? folder,
    bool unreadOnly,
    bool starredOnly,
    int? limit,
    int? offset,
  })?
  _listEntries;
  final Future<FeedSubscription> Function({
    required String url,
    String name,
    String folder,
    bool discover,
    List<int> groupIds,
  })
  _addFeed;
  final Future<FeedSubscription> Function(
    int id, {
    String? name,
    String? folder,
    FeedNotifyMode? notifyMode,
    List<int>? groupIds,
  })
  _updateFeed;
  final Future<void> Function(int id) _deleteFeed;
  final Future<void> Function(int id) _hideFeed;
  final Future<void> Function(int id) _showFeed;
  final bool Function() _isAdmin;
  final Future<List<Group>> Function() _listGroups;
  final Future<FeedSyncRunSummary> Function() _syncAllFeeds;
  final Future<FeedSyncSummary> Function(int id) _syncFeed;
  final Future<Uint8List> Function(int entryId, String imageKey)
  _fetchEntryImage;
  final Future<Uint8List> Function() _exportOpml;
  final Future<OpmlPreviewResult> Function(Uint8List bytes) _previewOpmlImport;
  final Future<OpmlImportResult> Function(Uint8List bytes) _importOpml;
  final Future<void> Function({int? feedId})? _dismissNotifications;
  final Stream<FileEvent>? _eventStream;

  static Future<void> _defaultDismissFeedNotifications({int? feedId}) =>
      NotificationsController.instance.dismissFeedNotifications(feedId: feedId);

  StreamSubscription<FileEvent>? _eventsSub;
  Future<void>? _inFlightRefresh;
  bool _disposed = false;
  bool _hydratedCache = false;
  bool _suppressStatePersistence = false;

  FeedSelection _selection = const FeedSelection.allUnread();
  FeedEntryFilter _entryFilter = FeedEntryFilter.unread;
  FeedNarrowPane _narrowPane = FeedNarrowPane.library;
  int? _selectedEntryId;
  bool _isSidebarCollapsed = false;
  double _libraryWidth = 256;
  double _entriesWidth = 340;

  bool _isOffline = false;
  bool _isSyncing = false;
  bool _isExportingOpml = false;
  int? _syncingFeedId;
  Object? _error;
  Map<int, FeedImagePolicy> _imagePolicies = const {};
  final Set<String> _collapsedFolders = {};

  /// Currently selected library scope.
  FeedSelection get selection => _selection;

  /// Active entry filter pill within the current scope.
  FeedEntryFilter get entryFilter => _entryFilter;

  /// Active screen in narrow (< 900dp) drill-down navigation.
  FeedNarrowPane get narrowPane => _narrowPane;

  /// Currently selected entry ID, or null if none is open.
  int? get selectedEntryId => _selectedEntryId;

  /// Whether the wide-mode library sidebar is collapsed.
  bool get isSidebarCollapsed => _isSidebarCollapsed;

  /// Resizable width of the wide-mode library sidebar.
  double get libraryWidth => _libraryWidth;

  /// Resizable width of the wide-mode entry list pane.
  double get entriesWidth => _entriesWidth;

  /// Whether the most recent network load failed because Quark is unreachable.
  bool get isOffline => _isOffline;

  /// Whether a manual or triggered feed sync is currently running.
  bool get isSyncing => _isSyncing;

  /// Whether an OPML export download is currently in progress.
  bool get isExportingOpml => _isExportingOpml;

  /// Feed ID currently being synced, or null if syncing all or idle.
  int? get syncingFeedId => _syncingFeedId;

  /// Fatal error when no cached content is available to display.
  Object? get error => _error;

  /// Number of pending offline read/starred edits waiting for reconciliation.
  int get pendingOperationsCount =>
      _state.pendingStateOps.length + _state.pendingMarkAllReadOps.length;

  /// Authenticated image fetcher forwarded to article content widgets.
  Future<Uint8List> Function(int entryId, String imageKey) get fetchImage =>
      _fetchEntryImage;

  /// Current subscriptions with optimistic unread counts, hidden published
  /// feeds included.
  List<FeedSubscription> get feeds => _state.feeds;

  /// Whether the signed-in account is an admin, who may publish feeds to
  /// groups and change, sync and remove published feeds (#5175).
  bool get isAdmin => _isAdmin();

  /// The Quark's groups an admin can publish a feed to, `everyone` first,
  /// as the package's group picker shows them (#5175).
  Future<List<PrincipalItem>> publishGroups() async => [
    for (final group in await _listGroups())
      PrincipalItem(
        kind: PrincipalKind.group,
        id: group.id,
        name: group.name,
        isBuiltin: group.builtin,
      ),
  ];

  /// Feeds shown in the library: every feed but the hidden published ones.
  Iterable<FeedSubscription> get _shownFeeds =>
      _state.feeds.where((f) => !f.hidden);

  /// Published feeds the account hid, sorted alphabetically (#5175).
  List<FeedSubscription> get hiddenFeeds => List.unmodifiable(
    _state.feeds.where((f) => f.hidden).toList()..sort(_compareFeeds),
  );

  /// Total unread count across all subscriptions.
  int get totalUnreadCount => _state.totalUnreadCount;

  /// Number of starred entries in memory.
  int get starredCount => _state.entries.where((e) => e.starred).length;

  /// Distinct non-empty folder names sorted alphabetically (case-insensitive).
  List<String> get existingFolders => [
    for (final folder in folders) folder.name,
  ];

  /// Folder groups sorted alphabetically with aggregated unread/failing info.
  List<FeedFolderGroup> get folders {
    final grouped = <String, List<FeedSubscription>>{};
    for (final feed in _shownFeeds) {
      if (feed.folder.isEmpty) continue;
      grouped.putIfAbsent(feed.folder, () => []).add(feed);
    }
    final names = grouped.keys.toList(growable: false)
      ..sort((a, b) {
        final cmp = a.toLowerCase().compareTo(b.toLowerCase());
        return cmp != 0 ? cmp : a.compareTo(b);
      });
    return [
      for (final name in names)
        () {
          final items = grouped[name]!..sort(_compareFeeds);
          final unread = items.fold<int>(0, (sum, f) => sum + f.unreadCount);
          final failing = items.any((f) => f.failing);
          return FeedFolderGroup(
            name: name,
            feeds: List.unmodifiable(items),
            unreadCount: unread,
            hasFailing: failing,
          );
        }(),
    ];
  }

  /// Feeds with no folder assigned, sorted alphabetically.
  List<FeedSubscription> get unfiledFeeds {
    final items =
        _shownFeeds.where((f) => f.folder.isEmpty).toList(growable: false)
          ..sort(_compareFeeds);
    return List.unmodifiable(items);
  }

  /// Whether [folder] is collapsed in the library sidebar.
  bool isFolderCollapsed(String folder) => _collapsedFolders.contains(folder);

  /// Toggles expansion of [folder] in the library sidebar.
  void toggleFolderCollapsed(String folder) {
    if (!_collapsedFolders.add(folder)) {
      _collapsedFolders.remove(folder);
    }
    _notify();
  }

  /// Remote image preference for [feedId], defaulting to [FeedImagePolicy.proxy].
  FeedImagePolicy imagePolicyForFeed(int feedId) =>
      _imagePolicies[feedId] ?? FeedImagePolicy.proxy;

  /// Updates and persists the remote image preference for [feedId].
  Future<void> setImagePolicy(int feedId, FeedImagePolicy policy) async {
    final next = Map<int, FeedImagePolicy>.from(_imagePolicies);
    if (policy == FeedImagePolicy.proxy) {
      next.remove(feedId);
    } else {
      next[feedId] = policy;
    }
    _imagePolicies = Map.unmodifiable(next);
    _notify();
    await _offlineCache.setImagePolicy(feedId, policy);
  }

  /// Looks up a subscription by [feedId].
  FeedSubscription? feedById(int feedId) {
    for (final feed in _state.feeds) {
      if (feed.id == feedId) return feed;
    }
    return null;
  }

  /// The selected feed when [selection] targets a single feed.
  FeedSubscription? get selectedFeed =>
      _selection.kind == FeedLibraryFilterKind.feed && _selection.feedId != null
      ? feedById(_selection.feedId!)
      : null;

  /// Currently open entry, always reflecting live optimistic read/starred state.
  FeedEntry? get selectedEntry =>
      _selectedEntryId == null ? null : _state.entryById(_selectedEntryId!);

  /// Failing feeds relevant to the active selection (the selected feed, feeds in
  /// the selected folder, or all failing feeds in smart views).
  List<FeedSubscription> get failingFeedsInSelection =>
      _feedsInSelectionWhere((feed) => feed.failing);

  /// Subscriptions in the active view currently flagged for a dedupe anomaly
  /// (#3717).
  List<FeedSubscription> get dedupeAnomalyFeedsInSelection =>
      _feedsInSelectionWhere((feed) => feed.dedupeAnomaly);

  List<FeedSubscription> _feedsInSelectionWhere(
    bool Function(FeedSubscription feed) test,
  ) {
    switch (_selection.kind) {
      case FeedLibraryFilterKind.feed:
        final feed = selectedFeed;
        return feed != null && test(feed) ? [feed] : const [];
      case FeedLibraryFilterKind.folder:
        return [
          for (final feed in _shownFeeds)
            if (feed.folder == _selection.folderName && test(feed)) feed,
        ];
      case FeedLibraryFilterKind.allUnread:
      case FeedLibraryFilterKind.allArticles:
      case FeedLibraryFilterKind.starred:
        return [
          for (final feed in _shownFeeds)
            if (test(feed)) feed,
        ];
    }
  }

  /// Human-readable title for the active library selection.
  String get selectionTitle => switch (_selection.kind) {
    FeedLibraryFilterKind.allUnread => 'All Unread',
    FeedLibraryFilterKind.allArticles => 'All Articles',
    FeedLibraryFilterKind.starred => 'Starred',
    FeedLibraryFilterKind.folder => _selection.folderName ?? 'Folder',
    FeedLibraryFilterKind.feed => selectedFeed?.displayTitle ?? 'Feed',
  };

  /// Whether "Mark all read" applies to the active scope and has unread items.
  bool get canMarkCurrentScopeRead => switch (_selection.kind) {
    FeedLibraryFilterKind.allUnread ||
    FeedLibraryFilterKind.allArticles => _state.totalUnreadCount > 0,
    FeedLibraryFilterKind.starred => false,
    FeedLibraryFilterKind.folder => () {
      for (final feed in _shownFeeds) {
        if (feed.folder == _selection.folderName && feed.unreadCount > 0) {
          return true;
        }
      }
      return false;
    }(),
    FeedLibraryFilterKind.feed =>
      _selection.feedId != null && _state.unreadCountOf(_selection.feedId!) > 0,
  };

  /// Entries matching [selection] and [entryFilter], sorted newest-first.
  List<FeedEntry> get visibleEntries {
    final feedsById = {for (final f in _state.feeds) f.id: f};
    final filtered = <FeedEntry>[];
    for (final entry in _state.entries) {
      if (!_matchesSelection(entry, feedsById)) continue;
      if (!_matchesEntryFilter(entry)) continue;
      filtered.add(entry);
    }
    filtered.sort((a, b) {
      final cmp = b.effectiveTimestamp.compareTo(a.effectiveTimestamp);
      return cmp != 0 ? cmp : b.id.compareTo(a.id);
    });
    return List.unmodifiable(filtered);
  }

  bool _matchesSelection(
    FeedEntry entry,
    Map<int, FeedSubscription> feedsById,
  ) {
    if (feedsById[entry.feedId]?.hidden ?? false) return false;
    switch (_selection.kind) {
      case FeedLibraryFilterKind.allUnread:
      case FeedLibraryFilterKind.allArticles:
      case FeedLibraryFilterKind.starred:
        return true;
      case FeedLibraryFilterKind.folder:
        return feedsById[entry.feedId]?.folder == _selection.folderName;
      case FeedLibraryFilterKind.feed:
        return entry.feedId == _selection.feedId;
    }
  }

  bool _matchesEntryFilter(FeedEntry entry) => switch (_entryFilter) {
    FeedEntryFilter.unread => !entry.read,
    FeedEntryFilter.all => true,
    FeedEntryFilter.starred => entry.starred,
  };

  /// Hydrates from the offline cache immediately, then refreshes from Quark.
  Future<void> refresh() {
    final existing = _inFlightRefresh;
    if (existing != null) return existing;
    final run = _runRefresh();
    _inFlightRefresh = run;
    return run.whenComplete(() {
      if (identical(_inFlightRefresh, run)) {
        _inFlightRefresh = null;
      }
    });
  }

  Future<void> _runRefresh() async {
    await _hydrateFromCache();
    if (_disposed) return;

    try {
      await _state.ensureLoaded();
      if (_state.hasPendingOperations) {
        await _state.flushPending();
      }
      await _state.refresh(limit: defaultFetchLimit);
      await _supplementScopeEntries(_selection);
      if (_disposed) return;
      _isOffline = false;
      _error = null;
      _reconcileSelectionWithLoadedFeeds();
      await _persistCacheSnapshot();
      _notify();
    } catch (e) {
      if (_disposed) return;
      if (isQuarkUnreachableError(e)) {
        _isOffline = true;
        _error = (_state.feeds.isEmpty && _state.entries.isEmpty) ? e : null;
      } else if (_state.feeds.isEmpty && _state.entries.isEmpty) {
        _error = e;
      }
      _notify();
    }
  }

  Future<void> _hydrateFromCache() async {
    if (_hydratedCache) return;
    _hydratedCache = true;
    await _state.ensureLoaded();
    final policies = await _offlineCache.loadImagePolicies();
    final snapshot = await _offlineCache.loadCache();
    if (_disposed) return;

    _imagePolicies = Map.unmodifiable(policies);
    if (snapshot != null && _state.feeds.isEmpty && _state.entries.isEmpty) {
      _suppressStatePersistence = true;
      try {
        _state.setFeeds(snapshot.feeds);
        _state.setEntries(snapshot.entries);
      } finally {
        _suppressStatePersistence = false;
      }
    }
    _notify();
  }

  Future<void> _supplementScopeEntries(FeedSelection selection) async {
    final loader = _listEntries;
    if (loader == null) return;
    FeedEntryListResult? extra;
    switch (selection.kind) {
      case FeedLibraryFilterKind.feed when selection.feedId != null:
        extra = await loader(
          feedId: selection.feedId,
          limit: defaultFetchLimit,
        );
      case FeedLibraryFilterKind.folder when selection.folderName != null:
        extra = await loader(
          folder: selection.folderName,
          limit: defaultFetchLimit,
        );
      case FeedLibraryFilterKind.starred:
        extra = await loader(starredOnly: true, limit: defaultFetchLimit);
      case FeedLibraryFilterKind.allUnread:
      case FeedLibraryFilterKind.allArticles:
      case FeedLibraryFilterKind.folder:
      case FeedLibraryFilterKind.feed:
        return;
    }
    if (_disposed || extra.entries.isEmpty) return;
    _suppressStatePersistence = true;
    try {
      _state.setEntries(extra.entries, replace: false);
    } finally {
      _suppressStatePersistence = false;
    }
  }

  void _reconcileSelectionWithLoadedFeeds() {
    if (_selection.kind == FeedLibraryFilterKind.feed &&
        _selection.feedId != null &&
        !(_shownFeeds.any((f) => f.id == _selection.feedId))) {
      _selection = const FeedSelection.allUnread();
      _entryFilter = FeedEntryFilter.unread;
    }
    if (_selection.kind == FeedLibraryFilterKind.folder &&
        _selection.folderName != null &&
        !_shownFeeds.any((f) => f.folder == _selection.folderName)) {
      _selection = const FeedSelection.allUnread();
      _entryFilter = FeedEntryFilter.unread;
    }
  }

  Future<void> _persistCacheSnapshot() async {
    if (_disposed) return;
    await _offlineCache.saveCache(feeds: _state.feeds, entries: _state.entries);
  }

  /// Selects a library view and moves narrow layouts to the entry list.
  void selectLibrary(FeedSelection next) {
    _selection = next;
    _entryFilter = switch (next.kind) {
      FeedLibraryFilterKind.allUnread => FeedEntryFilter.unread,
      FeedLibraryFilterKind.allArticles => FeedEntryFilter.all,
      FeedLibraryFilterKind.starred => FeedEntryFilter.starred,
      FeedLibraryFilterKind.folder ||
      FeedLibraryFilterKind.feed => FeedEntryFilter.all,
    };
    _narrowPane = FeedNarrowPane.entries;
    if (_selectedEntryId != null &&
        !visibleEntries.any((e) => e.id == _selectedEntryId)) {
      _selectedEntryId = null;
    }
    _notify();
    if (!_isOffline) {
      unawaited(
        _supplementScopeEntries(next).then((_) => _persistCacheSnapshot()),
      );
    }
  }

  /// Changes the entry list filter pill.
  void setEntryFilter(FeedEntryFilter filter) {
    _entryFilter = filter;
    if (_selection.kind == FeedLibraryFilterKind.allUnread ||
        _selection.kind == FeedLibraryFilterKind.allArticles ||
        _selection.kind == FeedLibraryFilterKind.starred) {
      _selection = switch (filter) {
        FeedEntryFilter.unread => const FeedSelection.allUnread(),
        FeedEntryFilter.all => const FeedSelection.allArticles(),
        FeedEntryFilter.starred => const FeedSelection.starred(),
      };
    }
    _notify();
  }

  /// Opens [entry] in the article reader and marks unread articles read.
  Future<void> openEntry(FeedEntry entry) async {
    _selectedEntryId = entry.id;
    _narrowPane = FeedNarrowPane.article;
    _notify();
    if (!entry.read) {
      await setEntryRead(entry.id, true);
    }
  }

  /// Returns from article view to entry list in narrow drill-down mode.
  void backToEntries() {
    _narrowPane = FeedNarrowPane.entries;
    _notify();
  }

  /// Returns from entry list to library in narrow drill-down mode.
  void backToLibrary() {
    _narrowPane = FeedNarrowPane.library;
    _notify();
  }

  /// Updates wide-mode library sidebar collapsed state.
  void setSidebarCollapsed(bool collapsed) {
    _isSidebarCollapsed = collapsed;
    _notify();
  }

  /// Updates wide-mode library sidebar width.
  void setLibraryWidth(double width) {
    _libraryWidth = width;
    _notify();
  }

  /// Updates wide-mode entry list pane width.
  void setEntriesWidth(double width) {
    _entriesWidth = width;
    _notify();
  }

  /// Explicitly marks [entryId] read or unread through [FeedStateController].
  Future<void> setEntryRead(int entryId, bool read) async {
    await _state.setRead(entryId, read);
    await _persistCacheSnapshot();
  }

  /// Toggles read/unread state on [entryId].
  Future<void> toggleEntryRead(int entryId) async {
    final entry = _state.entryById(entryId);
    if (entry == null) return;
    await setEntryRead(entryId, !entry.read);
  }

  /// Toggles starred state on [entryId].
  Future<void> toggleEntryStarred(int entryId) async {
    final entry = _state.entryById(entryId);
    if (entry == null) return;
    await _state.setStarred(entryId, !entry.starred);
    await _persistCacheSnapshot();
  }

  /// Marks all matching unread entries read in one operation (or queues
  /// persistently when offline).
  Future<void> markAllRead({int? feedId, String? folder}) async {
    await _state.markAllRead(feedId: feedId, folder: folder);
    await _persistCacheSnapshot();
  }

  /// Marks all unread entries in the active library scope as read.
  Future<void> markCurrentScopeRead() => switch (_selection.kind) {
    FeedLibraryFilterKind.feed when _selection.feedId != null => markAllRead(
      feedId: _selection.feedId,
    ),
    FeedLibraryFilterKind.folder when _selection.folderName != null =>
      markAllRead(folder: _selection.folderName),
    FeedLibraryFilterKind.allUnread ||
    FeedLibraryFilterKind.allArticles => markAllRead(),
    FeedLibraryFilterKind.starred ||
    FeedLibraryFilterKind.folder ||
    FeedLibraryFilterKind.feed => Future.value(),
  };

  /// Polls all subscriptions now and refreshes entries.
  Future<FeedSyncRunSummary> syncAll() async {
    _isSyncing = true;
    _syncingFeedId = null;
    _notify();
    try {
      final summary = await _syncAllFeeds();
      await refresh();
      return summary;
    } finally {
      if (!_disposed) {
        _isSyncing = false;
        _syncingFeedId = null;
        _notify();
      }
    }
  }

  /// Polls a single subscription now and refreshes entries.
  Future<FeedSyncSummary> syncFeed(int feedId) async {
    _isSyncing = true;
    _syncingFeedId = feedId;
    _notify();
    try {
      final summary = await _syncFeed(feedId);
      await refresh();
      return summary;
    } finally {
      if (!_disposed) {
        _isSyncing = false;
        _syncingFeedId = null;
        _notify();
      }
    }
  }

  /// Subscribes to a feed URL (with optional site auto-discovery), or with
  /// [groupIds] publishes it to those groups (admin only, #5175). Throws
  /// [FeedCandidatesException] on HTTP 409 when a page offers multiple feeds.
  Future<FeedSubscription> subscribe({
    required String url,
    String name = '',
    String folder = '',
    bool discover = true,
    List<int> groupIds = const [],
  }) async {
    final created = await _addFeed(
      url: url,
      name: name,
      folder: folder,
      discover: discover,
      groupIds: groupIds,
    );
    try {
      await _syncFeed(created.id);
    } catch (_) {
      // Best-effort initial sync: subscription is still persisted.
    }
    _selection = FeedSelection.feed(created.id);
    _entryFilter = FeedEntryFilter.all;
    _narrowPane = FeedNarrowPane.entries;
    await refresh();
    return created;
  }

  /// Applies a `/feeds?feedId=<id>` route target (or resets to All Unread when
  /// [feedId] is null) and optionally dismisses matching feed notifications
  /// (#3717).
  void applyRouteFeedId(
    int? feedId, {
    bool notify = true,
    bool dismiss = true,
  }) {
    if (feedId != null && feedId > 0) {
      _selection = FeedSelection.feed(feedId);
      _entryFilter = FeedEntryFilter.all;
      _narrowPane = FeedNarrowPane.entries;
      if (_selectedEntryId != null &&
          !visibleEntries.any((e) => e.id == _selectedEntryId)) {
        _selectedEntryId = null;
      }
      if (notify) {
        _notify();
      }
      if (!_isOffline) {
        unawaited(
          _supplementScopeEntries(
            _selection,
          ).then((_) => _persistCacheSnapshot()),
        );
      }
    } else if (notify) {
      selectLibrary(const FeedSelection.allUnread());
    } else {
      _selection = const FeedSelection.allUnread();
      _entryFilter = FeedEntryFilter.unread;
      _narrowPane = FeedNarrowPane.library;
    }
    if (dismiss) {
      unawaited(dismissFeedNotifications(feedId: feedId));
    }
  }

  /// Dismisses active feed notification batches for the caller, optionally
  /// scoped to [feedId].
  Future<void> dismissFeedNotifications({int? feedId}) async {
    final dismiss = _dismissNotifications;
    if (dismiss == null) return;
    try {
      await dismiss(feedId: feedId);
    } catch (e) {
      debugPrint('[feeds_controller.dart] Failed to dismiss notifications: $e');
    }
  }

  /// Renames, moves [feedId] into [folder] (empty clears the label/folder),
  /// updates its notification mode, or sets the groups it is published to
  /// (admin only; an empty list unpublishes it, #5175). A feed the account no
  /// longer sees afterwards leaves the selection when the library reloads.
  Future<void> renameOrMoveFeed(
    int feedId, {
    required String name,
    required String folder,
    FeedNotifyMode? notifyMode,
    List<int>? groupIds,
  }) async {
    await _updateFeed(
      feedId,
      name: name,
      folder: folder,
      notifyMode: notifyMode,
      groupIds: groupIds,
    );
    await refresh();
  }

  /// Updates [feedId]'s per-feed notification mode (#3717).
  Future<void> setFeedNotifyMode(int feedId, FeedNotifyMode notifyMode) async {
    await _updateFeed(feedId, notifyMode: notifyMode);
    await refresh();
  }

  /// Unsubscribes from [feedId] (an admin removes a published feed for
  /// everyone who sees it) and updates local selection/cache.
  Future<void> unsubscribeFeed(int feedId) async {
    await _deleteFeed(feedId);
    await _leaveFeed(feedId);
  }

  /// Hides published [feedId] from this account (#5175).
  Future<void> hideFeed(int feedId) async {
    await _hideFeed(feedId);
    await _leaveFeed(feedId);
  }

  /// Shows hidden published [feedId] again (#5175).
  Future<void> showFeed(int feedId) async {
    await _showFeed(feedId);
    await refresh();
  }

  /// Moves the selection off [feedId] once it leaves the library, then
  /// refreshes.
  Future<void> _leaveFeed(int feedId) async {
    if (_selection.kind == FeedLibraryFilterKind.feed &&
        _selection.feedId == feedId) {
      _selection = const FeedSelection.allUnread();
      _entryFilter = FeedEntryFilter.unread;
      _narrowPane = FeedNarrowPane.library;
    }
    if (selectedEntry?.feedId == feedId) {
      _selectedEntryId = null;
    }
    await refresh();
  }

  /// Exports all subscriptions owned by the caller as OPML 2.0 XML bytes (#3718).
  Future<Uint8List> exportSubscriptionsOpml() async {
    _isExportingOpml = true;
    _notify();
    try {
      return await _exportOpml();
    } finally {
      if (!_disposed) {
        _isExportingOpml = false;
        _notify();
      }
    }
  }

  /// Previews an OPML document without mutating subscriptions (#3718).
  Future<OpmlPreviewResult> previewOpml(Uint8List bytes) =>
      _previewOpmlImport(bytes);

  /// Imports OPML subscriptions and refreshes the library when any feed was added (#3718).
  Future<OpmlImportResult> importOpmlSubscriptions(Uint8List bytes) async {
    final result = await _importOpml(bytes);
    if (result.added > 0) {
      await refresh();
    }
    return result;
  }

  void _onStateChanged() {
    if (_disposed) return;
    if (!_suppressStatePersistence &&
        (_state.feeds.isNotEmpty || _state.entries.isNotEmpty)) {
      unawaited(_persistCacheSnapshot());
    }
    _notify();
  }

  void _onEvent(FileEvent event) {
    if (_disposed) return;
    if (event.kind == 'feed_changed' || event.kind == 'feed_synced') {
      unawaited(refresh());
    }
  }

  static int _compareFeeds(FeedSubscription a, FeedSubscription b) {
    final cmp = a.displayTitle.toLowerCase().compareTo(
      b.displayTitle.toLowerCase(),
    );
    return cmp != 0 ? cmp : a.id.compareTo(b.id);
  }

  void _notify() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _eventsSub?.cancel();
    _state.removeListener(_onStateChanged);
    super.dispose();
  }
}
