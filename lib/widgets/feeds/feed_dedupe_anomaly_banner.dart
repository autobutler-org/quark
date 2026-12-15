import 'package:material_ui/material_ui.dart';
import 'package:quark/models/feed.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Calm info banner shown above the entry list when one or more feeds in the
/// active view regenerated item IDs and had notifications suppressed (#3717).
class FeedDedupeAnomalyBanner extends StatelessWidget {
  /// Creates a dedupe anomaly notice for [anomalyFeeds].
  const FeedDedupeAnomalyBanner({required this.anomalyFeeds, super.key});

  /// Subscriptions in the active view currently flagged with `dedupeAnomaly`.
  final List<FeedSubscription> anomalyFeeds;

  @override
  Widget build(BuildContext context) {
    if (anomalyFeeds.isEmpty) return const SizedBox.shrink();
    final tokens = QuarkTokens.of(context);
    final single = anomalyFeeds.length == 1 ? anomalyFeeds.first : null;
    final detail = single != null
        ? 'Feed regenerated item IDs — notifications were suppressed for that sync.'
        : '${anomalyFeeds.map((f) => f.displayTitle).join(', ')} '
              'regenerated item IDs — notifications were suppressed for that sync.';

    return Container(
      key: const ValueKey('feeds_dedupe_anomaly_banner'),
      width: double.infinity,
      padding: EdgeInsets.symmetric(
        horizontal: tokens.spacingMd,
        vertical: tokens.spacingSm,
      ),
      decoration: BoxDecoration(
        color: tokens.card,
        border: Border(bottom: BorderSide(color: tokens.border)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        spacing: tokens.spacingSm,
        children: [
          Icon(
            QuarkIcons.info_outline,
            size: 18,
            color: tokens.secondaryForeground,
          ),
          Expanded(
            child: Text(
              detail,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12, color: tokens.secondaryForeground),
            ),
          ),
        ],
      ),
    );
  }
}
