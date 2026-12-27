import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/feeds_controller.dart';
import 'package:quark/models/feed.dart';
import 'package:quark/services/feed_offline_cache.dart';
import 'package:quark/widgets/feeds/feed_library_row.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Collapsible folder group inside the feed library sidebar (#3716).
///
/// Renders the folder row (collapse toggle, folder selection, aggregated unread
/// badge, optional failing indicator, and "Mark folder read" menu) followed by
/// its child [FeedLibraryRow] entries when expanded.
class FeedFolderSection extends StatelessWidget {
  /// Creates a folder section for [folder].
  const FeedFolderSection({
    required this.folder,
    required this.selection,
    required this.collapsed,
    required this.syncingFeedId,
    required this.imagePolicyForFeed,
    required this.onSelectFolder,
    required this.onToggleCollapsed,
    required this.onMarkFolderRead,
    required this.onSelectFeed,
    required this.onSyncFeed,
    required this.onMarkFeedRead,
    required this.onEditFeed,
    required this.onToggleImagePolicy,
    required this.onUnsubscribeFeed,
    required this.onHideFeed,
    this.isAdmin = false,
    super.key,
  });

  /// Folder metadata and sorted feeds.
  final FeedFolderGroup folder;

  /// Active library selection.
  final FeedSelection selection;

  /// Whether this folder's child feed rows are collapsed.
  final bool collapsed;

  /// Feed ID currently syncing, or null.
  final int? syncingFeedId;

  /// Resolves the active [FeedImagePolicy] for a feed ID.
  final FeedImagePolicy Function(int feedId) imagePolicyForFeed;

  /// Selects all articles across this folder.
  final VoidCallback onSelectFolder;

  /// Toggles collapse state of this folder.
  final VoidCallback onToggleCollapsed;

  /// Marks every unread entry inside this folder read.
  final VoidCallback onMarkFolderRead;

  /// Selects a child feed.
  final ValueChanged<FeedSubscription> onSelectFeed;

  /// Triggers sync on a child feed.
  final ValueChanged<FeedSubscription> onSyncFeed;

  /// Marks all entries read on a child feed.
  final ValueChanged<FeedSubscription> onMarkFeedRead;

  /// Opens edit dialog on a child feed.
  final ValueChanged<FeedSubscription> onEditFeed;

  /// Updates the per-feed remote image policy.
  final void Function(int feedId, FeedImagePolicy policy) onToggleImagePolicy;

  /// Opens unsubscribe confirmation for a child feed.
  final ValueChanged<FeedSubscription> onUnsubscribeFeed;

  /// Hides a child published feed.
  final ValueChanged<FeedSubscription> onHideFeed;

  /// Whether the signed-in account is an admin.
  final bool isAdmin;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final isSelected =
        selection.kind == FeedLibraryFilterKind.folder &&
        selection.folderName == folder.name;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Material(
          color: isSelected ? tokens.primary.withValues(alpha: 0.12) : null,
          borderRadius: BorderRadius.circular(tokens.radiusMd),
          child: Row(
            children: [
              IconButton(
                key: ValueKey('feed_folder_toggle_${folder.name}'),
                icon: Icon(
                  collapsed ? QuarkIcons.expand_more : QuarkIcons.expand_less,
                ),
                tooltip: collapsed
                    ? 'Expand ${folder.name}'
                    : 'Collapse ${folder.name}',
                onPressed: onToggleCollapsed,
              ),
              Expanded(
                child: InkWell(
                  mouseCursor: WidgetStateMouseCursor.clickable,
                  key: ValueKey('feed_folder_${folder.name}'),
                  onTap: onSelectFolder,
                  borderRadius: BorderRadius.circular(tokens.radiusMd),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(
                      minHeight: kMinInteractiveDimension,
                    ),
                    child: Padding(
                      padding: EdgeInsets.symmetric(
                        horizontal: tokens.spacingXs,
                        vertical: tokens.spacingXs,
                      ),
                      child: Row(
                        spacing: tokens.spacingXs,
                        children: [
                          Icon(
                            collapsed
                                ? QuarkIcons.folder
                                : QuarkIcons.folder_open,
                            size: 18,
                            color: isSelected
                                ? tokens.primary
                                : tokens.secondaryForeground,
                          ),
                          Expanded(
                            child: Text(
                              folder.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w600,
                                color: isSelected
                                    ? tokens.primary
                                    : tokens.foreground,
                              ),
                            ),
                          ),
                          if (folder.hasFailing)
                            Tooltip(
                              message: 'One or more feeds failing sync',
                              child: Icon(
                                QuarkIcons.warning_amber,
                                size: 16,
                                color: tokens.warning,
                              ),
                            ),
                          if (folder.unreadCount > 0)
                            QuarkTintBadge(
                              key: ValueKey(
                                'feed_folder_unread_${folder.name}',
                              ),
                              label: '${folder.unreadCount}',
                              color: isSelected ? tokens.primary : null,
                              semanticLabel:
                                  '${folder.unreadCount} unread in ${folder.name}',
                              dense: true,
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              QuarkMenuButton(
                key: ValueKey('feed_folder_menu_${folder.name}'),
                tooltip: 'Actions for folder ${folder.name}',
                entries: [
                  QuarkMenuEntry(
                    key: ValueKey('feed_folder_mark_read_${folder.name}'),
                    label: 'Mark folder read',
                    icon: QuarkIcons.done_all,
                    onSelected: folder.unreadCount > 0
                        ? onMarkFolderRead
                        : null,
                  ),
                ],
              ),
            ],
          ),
        ),
        if (!collapsed)
          for (final feed in folder.feeds)
            FeedLibraryRow(
              feed: feed,
              selected:
                  selection.kind == FeedLibraryFilterKind.feed &&
                  selection.feedId == feed.id,
              imagePolicy: imagePolicyForFeed(feed.id),
              isSyncing: syncingFeedId == feed.id,
              indented: true,
              onSelect: () => onSelectFeed(feed),
              onSync: () => onSyncFeed(feed),
              onMarkAllRead: () => onMarkFeedRead(feed),
              onEdit: () => onEditFeed(feed),
              onToggleImagePolicy: (policy) =>
                  onToggleImagePolicy(feed.id, policy),
              onUnsubscribe: () => onUnsubscribeFeed(feed),
              onHide: () => onHideFeed(feed),
              isAdmin: isAdmin,
            ),
      ],
    );
  }
}
