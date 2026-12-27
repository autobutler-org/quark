import 'package:material_ui/material_ui.dart';
import 'package:quark/models/feed.dart';
import 'package:quark/services/feed_offline_cache.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// A single subscription row in the feed library sidebar (#3716).
///
/// Displays the feed label, optional inline failing-feed indicator with error
/// count, unread count badge, and a [QuarkMenuButton] offering Sync now, Mark
/// all read, Rename / Move folder, per-feed Remote images policy toggle
/// (`Proxy through Quark (default)` vs `Block remote images`), and Unsubscribe.
///
/// A feed published to groups (#5175) wears a "Published" badge and its menu
/// offers Hide. Only an admin also gets Sync now, Rename / Move folder, the
/// groups it is published to and Remove feed on it; it never offers
/// notifications. On an admin's own personal feed the menu adds Publish to
/// groups. Both group entries open the edit dialog, like Notifications.
///
/// Keys: `feed_row_<id>`, `feed_menu_<id>`, `feed_menu_sync_<id>`,
/// `feed_menu_mark_read_<id>`, `feed_menu_edit_<id>`,
/// `feed_menu_notifications_<id>`, `feed_menu_image_policy_<id>`,
/// `feed_menu_hide_<id>`, `feed_menu_publish_<id>`,
/// `feed_menu_unsubscribe_<id>`, `feed_menu_remove_<id>`,
/// `feed_published_badge_<id>`, `feed_failing_badge_<id>`,
/// `feed_notify_badge_<id>`, `feed_dedupe_anomaly_<id>` and
/// `feed_unread_<id>`.
class FeedLibraryRow extends StatelessWidget {
  /// Creates a subscription row for [feed].
  const FeedLibraryRow({
    required this.feed,
    required this.selected,
    required this.imagePolicy,
    required this.isSyncing,
    required this.indented,
    required this.onSelect,
    required this.onSync,
    required this.onMarkAllRead,
    required this.onEdit,
    required this.onToggleImagePolicy,
    required this.onUnsubscribe,
    required this.onHide,
    this.isAdmin = false,
    super.key,
  });

  /// Subscription represented by this row.
  final FeedSubscription feed;

  /// Whether this feed is currently active in the reader.
  final bool selected;

  /// Active remote-image loading policy for this feed.
  final FeedImagePolicy imagePolicy;

  /// Whether a sync for this feed is currently in progress.
  final bool isSyncing;

  /// Whether this feed sits inside a folder section (adds leading indent).
  final bool indented;

  /// Called when the user selects this feed.
  final VoidCallback onSelect;

  /// Triggers an immediate sync of this feed.
  final VoidCallback onSync;

  /// Marks every unread article in this feed as read.
  final VoidCallback onMarkAllRead;

  /// Opens the rename / folder move dialog.
  final VoidCallback onEdit;

  /// Switches this feed between `proxy` and `block` remote image loading.
  final ValueChanged<FeedImagePolicy> onToggleImagePolicy;

  /// Opens the unsubscribe confirmation dialog, or on a published feed the
  /// remove confirmation (admin only).
  final VoidCallback onUnsubscribe;

  /// Hides this published feed from the account.
  final VoidCallback onHide;

  /// Whether the signed-in account is an admin.
  final bool isAdmin;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final nextPolicy = imagePolicy == FeedImagePolicy.proxy
        ? FeedImagePolicy.block
        : FeedImagePolicy.proxy;
    final imageMenuLabel = imagePolicy == FeedImagePolicy.proxy
        ? 'Block remote images'
        : 'Proxy remote images through Quark (default)';
    final canManage = !feed.published || isAdmin;
    final groupNames = feed.groups.map((g) => g.name).join(', ');

    return Material(
      color: selected ? tokens.primary.withValues(alpha: 0.12) : null,
      borderRadius: BorderRadius.circular(tokens.radiusMd),
      child: InkWell(
        mouseCursor: WidgetStateMouseCursor.clickable,
        key: ValueKey('feed_row_${feed.id}'),
        onTap: onSelect,
        borderRadius: BorderRadius.circular(tokens.radiusMd),
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            minHeight: kMinInteractiveDimension,
          ),
          child: Padding(
            padding: EdgeInsets.only(
              left: indented ? tokens.spacingLg : tokens.spacingSm,
              right: tokens.spacingXs,
              top: tokens.spacingXs,
              bottom: tokens.spacingXs,
            ),
            child: Row(
              spacing: tokens.spacingXs,
              children: [
                Icon(
                  feed.failing ? QuarkIcons.warning_amber : QuarkIcons.rss_feed,
                  size: 18,
                  color: feed.failing
                      ? tokens.warning
                      : (selected
                            ? tokens.primary
                            : tokens.secondaryForeground),
                ),
                Expanded(
                  child: Text(
                    feed.displayTitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                      color: selected ? tokens.primary : tokens.foreground,
                    ),
                  ),
                ),
                if (feed.published)
                  Tooltip(
                    key: ValueKey('feed_published_badge_${feed.id}'),
                    message: groupNames.isEmpty
                        ? 'Published by this Quark'
                        : 'Published to $groupNames',
                    child: const QuarkTintBadge(
                      label: 'Published',
                      semanticLabel: 'Published by this Quark',
                      dense: true,
                    ),
                  ),
                if (feed.failing)
                  Semantics(
                    label:
                        '${feed.displayTitle} failing sync, '
                        '${feed.consecutiveFailures} consecutive errors',
                    child: Container(
                      key: ValueKey('feed_failing_badge_${feed.id}'),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: tokens.warning.withValues(alpha: 0.15),
                        borderRadius: BorderRadius.circular(tokens.radiusSm),
                      ),
                      child: Text(
                        '${feed.consecutiveFailures}!',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          color: tokens.warning,
                        ),
                      ),
                    ),
                  ),
                if (feed.notifyMode != FeedNotifyMode.off)
                  Tooltip(
                    key: ValueKey('feed_notify_badge_${feed.id}'),
                    message: 'Notifications: ${feed.notifyMode.label}',
                    child: Icon(
                      QuarkIcons.notifications_outlined,
                      size: 16,
                      color: selected
                          ? tokens.primary
                          : tokens.secondaryForeground,
                    ),
                  ),
                if (feed.dedupeAnomaly)
                  Tooltip(
                    key: ValueKey('feed_dedupe_anomaly_${feed.id}'),
                    message:
                        'Feed regenerated item IDs — notifications were suppressed for that sync',
                    child: Icon(
                      QuarkIcons.info_outline,
                      size: 16,
                      color: tokens.secondaryForeground,
                    ),
                  ),
                if (imagePolicy == FeedImagePolicy.block)
                  Tooltip(
                    message: 'Remote images blocked',
                    child: Icon(
                      QuarkIcons.hide_image_outlined,
                      size: 16,
                      color: tokens.secondaryForeground,
                    ),
                  ),
                if (feed.unreadCount > 0)
                  QuarkTintBadge(
                    key: ValueKey('feed_unread_${feed.id}'),
                    label: '${feed.unreadCount}',
                    color: selected ? tokens.primary : null,
                    semanticLabel: '${feed.unreadCount} unread articles',
                    dense: true,
                  ),
                QuarkMenuButton(
                  key: ValueKey('feed_menu_${feed.id}'),
                  tooltip: 'Actions for ${feed.displayTitle}',
                  entries: [
                    if (canManage)
                      QuarkMenuEntry(
                        key: ValueKey('feed_menu_sync_${feed.id}'),
                        label: 'Sync now',
                        icon: QuarkIcons.cloud_sync_outlined,
                        busy: isSyncing,
                        onSelected: isSyncing ? null : onSync,
                      ),
                    QuarkMenuEntry(
                      key: ValueKey('feed_menu_mark_read_${feed.id}'),
                      label: 'Mark all read',
                      icon: QuarkIcons.done_all,
                      onSelected: feed.unreadCount > 0 ? onMarkAllRead : null,
                    ),
                    if (canManage)
                      QuarkMenuEntry(
                        key: ValueKey('feed_menu_edit_${feed.id}'),
                        label: 'Rename / Move folder',
                        icon: QuarkIcons.edit_outlined,
                        onSelected: onEdit,
                      ),
                    if (!feed.published)
                      QuarkMenuEntry(
                        key: ValueKey('feed_menu_notifications_${feed.id}'),
                        label: 'Notifications: ${feed.notifyMode.label}',
                        icon: QuarkIcons.notifications_outlined,
                        onSelected: onEdit,
                      ),
                    QuarkMenuEntry(
                      key: ValueKey('feed_menu_image_policy_${feed.id}'),
                      label: imageMenuLabel,
                      icon: imagePolicy == FeedImagePolicy.proxy
                          ? QuarkIcons.hide_image_outlined
                          : QuarkIcons.image_outlined,
                      onSelected: () => onToggleImagePolicy(nextPolicy),
                    ),
                    if (feed.published)
                      QuarkMenuEntry(
                        key: ValueKey('feed_menu_hide_${feed.id}'),
                        label: 'Hide',
                        icon: QuarkIcons.visibility_off,
                        onSelected: onHide,
                      ),
                    if (isAdmin)
                      QuarkMenuEntry(
                        key: ValueKey('feed_menu_publish_${feed.id}'),
                        label: feed.published
                            ? 'Published to: $groupNames'
                            : 'Publish to groups',
                        icon: QuarkIcons.group_outlined,
                        onSelected: onEdit,
                      ),
                    if (canManage) ...[
                      const QuarkMenuEntry.divider(),
                      QuarkMenuEntry(
                        key: ValueKey(
                          feed.published
                              ? 'feed_menu_remove_${feed.id}'
                              : 'feed_menu_unsubscribe_${feed.id}',
                        ),
                        label: feed.published ? 'Remove feed' : 'Unsubscribe',
                        icon: QuarkIcons.delete_outline,
                        destructive: true,
                        onSelected: onUnsubscribe,
                      ),
                    ],
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
