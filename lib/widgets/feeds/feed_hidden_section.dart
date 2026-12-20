import 'package:material_ui/material_ui.dart';
import 'package:quark/models/feed.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Collapsed "Hidden" section at the bottom of the feed library listing the
/// published feeds the account hid, each with a Show action (#5175).
///
/// Keys: `feed_hidden_section` (the header that expands it) and
/// `feed_show_<id>`.
///
/// ```dart
/// FeedHiddenSection(feeds: controller.hiddenFeeds, onShow: onShowFeed)
/// ```
class FeedHiddenSection extends StatelessWidget {
  /// Creates the hidden-feeds section for [feeds].
  const FeedHiddenSection({
    required this.feeds,
    required this.onShow,
    super.key,
  });

  /// Hidden published feeds, sorted.
  final List<FeedSubscription> feeds;

  /// Shows a hidden feed again.
  final ValueChanged<FeedSubscription> onShow;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    return ExpansionTile(
      key: const ValueKey('feed_hidden_section'),
      tilePadding: EdgeInsets.symmetric(horizontal: tokens.spacingSm),
      childrenPadding: EdgeInsets.only(left: tokens.spacingSm),
      shape: const Border(),
      collapsedShape: const Border(),
      leading: Icon(
        QuarkIcons.visibility_off,
        size: 18,
        color: tokens.secondaryForeground,
      ),
      title: Text(
        'Hidden (${feeds.length})',
        style: TextStyle(
          fontSize: 14,
          fontWeight: FontWeight.w600,
          color: tokens.foreground,
        ),
      ),
      children: [
        for (final feed in feeds)
          ListTile(
            dense: true,
            contentPadding: EdgeInsets.symmetric(horizontal: tokens.spacingSm),
            title: Text(
              feed.displayTitle,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: tokens.secondaryForeground),
            ),
            trailing: TextButton(
              key: ValueKey('feed_show_${feed.id}'),
              onPressed: () => onShow(feed),
              style: TextButton.styleFrom(
                minimumSize: const Size(
                  kMinInteractiveDimension,
                  kMinInteractiveDimension,
                ),
              ),
              child: const Text('Show'),
            ),
          ),
      ],
    );
  }
}
