import 'dart:async';
import 'dart:typed_data';

import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/feeds_controller.dart';
import 'package:quark/models/feed.dart';
import 'package:quark/router.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/feed_offline_cache.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/utils/auto_refresh_mixin.dart';
import 'package:quark/utils/connection_error.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/widgets/feeds/feed_article_pane.dart';
import 'package:quark/widgets/feeds/feed_edit_dialog.dart';
import 'package:quark/widgets/feeds/feed_entry_list_pane.dart';
import 'package:quark/widgets/feeds/feed_library_pane.dart';
import 'package:quark/widgets/feeds/feed_opml_import_dialog.dart';
import 'package:quark/widgets/feeds/feed_subscribe_dialog.dart';
import 'package:quark/widgets/feeds/feeds_layout.dart';
import 'package:quark/widgets/layout/app_drawer.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Top-level Feeds reader page: library with folders and unread counts,
/// offline article cache, failing-feed visibility, and proxied remote content
/// (#3716).
class FeedsPage extends StatefulWidget {
  /// Creates the Feeds page. Tests may inject custom [controller],
  /// [onOpenLink], [onPickOpmlFile], and [onSaveBytesToFile] callbacks.
  const FeedsPage({
    this.controller,
    this.initialFeedId,
    this.onOpenLink,
    this.onPickOpmlFile,
    this.onSaveBytesToFile,
    super.key,
  });

  /// Optional controller override for widget tests.
  final FeedsController? controller;

  /// Optional feed ID from `/feeds?feedId=<id>` to select directly.
  final int? initialFeedId;

  /// Optional external link launcher override for tests.
  final Future<void> Function(Uri uri)? onOpenLink;

  /// Optional OPML file picker override for widget tests.
  final Future<PickedOpmlFile?> Function()? onPickOpmlFile;

  /// Optional file-save override for widget tests.
  final Future<String?> Function(Uint8List bytes, String fileName)?
  onSaveBytesToFile;

  @override
  State<FeedsPage> createState() => _FeedsPageState();
}

class _FeedsPageState extends State<FeedsPage>
    with WidgetsBindingObserver, AutoRefreshMixin {
  late final FeedsController _controller;
  late final bool _ownsController;

  @override
  void initState() {
    _ownsController = widget.controller == null;
    _controller = widget.controller ?? FeedsController();
    if (widget.initialFeedId != null && widget.initialFeedId! > 0) {
      _controller.applyRouteFeedId(
        widget.initialFeedId,
        notify: false,
        dismiss: false,
      );
    }
    super.initState();
    unawaited(
      _controller.dismissFeedNotifications(feedId: widget.initialFeedId),
    );
  }

  @override
  void didUpdateWidget(covariant FeedsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.initialFeedId != oldWidget.initialFeedId) {
      _controller.applyRouteFeedId(widget.initialFeedId);
    }
  }

  @override
  void dispose() {
    if (_ownsController) {
      _controller.dispose();
    }
    super.dispose();
  }

  @override
  Future<void> refresh() => _controller.refresh();

  void _showErrorSnackBar(Object error, String action) {
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(Errors.message(error, action))));
  }

  Future<void> _handleSyncAll() async {
    try {
      await _controller.syncAll();
    } catch (e) {
      _showErrorSnackBar(e, 'sync feeds');
    }
  }

  Future<void> _handleSyncFeed(int feedId) async {
    try {
      await _controller.syncFeed(feedId);
    } catch (e) {
      _showErrorSnackBar(e, 'sync feed');
    }
  }

  Future<void> _handleRetrySync(int? feedId) async {
    if (feedId != null) {
      await _handleSyncFeed(feedId);
    } else {
      await _handleSyncAll();
    }
  }

  Future<void> _handleMarkAllRead({int? feedId, String? folder}) async {
    try {
      await _controller.markAllRead(feedId: feedId, folder: folder);
    } catch (e) {
      _showErrorSnackBar(e, 'mark articles read');
    }
  }

  Future<void> _handleMarkCurrentScopeRead() async {
    try {
      await _controller.markCurrentScopeRead();
    } catch (e) {
      _showErrorSnackBar(e, 'mark articles read');
    }
  }

  Future<void> _handleSetImagePolicy(int feedId, FeedImagePolicy policy) async {
    try {
      await _controller.setImagePolicy(feedId, policy);
    } catch (e) {
      _showErrorSnackBar(e, 'save image preference');
    }
  }

  /// The groups an admin can publish to, or null for anyone else and when
  /// they cannot be read, which a snack bar reports.
  Future<List<PrincipalItem>?> _publishGroups() async {
    if (!_controller.isAdmin) return null;
    try {
      return await _controller.publishGroups();
    } catch (e) {
      _showErrorSnackBar(e, 'load the groups');
      return null;
    }
  }

  Future<void> _openSubscribeDialog() async {
    final groups = await _publishGroups();
    if (!mounted) return;
    await showFeedSubscribeDialog(
      context,
      existingFolders: _controller.existingFolders,
      publishGroups: groups,
      onSubscribe:
          ({
            required url,
            required name,
            required folder,
            required discover,
            required groupIds,
          }) => _controller.subscribe(
            url: url,
            name: name,
            folder: folder,
            discover: discover,
            groupIds: groupIds,
          ),
    );
  }

  Future<void> _openImportOpmlDialog() async {
    await showFeedOpmlImportDialog(
      context,
      onPreview: _controller.previewOpml,
      onImport: _controller.importOpmlSubscriptions,
      onPickFile: widget.onPickOpmlFile ?? pickOpmlFile,
    );
  }

  Future<void> _handleExportOpml() async {
    try {
      final bytes = await _controller.exportSubscriptionsOpml();
      final saver = widget.onSaveBytesToFile ?? FilesService.saveBytesToFile;
      final saved = await saver(bytes, 'quark-feeds.opml');
      if (saved != null && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Exported quark-feeds.opml')),
        );
      }
    } catch (e) {
      _showErrorSnackBar(e, 'export subscriptions');
    }
  }

  Future<void> _openEditFeedDialog(FeedSubscription feed) async {
    final groups = await _publishGroups();
    if (!mounted) return;
    await showFeedEditDialog(
      context,
      feed: feed,
      existingFolders: _controller.existingFolders,
      showNotifications: !feed.published,
      publishGroups: groups,
      onSave:
          ({
            required name,
            required folder,
            required notifyMode,
            required groupIds,
          }) => _controller.renameOrMoveFeed(
            feed.id,
            name: name,
            folder: folder,
            notifyMode: notifyMode,
            groupIds: groupIds,
          ),
    );
  }

  Future<void> _confirmUnsubscribe(FeedSubscription feed) async {
    final published = feed.published;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => ConfirmDeleteDialog(
        title: published
            ? 'Remove ${feed.displayTitle}?'
            : 'Unsubscribe from ${feed.displayTitle}?',
        body: published
            ? 'This removes the feed and its synced articles for everyone it is published to.'
            : 'This removes the subscription and its synced articles from your Quark.',
        keyPrefix: published ? 'feed_remove' : 'feed_unsubscribe',
        confirmLabel: published ? 'Remove feed' : 'Unsubscribe',
        onConfirm: () => Navigator.of(ctx).pop(true),
        onCancel: () => Navigator.of(ctx).pop(false),
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      await _controller.unsubscribeFeed(feed.id);
    } catch (e) {
      _showErrorSnackBar(
        e,
        published ? 'remove the feed' : 'unsubscribe from feed',
      );
    }
  }

  Future<void> _handleHideFeed(FeedSubscription feed) async {
    try {
      await _controller.hideFeed(feed.id);
    } catch (e) {
      _showErrorSnackBar(e, 'hide the feed');
    }
  }

  Future<void> _handleShowFeed(FeedSubscription feed) async {
    try {
      await _controller.showFeed(feed.id);
    } catch (e) {
      _showErrorSnackBar(e, 'show the feed');
    }
  }

  String _feedNameForId(int feedId) =>
      _controller.feedById(feedId)?.displayTitle ?? '';

  @override
  Widget build(BuildContext context) {
    final isNarrow = QuarkSplitView.isCollapsed(context);

    return ListenableBuilder(
      listenable: _controller,
      builder: (context, _) {
        final selectedEntry = _controller.selectedEntry;
        final activeEntryPolicy = selectedEntry == null
            ? FeedImagePolicy.proxy
            : _controller.imagePolicyForFeed(selectedEntry.feedId);
        final fatalError = _controller.error;
        final showFatal =
            fatalError != null &&
            _controller.feeds.isEmpty &&
            _controller.visibleEntries.isEmpty;

        return QuarkPageScaffold(
          title: 'Feeds',
          icon: QuarkIcons.rss_feed,
          onRefresh: manualRefresh,
          isRefreshing: isRefreshing,
          drawer: const AppDrawer(activeSection: QuarkDrawerSection.feeds),
          actions: [
            QuarkBarChip(
              key: const ValueKey('feeds_subscribe'),
              icon: QuarkIcons.add,
              label: 'Subscribe',
              onPressed: _openSubscribeDialog,
            ),
            QuarkBarIconButton(
              key: const ValueKey('feeds_sync_all'),
              icon: QuarkIcons.cloud_sync_outlined,
              tooltip: 'Sync all feeds',
              isBusy:
                  _controller.isSyncing && _controller.syncingFeedId == null,
              onPressed: _controller.isSyncing ? null : _handleSyncAll,
            ),
          ],
          body: showFatal
              ? RefreshIndicator(
                  onRefresh: manualRefresh,
                  child: LayoutBuilder(
                    builder: (context, constraints) => SingleChildScrollView(
                      physics: const AlwaysScrollableScrollPhysics(),
                      child: ConstrainedBox(
                        constraints: BoxConstraints(
                          minHeight: constraints.maxHeight,
                        ),
                        child: isQuarkUnreachableError(fatalError)
                            ? QuarkDisconnectedView(
                                hostAddress: AppSettings.instance.activeHost,
                                onRetry: manualRefresh,
                                onManageHosts: () =>
                                    context.go(AppRoutes.settings),
                              )
                            : EmptyStateWidget(
                                icon: QuarkIcons.error_outline,
                                headline: Errors.message(
                                  fatalError,
                                  'load feeds',
                                ),
                                action: FilledButton(
                                  onPressed: manualRefresh,
                                  child: const Text('Try again'),
                                ),
                              ),
                      ),
                    ),
                  ),
                )
              : FeedsLayout(
                  narrowPane: _controller.narrowPane,
                  libraryWidth: _controller.libraryWidth,
                  entriesWidth: _controller.entriesWidth,
                  isSidebarCollapsed: _controller.isSidebarCollapsed,
                  onLibraryWidthChanged: _controller.setLibraryWidth,
                  onEntriesWidthChanged: _controller.setEntriesWidth,
                  onSidebarCollapsedChanged: _controller.setSidebarCollapsed,
                  onBackToEntries: _controller.backToEntries,
                  onBackToLibrary: _controller.backToLibrary,
                  library: FeedLibraryPane(
                    selection: _controller.selection,
                    totalUnreadCount: _controller.totalUnreadCount,
                    starredCount: _controller.starredCount,
                    folders: _controller.folders,
                    unfiledFeeds: _controller.unfiledFeeds,
                    isFolderCollapsed: _controller.isFolderCollapsed,
                    syncingFeedId: _controller.syncingFeedId,
                    imagePolicyForFeed: _controller.imagePolicyForFeed,
                    onRefresh: manualRefresh,
                    onSelect: _controller.selectLibrary,
                    onToggleFolderCollapsed: _controller.toggleFolderCollapsed,
                    onMarkFolderRead: (folder) =>
                        _handleMarkAllRead(folder: folder),
                    onSyncFeed: (feed) => _handleSyncFeed(feed.id),
                    onMarkFeedRead: (feed) =>
                        _handleMarkAllRead(feedId: feed.id),
                    onEditFeed: _openEditFeedDialog,
                    onToggleImagePolicy: _handleSetImagePolicy,
                    onUnsubscribeFeed: _confirmUnsubscribe,
                    onHideFeed: _handleHideFeed,
                    onShowFeed: _handleShowFeed,
                    hiddenFeeds: _controller.hiddenFeeds,
                    isAdmin: _controller.isAdmin,
                    onSubscribe: _openSubscribeDialog,
                    onImportOpml: _openImportOpmlDialog,
                    onExportOpml: _handleExportOpml,
                    isExportingOpml: _controller.isExportingOpml,
                  ),
                  entries: FeedEntryListPane(
                    title: _controller.selectionTitle,
                    entryFilter: _controller.entryFilter,
                    entries: _controller.visibleEntries,
                    selectedEntryId: _controller.selectedEntryId,
                    canMarkAllRead: _controller.canMarkCurrentScopeRead,
                    isOffline: _controller.isOffline,
                    pendingOperationsCount: _controller.pendingOperationsCount,
                    failingFeeds: _controller.failingFeedsInSelection,
                    dedupeAnomalyFeeds:
                        _controller.dedupeAnomalyFeedsInSelection,
                    isSyncing: _controller.isSyncing,
                    feedNameForId: _feedNameForId,
                    onFilterChanged: _controller.setEntryFilter,
                    onMarkAllRead: _handleMarkCurrentScopeRead,
                    onOpenEntry: (entry) =>
                        unawaited(_controller.openEntry(entry)),
                    onToggleEntryRead: (id) =>
                        unawaited(_controller.toggleEntryRead(id)),
                    onToggleEntryStarred: (id) =>
                        unawaited(_controller.toggleEntryStarred(id)),
                    onRefresh: manualRefresh,
                    onRetrySync: _handleRetrySync,
                    onBack: isNarrow ? _controller.backToLibrary : null,
                    onReopenSidebar:
                        (!isNarrow && _controller.isSidebarCollapsed)
                        ? () => _controller.setSidebarCollapsed(false)
                        : null,
                  ),
                  article: FeedArticlePane(
                    entry: selectedEntry,
                    feedName: selectedEntry == null
                        ? ''
                        : _feedNameForId(selectedEntry.feedId),
                    imagePolicy: activeEntryPolicy,
                    fetchImage: _controller.fetchImage,
                    onToggleRead: selectedEntry == null
                        ? () {}
                        : () => unawaited(
                            _controller.toggleEntryRead(selectedEntry.id),
                          ),
                    onToggleStarred: selectedEntry == null
                        ? () {}
                        : () => unawaited(
                            _controller.toggleEntryStarred(selectedEntry.id),
                          ),
                    onToggleImagePolicy: selectedEntry == null
                        ? () {}
                        : () => _handleSetImagePolicy(
                            selectedEntry.feedId,
                            activeEntryPolicy == FeedImagePolicy.proxy
                                ? FeedImagePolicy.block
                                : FeedImagePolicy.proxy,
                          ),
                    onBack: isNarrow ? _controller.backToEntries : null,
                    onOpenLink: widget.onOpenLink,
                  ),
                ),
        );
      },
    );
  }
}
