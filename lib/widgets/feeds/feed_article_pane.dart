import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:quark/models/feed.dart';
import 'package:quark/services/feed_offline_cache.dart';
import 'package:quark/utils/feed_html_parser.dart';
import 'package:quark/utils/list_date_label.dart';
import 'package:quark/widgets/feeds/feed_article_content.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:url_launcher/url_launcher.dart';

/// Editorial article reading pane showing title, author, date, star/read/image
/// controls, prominent external "Open original" button, and sanitized native
/// HTML via [FeedArticleContent] (#3716).
class FeedArticlePane extends StatelessWidget {
  /// Creates the article reader pane.
  const FeedArticlePane({
    required this.entry,
    required this.feedName,
    required this.imagePolicy,
    required this.fetchImage,
    required this.onToggleRead,
    required this.onToggleStarred,
    required this.onToggleImagePolicy,
    this.onBack,
    this.onOpenLink,
    super.key,
  });

  /// Article to display, or null to show an empty placeholder.
  final FeedEntry? entry;

  /// Display title of the owning feed subscription.
  final String feedName;

  /// Active remote image policy (`proxy` default or `block`) for this feed.
  final FeedImagePolicy imagePolicy;

  /// Authenticated image fetcher backed by `FeedsService.fetchEntryImage`.
  final Future<Uint8List> Function(int entryId, String imageKey) fetchImage;

  /// Toggles read/unread status on [entry].
  final VoidCallback onToggleRead;

  /// Toggles starred status on [entry].
  final VoidCallback onToggleStarred;

  /// Toggles the per-feed remote image preference (`proxy` vs `block`).
  final VoidCallback onToggleImagePolicy;

  /// Optional back button callback shown in narrow (< 900dp) mode.
  final VoidCallback? onBack;

  /// Optional link opener override (defaults to `url_launcher` external browser).
  final Future<void> Function(Uri uri)? onOpenLink;

  Future<void> _openExternal(Uri uri) async {
    final override = onOpenLink;
    if (override != null) {
      await override(uri);
      return;
    }
    await launchUrl(uri, mode: LaunchMode.externalApplication);
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final current = entry;
    if (current == null) {
      return ColoredBox(
        color: tokens.background,
        child: const EmptyStateWidget(
          icon: QuarkIcons.article_outlined,
          headline: 'Select an article',
          subtext: 'Choose an article from the list to start reading.',
        ),
      );
    }

    final originalUri = safeFeedLinkUri(current.url);
    final title = current.title.trim().isNotEmpty
        ? current.title.trim()
        : 'Untitled article';
    final dateText = listDateLabel(current.effectiveTimestamp);
    final bylineParts = [
      if (feedName.trim().isNotEmpty) feedName.trim(),
      if (current.author.trim().isNotEmpty) 'by ${current.author.trim()}',
      dateText,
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
              color: tokens.card,
              border: Border(bottom: BorderSide(color: tokens.border)),
            ),
            child: Row(
              spacing: tokens.spacingXs,
              children: [
                if (onBack != null)
                  IconButton(
                    key: const ValueKey('feeds_article_back'),
                    icon: const Icon(QuarkIcons.arrow_back),
                    tooltip: 'Back to articles',
                    onPressed: onBack,
                  ),
                Expanded(
                  child: Padding(
                    padding: EdgeInsets.symmetric(horizontal: tokens.spacingXs),
                    child: Text(
                      feedName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w500,
                        color: tokens.secondaryForeground,
                      ),
                    ),
                  ),
                ),
                IconButton(
                  key: const ValueKey('feed_article_toggle_read'),
                  icon: Icon(
                    current.read
                        ? QuarkIcons.mark_email_unread_outlined
                        : QuarkIcons.mark_email_read_outlined,
                    color: current.read
                        ? tokens.secondaryForeground
                        : tokens.primary,
                  ),
                  tooltip: current.read ? 'Mark unread' : 'Mark read',
                  onPressed: onToggleRead,
                ),
                IconButton(
                  key: const ValueKey('feed_article_toggle_star'),
                  icon: Icon(
                    current.starred ? QuarkIcons.star : QuarkIcons.star_border,
                    color: current.starred
                        ? tokens.warning
                        : tokens.secondaryForeground,
                  ),
                  tooltip: current.starred ? 'Remove star' : 'Star article',
                  onPressed: onToggleStarred,
                ),
                IconButton(
                  key: const ValueKey('feed_article_toggle_images'),
                  icon: Icon(
                    imagePolicy == FeedImagePolicy.proxy
                        ? QuarkIcons.image_outlined
                        : QuarkIcons.hide_image_outlined,
                    color: imagePolicy == FeedImagePolicy.block
                        ? tokens.warning
                        : tokens.secondaryForeground,
                  ),
                  tooltip: imagePolicy == FeedImagePolicy.proxy
                      ? 'Block remote images for this feed'
                      : 'Proxy remote images for this feed',
                  onPressed: onToggleImagePolicy,
                ),
              ],
            ),
          ),
          Expanded(
            child: SingleChildScrollView(
              padding: EdgeInsets.symmetric(
                horizontal: tokens.spacingLg,
                vertical: tokens.spacingLg,
              ),
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 700),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    spacing: tokens.spacingMd,
                    children: [
                      Text(
                        title,
                        key: const ValueKey('feed_article_title'),
                        style: TextStyle(
                          fontSize: 26,
                          height: 1.25,
                          fontWeight: FontWeight.w700,
                          color: tokens.foreground,
                        ),
                      ),
                      Wrap(
                        spacing: tokens.spacingMd,
                        runSpacing: tokens.spacingSm,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Text(
                            bylineParts.join(' · '),
                            key: const ValueKey('feed_article_byline'),
                            style: TextStyle(
                              fontSize: 13,
                              color: tokens.secondaryForeground,
                            ),
                          ),
                          if (originalUri != null)
                            OutlinedButton.icon(
                              key: const ValueKey('feed_article_open_original'),
                              onPressed: () => _openExternal(originalUri),
                              icon: const Icon(
                                QuarkIcons.open_in_new,
                                size: 16,
                              ),
                              label: const Text('Open original'),
                              style: OutlinedButton.styleFrom(
                                minimumSize: const Size(
                                  kMinInteractiveDimension,
                                  kMinInteractiveDimension,
                                ),
                                side: BorderSide(color: tokens.border),
                              ),
                            ),
                        ],
                      ),
                      Divider(height: 1, thickness: 1, color: tokens.border),
                      FeedArticleContent(
                        entryId: current.id,
                        html: current.content,
                        fallbackSummary: '',
                        imagePolicy: imagePolicy,
                        fetchImage: fetchImage,
                        onOpenLink: _openExternal,
                      ),
                      if (originalUri != null) ...[
                        SizedBox(height: tokens.spacingSm),
                        Divider(height: 1, thickness: 1, color: tokens.border),
                        Align(
                          alignment: Alignment.centerLeft,
                          child: TextButton.icon(
                            key: const ValueKey(
                              'feed_article_open_original_footer',
                            ),
                            onPressed: () => _openExternal(originalUri),
                            icon: const Icon(QuarkIcons.open_in_new, size: 16),
                            label: const Text('Open original article'),
                            style: TextButton.styleFrom(
                              minimumSize: const Size(
                                kMinInteractiveDimension,
                                kMinInteractiveDimension,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
