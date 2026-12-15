import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Subtle status banner shown when `/feeds` is displaying cached articles while
/// Quark is unreachable (#3716).
class FeedOfflineBanner extends StatelessWidget {
  /// Creates an offline reading callout banner.
  const FeedOfflineBanner({
    required this.pendingCount,
    required this.onRetry,
    super.key,
  });

  /// Number of read/starred changes queued locally for sync once reconnected.
  final int pendingCount;

  /// Attempts to reconnect and refresh feeds from Quark.
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final pendingText = pendingCount == 0
        ? 'Changes will sync when reconnected.'
        : '$pendingCount queued ${pendingCount == 1 ? 'change' : 'changes'} '
              'will sync automatically.';

    return Container(
      key: const ValueKey('feeds_offline_banner'),
      width: double.infinity,
      padding: EdgeInsets.symmetric(
        horizontal: tokens.spacingMd,
        vertical: tokens.spacingSm,
      ),
      decoration: BoxDecoration(
        color: tokens.sidebar,
        border: Border(bottom: BorderSide(color: tokens.border)),
      ),
      child: Row(
        spacing: tokens.spacingSm,
        children: [
          Icon(
            QuarkIcons.cloud_off_outlined,
            size: 18,
            color: tokens.secondaryForeground,
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  'Offline — showing cached articles',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: tokens.foreground,
                  ),
                ),
                Text(
                  pendingText,
                  style: TextStyle(
                    fontSize: 12,
                    color: tokens.secondaryForeground,
                  ),
                ),
              ],
            ),
          ),
          TextButton(
            key: const ValueKey('feeds_offline_retry'),
            onPressed: onRetry,
            style: TextButton.styleFrom(
              minimumSize: const Size(
                kMinInteractiveDimension,
                kMinInteractiveDimension,
              ),
            ),
            child: const Text('Retry'),
          ),
        ],
      ),
    );
  }
}
