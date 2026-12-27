import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/feeds_controller.dart';
import 'package:quark/models/feed.dart';
import 'package:quark/services/feed_offline_cache.dart';
import 'package:quark/widgets/feeds/feed_folder_section.dart';
import 'package:quark/widgets/feeds/feed_hidden_section.dart';
import 'package:quark/widgets/feeds/feed_library_row.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Feed library sidebar showing smart views (**All Unread**, **All Articles**,
/// **Starred**), alphabetical folders with unread badges, unfiled feeds,
/// failing-feed warnings, and subscription actions (#3716), with the
/// published feeds the account hid in a collapsed section at the bottom
/// (#5175).
class FeedLibraryPane extends StatelessWidget {
  /// Creates the feed library sidebar pane.
  const FeedLibraryPane({
    required this.selection,
    required this.totalUnreadCount,
    required this.starredCount,
    required this.folders,
    required this.unfiledFeeds,
    required this.isFolderCollapsed,
    required this.syncingFeedId,
    required this.imagePolicyForFeed,
    required this.onRefresh,
    required this.onSelect,
    required this.onToggleFolderCollapsed,
    required this.onMarkFolderRead,
    required this.onSyncFeed,
    required this.onMarkFeedRead,
    required this.onEditFeed,
    required this.onToggleImagePolicy,
    required this.onUnsubscribeFeed,
    required this.onSubscribe,
    required this.onImportOpml,
    required this.onExportOpml,
    required this.onHideFeed,
    required this.onShowFeed,
    this.hiddenFeeds = const [],
    this.isAdmin = false,
    this.isExportingOpml = false,
    super.key,
  });

  /// Currently selected library scope.
  final FeedSelection selection;

  /// Total unread count shown on **All Unread**.
  final int totalUnreadCount;

  /// Total starred count shown on **Starred**.
  final int starredCount;

  /// Alphabetical folder groups.
  final List<FeedFolderGroup> folders;

  /// Subscriptions without a folder.
  final List<FeedSubscription> unfiledFeeds;

  /// Checks whether a folder is collapsed.
  final bool Function(String folder) isFolderCollapsed;

  /// Feed ID currently syncing, if any.
  final int? syncingFeedId;

  /// Looks up the active remote-image policy for a feed ID.
  final FeedImagePolicy Function(int feedId) imagePolicyForFeed;

  /// Pull-to-refresh callback.
  final Future<void> Function() onRefresh;

  /// Selects a smart view, folder, or feed.
  final ValueChanged<FeedSelection> onSelect;

  /// Toggles collapse state of a folder.
  final ValueChanged<String> onToggleFolderCollapsed;

  /// Marks all unread items in a folder read.
  final ValueChanged<String> onMarkFolderRead;

  /// Polls a single subscription now.
  final ValueChanged<FeedSubscription> onSyncFeed;

  /// Marks all unread items in a subscription read.
  final ValueChanged<FeedSubscription> onMarkFeedRead;

  /// Opens the rename / folder move dialog.
  final ValueChanged<FeedSubscription> onEditFeed;

  /// Updates the per-feed remote image policy.
  final void Function(int feedId, FeedImagePolicy policy) onToggleImagePolicy;

  /// Opens the unsubscribe confirmation dialog.
  final ValueChanged<FeedSubscription> onUnsubscribeFeed;

  /// Opens the Add Subscription dialog.
  final VoidCallback onSubscribe;

  /// Opens the OPML import dialog.
  final VoidCallback onImportOpml;

  /// Triggers exporting subscriptions as OPML 2.0.
  final VoidCallback onExportOpml;

  /// Hides a published feed from the account.
  final ValueChanged<FeedSubscription> onHideFeed;

  /// Shows a hidden published feed again.
  final ValueChanged<FeedSubscription> onShowFeed;

  /// Published feeds the account hid.
  final List<FeedSubscription> hiddenFeeds;

  /// Whether the signed-in account is an admin.
  final bool isAdmin;

  /// Whether an OPML export is currently in progress.
  final bool isExportingOpml;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final smartViews = [
      (
        key: const ValueKey('feed_smart_all_unread'),
        badgeKey: const ValueKey('feed_smart_all_unread_count'),
        label: 'All Unread',
        icon: QuarkIcons.mark_email_unread_outlined,
        selection: const FeedSelection.allUnread(),
        count: totalUnreadCount,
        selected: selection.kind == FeedLibraryFilterKind.allUnread,
      ),
      (
        key: const ValueKey('feed_smart_all_articles'),
        badgeKey: null,
        label: 'All Articles',
        icon: QuarkIcons.article_outlined,
        selection: const FeedSelection.allArticles(),
        count: 0,
        selected: selection.kind == FeedLibraryFilterKind.allArticles,
      ),
      (
        key: const ValueKey('feed_smart_starred'),
        badgeKey: const ValueKey('feed_smart_starred_count'),
        label: 'Starred',
        icon: QuarkIcons.star,
        selection: const FeedSelection.starred(),
        count: starredCount,
        selected: selection.kind == FeedLibraryFilterKind.starred,
      ),
    ];

    final hasSubscriptions = folders.isNotEmpty || unfiledFeeds.isNotEmpty;

    return ColoredBox(
      color: tokens.card,
      child: RefreshIndicator(
        onRefresh: onRefresh,
        child: ListView(
          padding: EdgeInsets.all(tokens.spacingSm),
          physics: const AlwaysScrollableScrollPhysics(),
          children: [
            for (final view in smartViews)
              Material(
                color: view.selected
                    ? tokens.primary.withValues(alpha: 0.12)
                    : null,
                borderRadius: BorderRadius.circular(tokens.radiusMd),
                child: InkWell(
                  mouseCursor: WidgetStateMouseCursor.clickable,
                  key: view.key,
                  onTap: () => onSelect(view.selection),
                  borderRadius: BorderRadius.circular(tokens.radiusMd),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(
                      minHeight: kMinInteractiveDimension,
                    ),
                    child: Padding(
                      padding: EdgeInsets.symmetric(
                        horizontal: tokens.spacingSm,
                        vertical: tokens.spacingXs,
                      ),
                      child: Row(
                        spacing: tokens.spacingSm,
                        children: [
                          Icon(
                            view.icon,
                            size: 18,
                            color: view.selected
                                ? tokens.primary
                                : tokens.secondaryForeground,
                          ),
                          Expanded(
                            child: Text(
                              view.label,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 14,
                                fontWeight: view.selected
                                    ? FontWeight.w600
                                    : FontWeight.w500,
                                color: view.selected
                                    ? tokens.primary
                                    : tokens.foreground,
                              ),
                            ),
                          ),
                          if (view.count > 0)
                            QuarkTintBadge(
                              key: view.badgeKey,
                              label: '${view.count}',
                              color: view.selected ? tokens.primary : null,
                              semanticLabel: '${view.count} ${view.label}',
                              dense: true,
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            SizedBox(height: tokens.spacingMd),
            Padding(
              padding: EdgeInsets.symmetric(horizontal: tokens.spacingSm),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      'SUBSCRIPTIONS',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        letterSpacing: 0.6,
                        color: tokens.secondaryForeground,
                      ),
                    ),
                  ),
                  QuarkMenuButton(
                    key: const ValueKey('feeds_opml_menu'),
                    tooltip: 'Import or export OPML',
                    entries: [
                      QuarkMenuEntry(
                        key: const ValueKey('feeds_import_opml'),
                        label: 'Import OPML…',
                        icon: QuarkIcons.import_file,
                        onSelected: onImportOpml,
                      ),
                      QuarkMenuEntry(
                        key: const ValueKey('feeds_export_opml'),
                        label: 'Export OPML',
                        icon: QuarkIcons.download_outlined,
                        busy: isExportingOpml,
                        onSelected: isExportingOpml ? null : onExportOpml,
                      ),
                    ],
                  ),
                ],
              ),
            ),
            SizedBox(height: tokens.spacingXs),
            if (!hasSubscriptions)
              Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: tokens.spacingSm,
                  vertical: tokens.spacingMd,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: tokens.spacingSm,
                  children: [
                    Text(
                      'No subscriptions yet.',
                      style: TextStyle(
                        fontSize: 13,
                        color: tokens.secondaryForeground,
                      ),
                    ),
                    Wrap(
                      spacing: tokens.spacingSm,
                      runSpacing: tokens.spacingSm,
                      children: [
                        FilledButton.icon(
                          key: const ValueKey('feed_empty_subscribe'),
                          onPressed: onSubscribe,
                          style: FilledButton.styleFrom(
                            minimumSize: const Size(
                              kMinInteractiveDimension,
                              kMinInteractiveDimension,
                            ),
                          ),
                          icon: const Icon(QuarkIcons.add, size: 18),
                          label: const Text('Subscribe'),
                        ),
                        OutlinedButton.icon(
                          key: const ValueKey('feed_empty_import_opml'),
                          onPressed: onImportOpml,
                          style: OutlinedButton.styleFrom(
                            minimumSize: const Size(
                              kMinInteractiveDimension,
                              kMinInteractiveDimension,
                            ),
                          ),
                          icon: const Icon(QuarkIcons.import_file, size: 18),
                          label: const Text('Import OPML'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            for (final folder in folders)
              FeedFolderSection(
                folder: folder,
                selection: selection,
                collapsed: isFolderCollapsed(folder.name),
                syncingFeedId: syncingFeedId,
                imagePolicyForFeed: imagePolicyForFeed,
                onSelectFolder: () =>
                    onSelect(FeedSelection.folder(folder.name)),
                onToggleCollapsed: () => onToggleFolderCollapsed(folder.name),
                onMarkFolderRead: () => onMarkFolderRead(folder.name),
                onSelectFeed: (feed) => onSelect(FeedSelection.feed(feed.id)),
                onSyncFeed: onSyncFeed,
                onMarkFeedRead: onMarkFeedRead,
                onEditFeed: onEditFeed,
                onToggleImagePolicy: onToggleImagePolicy,
                onUnsubscribeFeed: onUnsubscribeFeed,
                onHideFeed: onHideFeed,
                isAdmin: isAdmin,
              ),
            for (final feed in unfiledFeeds)
              FeedLibraryRow(
                feed: feed,
                selected:
                    selection.kind == FeedLibraryFilterKind.feed &&
                    selection.feedId == feed.id,
                imagePolicy: imagePolicyForFeed(feed.id),
                isSyncing: syncingFeedId == feed.id,
                indented: false,
                onSelect: () => onSelect(FeedSelection.feed(feed.id)),
                onSync: () => onSyncFeed(feed),
                onMarkAllRead: () => onMarkFeedRead(feed),
                onEdit: () => onEditFeed(feed),
                onToggleImagePolicy: (policy) =>
                    onToggleImagePolicy(feed.id, policy),
                onUnsubscribe: () => onUnsubscribeFeed(feed),
                onHide: () => onHideFeed(feed),
                isAdmin: isAdmin,
              ),
            if (hiddenFeeds.isNotEmpty)
              FeedHiddenSection(feeds: hiddenFeeds, onShow: onShowFeed),
          ],
        ),
      ),
    );
  }
}
