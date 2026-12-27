import 'package:material_ui/material_ui.dart';
import 'package:quark/models/feed.dart';
import 'package:quark/utils/feed_html_parser.dart';
import 'package:quark/utils/relative_time.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// A single article row in the feed entry list (#3716).
///
/// Renders the feed name, relative timestamp, unread dot & bold title contrast
/// vs. muted read title, optional summary line, and accessible 48dp read and
/// star toggle controls.
class FeedEntryRow extends StatelessWidget {
  /// Creates an entry row for [entry].
  const FeedEntryRow({
    required this.entry,
    required this.feedName,
    required this.selected,
    required this.onTap,
    required this.onToggleRead,
    required this.onToggleStarred,
    super.key,
  });

  /// Article represented by this row.
  final FeedEntry entry;

  /// Display title of the owning feed.
  final String feedName;

  /// Whether this entry is currently open in the article pane.
  final bool selected;

  /// Opens this article in the reader (and marks unread articles read).
  final VoidCallback onTap;

  /// Toggles read/unread state.
  final VoidCallback onToggleRead;

  /// Toggles starred state.
  final VoidCallback onToggleStarred;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final isUnread = !entry.read;
    final titleText = entry.title.trim().isNotEmpty
        ? entry.title.trim()
        : 'Untitled article';
    final timestamp = formatRelative(entry.effectiveTimestamp);

    return Material(
      color: selected
          ? tokens.primary.withValues(alpha: 0.1)
          : tokens.background,
      child: InkWell(
        mouseCursor: WidgetStateMouseCursor.clickable,
        key: ValueKey('feed_entry_${entry.id}'),
        onTap: onTap,
        child: Padding(
          padding: EdgeInsets.only(
            left: tokens.spacingMd,
            right: tokens.spacingXs,
            top: tokens.spacingSm,
            bottom: tokens.spacingSm,
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: tokens.spacingXs,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 4,
                  children: [
                    Row(
                      spacing: tokens.spacingXs,
                      children: [
                        if (isUnread)
                          Container(
                            key: ValueKey('feed_entry_unread_dot_${entry.id}'),
                            width: 8,
                            height: 8,
                            decoration: BoxDecoration(
                              color: tokens.primary,
                              shape: BoxShape.circle,
                            ),
                          ),
                        Expanded(
                          child: Text(
                            feedName.isNotEmpty
                                ? '$feedName · $timestamp'
                                : timestamp,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12,
                              color: tokens.secondaryForeground,
                            ),
                          ),
                        ),
                      ],
                    ),
                    Text(
                      titleText,
                      key: ValueKey('feed_entry_title_${entry.id}'),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 15,
                        height: 1.3,
                        fontWeight: isUnread
                            ? FontWeight.w600
                            : FontWeight.w400,
                        color: isUnread
                            ? tokens.foreground
                            : tokens.secondaryForeground,
                      ),
                    ),
                    if (entry.content.trim().isNotEmpty)
                      () {
                        final snippet = feedPlainTextExcerpt(entry.content);
                        if (snippet.isEmpty) return const SizedBox.shrink();
                        return Text(
                          snippet,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 13,
                            height: 1.35,
                            color: tokens.secondaryForeground,
                          ),
                        );
                      }(),
                  ],
                ),
              ),
              IconButton(
                key: ValueKey('feed_entry_toggle_read_${entry.id}'),
                icon: Icon(
                  isUnread
                      ? QuarkIcons.mark_email_read_outlined
                      : QuarkIcons.mark_email_unread_outlined,
                  size: 20,
                  color: isUnread ? tokens.primary : tokens.secondaryForeground,
                ),
                tooltip: isUnread ? 'Mark read' : 'Mark unread',
                onPressed: onToggleRead,
              ),
              IconButton(
                key: ValueKey('feed_entry_toggle_star_${entry.id}'),
                icon: Icon(
                  entry.starred ? QuarkIcons.star : QuarkIcons.star_border,
                  size: 20,
                  color: entry.starred
                      ? tokens.warning
                      : tokens.secondaryForeground,
                ),
                tooltip: entry.starred ? 'Remove star' : 'Star article',
                onPressed: onToggleStarred,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
