import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/feeds_controller.dart';
import 'package:quark/models/feed.dart';
import 'package:quark/widgets/feeds/feed_dedupe_anomaly_banner.dart';
import 'package:quark/widgets/feeds/feed_entry_row.dart';
import 'package:quark/widgets/feeds/feed_failing_banner.dart';
import 'package:quark/widgets/feeds/feed_offline_banner.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Middle/entry-list pane showing scoped feed articles, filter pills, status
/// banners (offline cache & failing feeds), and Mark-all-read action (#3716).
class FeedEntryListPane extends StatelessWidget {
  /// Creates the entry list pane.
  const FeedEntryListPane({
    required this.title,
    required this.entryFilter,
    required this.entries,
    required this.selectedEntryId,
    required this.canMarkAllRead,
    required this.isOffline,
    required this.pendingOperationsCount,
    required this.failingFeeds,
    required this.isSyncing,
    required this.feedNameForId,
    required this.onFilterChanged,
    required this.onMarkAllRead,
    required this.onOpenEntry,
    required this.onToggleEntryRead,
    required this.onToggleEntryStarred,
    required this.onRefresh,
    required this.onRetrySync,
    this.dedupeAnomalyFeeds = const [],
    this.onBack,
    this.onReopenSidebar,
    super.key,
  });

  /// Header label for the active library selection.
  final String title;

  /// Active entry status filter (`unread`, `all`, `starred`).
  final FeedEntryFilter entryFilter;

  /// Filtered, newest-first list of entries to render.
  final List<FeedEntry> entries;

  /// ID of the entry currently open in the reader, or null.
  final int? selectedEntryId;

  /// Whether at least one unread entry exists in the active scope.
  final bool canMarkAllRead;

  /// Whether Quark is currently unreachable and cached entries are shown.
  final bool isOffline;

  /// Queued offline read/starred mutations waiting to sync.
  final int pendingOperationsCount;

  /// Subscriptions in the active view currently failing sync.
  final List<FeedSubscription> failingFeeds;

  /// Subscriptions in the active view with a recent dedupe anomaly.
  final List<FeedSubscription> dedupeAnomalyFeeds;

  /// Whether a feed sync is currently in progress.
  final bool isSyncing;

  /// Looks up a feed's display name for [FeedEntry.feedId].
  final String Function(int feedId) feedNameForId;

  /// Called when the user switches the Unread / All / Starred filter pill.
  final ValueChanged<FeedEntryFilter> onFilterChanged;

  /// Marks all unread entries in the active scope as read.
  final VoidCallback onMarkAllRead;

  /// Opens an article in the reader (and marks unread entries read).
  final ValueChanged<FeedEntry> onOpenEntry;

  /// Toggles an article's read state.
  final ValueChanged<int> onToggleEntryRead;

  /// Toggles an article's starred state.
  final ValueChanged<int> onToggleEntryStarred;

  /// Pull-to-refresh / offline retry callback.
  final Future<void> Function() onRefresh;

  /// Retries syncing a failing feed or all failing feeds.
  final void Function(int? feedId) onRetrySync;

  /// Optional back action shown in narrow (< 900dp) drill-down mode.
  final VoidCallback? onBack;

  /// Optional button to reopen the collapsed library sidebar in wide mode.
  final VoidCallback? onReopenSidebar;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final filterLabels = const [
      (
        value: FeedEntryFilter.unread,
        key: ValueKey('feed_filter_unread'),
        label: 'Unread',
      ),
      (
        value: FeedEntryFilter.all,
        key: ValueKey('feed_filter_all'),
        label: 'All',
      ),
      (
        value: FeedEntryFilter.starred,
        key: ValueKey('feed_filter_starred'),
        label: 'Starred',
      ),
    ];

    return ColoredBox(
      color: tokens.background,
      child: Column(
        children: [
          Container(
            padding: EdgeInsets.symmetric(
              horizontal: tokens.spacingSm,
              vertical: tokens.spacingXs,
            ),
            decoration: BoxDecoration(
              border: Border(bottom: BorderSide(color: tokens.border)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: tokens.spacingXs,
              children: [
                Row(
                  spacing: tokens.spacingXs,
                  children: [
                    if (onBack != null)
                      IconButton(
                        key: const ValueKey('feeds_entries_back'),
                        icon: const Icon(QuarkIcons.arrow_back),
                        tooltip: 'Back to library',
                        onPressed: onBack,
                      )
                    else if (onReopenSidebar != null)
                      IconButton(
                        key: const ValueKey('feeds_reopen_sidebar'),
                        icon: const Icon(QuarkIcons.menu_open),
                        tooltip: 'Show feed library',
                        onPressed: onReopenSidebar,
                      ),
                    Expanded(
                      child: Padding(
                        padding: EdgeInsets.symmetric(
                          horizontal: tokens.spacingXs,
                        ),
                        child: Text(
                          title,
                          key: const ValueKey('feeds_entries_title'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w600,
                            color: tokens.foreground,
                          ),
                        ),
                      ),
                    ),
                    IconButton(
                      key: const ValueKey('feeds_mark_all_read'),
                      icon: const Icon(QuarkIcons.done_all),
                      tooltip: 'Mark all read',
                      onPressed: canMarkAllRead ? onMarkAllRead : null,
                    ),
                  ],
                ),
                Padding(
                  padding: EdgeInsets.only(
                    left: tokens.spacingXs,
                    right: tokens.spacingXs,
                    bottom: tokens.spacingXs,
                  ),
                  child: QuarkSegmentedChoice<FeedEntryFilter>(
                    segments: [
                      for (final option in filterLabels)
                        ButtonSegment(
                          value: option.value,
                          label: Text(
                            option.label,
                            key: option.key,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                    ],
                    selected: entryFilter,
                    onChanged: onFilterChanged,
                  ),
                ),
              ],
            ),
          ),
          if (isOffline)
            FeedOfflineBanner(
              pendingCount: pendingOperationsCount,
              onRetry: onRefresh,
            ),
          FeedFailingBanner(
            failingFeeds: failingFeeds,
            isSyncing: isSyncing,
            onRetrySync: onRetrySync,
          ),
          FeedDedupeAnomalyBanner(anomalyFeeds: dedupeAnomalyFeeds),
          Expanded(
            child: RefreshIndicator(
              onRefresh: onRefresh,
              child: entries.isEmpty
                  ? LayoutBuilder(
                      builder: (context, constraints) => SingleChildScrollView(
                        physics: const AlwaysScrollableScrollPhysics(),
                        child: ConstrainedBox(
                          constraints: BoxConstraints(
                            minHeight: constraints.maxHeight,
                          ),
                          child: EmptyStateWidget(
                            icon: QuarkIcons.article_outlined,
                            headline: switch (entryFilter) {
                              FeedEntryFilter.unread => 'No unread articles',
                              FeedEntryFilter.starred => 'No starred articles',
                              FeedEntryFilter.all => 'No articles yet',
                            },
                            subtext: switch (entryFilter) {
                              FeedEntryFilter.unread =>
                                'Switch to All to revisit articles you have already read.',
                              FeedEntryFilter.starred =>
                                'Star an article to save it here for quick reference.',
                              FeedEntryFilter.all =>
                                'Pull down or sync to fetch new posts from your feeds.',
                            },
                            action: entryFilter == FeedEntryFilter.unread
                                ? OutlinedButton(
                                    key: const ValueKey('feeds_empty_show_all'),
                                    onPressed: () =>
                                        onFilterChanged(FeedEntryFilter.all),
                                    child: const Text('Show all articles'),
                                  )
                                : null,
                          ),
                        ),
                      ),
                    )
                  : ListView.separated(
                      physics: const AlwaysScrollableScrollPhysics(),
                      itemCount: entries.length,
                      separatorBuilder: (context, index) => Divider(
                        height: 1,
                        thickness: 1,
                        color: tokens.border,
                      ),
                      itemBuilder: (context, index) {
                        final entry = entries[index];
                        return FeedEntryRow(
                          entry: entry,
                          feedName: feedNameForId(entry.feedId),
                          selected: entry.id == selectedEntryId,
                          onTap: () => onOpenEntry(entry),
                          onToggleRead: () => onToggleEntryRead(entry.id),
                          onToggleStarred: () => onToggleEntryStarred(entry.id),
                        );
                      },
                    ),
            ),
          ),
        ],
      ),
    );
  }
}
