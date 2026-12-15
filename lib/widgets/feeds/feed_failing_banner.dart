import 'package:material_ui/material_ui.dart';
import 'package:quark/models/feed.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Warning callout shown above the entry list when the active feed or folder
/// contains one or more failing subscriptions (#3716).
class FeedFailingBanner extends StatelessWidget {
  /// Creates a failing-feed banner for [failingFeeds].
  const FeedFailingBanner({
    required this.failingFeeds,
    required this.isSyncing,
    required this.onRetrySync,
    super.key,
  });

  /// Subscriptions currently reporting `failing == true` in the active view.
  final List<FeedSubscription> failingFeeds;

  /// Whether a retry sync is already running.
  final bool isSyncing;

  /// Retries syncing either the single failing feed or all feeds.
  final void Function(int? feedId) onRetrySync;

  @override
  Widget build(BuildContext context) {
    if (failingFeeds.isEmpty) return const SizedBox.shrink();
    final tokens = QuarkTokens.of(context);
    final single = failingFeeds.length == 1 ? failingFeeds.first : null;

    final title = single != null
        ? 'Sync failing (${single.consecutiveFailures}×)'
        : '${failingFeeds.length} feeds are failing to sync';

    final detail = single != null
        ? (single.lastError.trim().isNotEmpty
              ? single.lastError.trim()
              : '${single.displayTitle} could not be fetched.')
        : failingFeeds.map((f) => f.displayTitle).join(', ');

    return Container(
      key: const ValueKey('feeds_failing_banner'),
      width: double.infinity,
      padding: EdgeInsets.symmetric(
        horizontal: tokens.spacingMd,
        vertical: tokens.spacingSm,
      ),
      decoration: BoxDecoration(
        color: tokens.warning.withValues(alpha: 0.12),
        border: Border(
          bottom: BorderSide(color: tokens.warning.withValues(alpha: 0.35)),
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        spacing: tokens.spacingSm,
        children: [
          Icon(QuarkIcons.warning_amber, size: 20, color: tokens.warning),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: tokens.foreground,
                  ),
                ),
                Text(
                  detail,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    color: tokens.secondaryForeground,
                  ),
                ),
              ],
            ),
          ),
          OutlinedButton(
            key: const ValueKey('feeds_failing_retry'),
            onPressed: isSyncing ? null : () => onRetrySync(single?.id),
            style: OutlinedButton.styleFrom(
              minimumSize: const Size(
                kMinInteractiveDimension,
                kMinInteractiveDimension,
              ),
              side: BorderSide(color: tokens.border),
            ),
            child: Text(isSyncing ? 'Retrying…' : 'Retry sync'),
          ),
        ],
      ),
    );
  }
}
