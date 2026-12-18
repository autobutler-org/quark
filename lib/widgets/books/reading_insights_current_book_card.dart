import 'package:material_ui/material_ui.dart';
import 'package:quark/utils/reading_duration.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The "Right now" card on the Books Insights tab (#4918): shows the current
/// book's cover, title, author, reading progress, and time spent in it, with an
/// optional [estimatedTimeLeft] hook for pace estimates once available.
///
/// Key prefixes: `reading_insights_right_now` on the card,
/// `reading_insights_right_now_time` on the time-spent label, and
/// `reading_insights_right_now_open` on the tappable book row.
class ReadingInsightsCurrentBookCard extends StatelessWidget {
  /// Shows [book] with [secondsSpent] recorded in it.
  const ReadingInsightsCurrentBookCard({
    required this.book,
    required this.secondsSpent,
    this.estimatedTimeLeft,
    this.coverBuilder,
    this.onOpen,
    super.key,
  });

  /// The book currently being read (most recently opened unfinished book).
  final BookItem book;

  /// Active reading seconds recorded in [book].
  final int secondsSpent;

  /// Optional pace-based time remaining label (e.g. `About 1h 20m left`) when
  /// reading pace is supplied by a later feature; null omits it cleanly.
  final String? estimatedTimeLeft;

  /// Builds the book's cover image; null draws the placeholder cover.
  final Widget Function(BuildContext context, BookItem book)? coverBuilder;

  /// Called when the reader taps the card to resume reading [book].
  final ValueChanged<BookItem>? onOpen;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final builder = coverBuilder;
    final spentLabel = formatReadingDuration(secondsSpent);
    final remaining = estimatedTimeLeft;
    final rowContent = Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: tokens.spacingMd,
      children: [
        SizedBox(
          width: 64,
          child: QuarkBookCover(
            title: book.title,
            author: book.author,
            progress: book.progress,
            finished: book.finished,
            isPdf: book.isPdf,
            coverBuilder: book.hasCover && builder != null
                ? (context) => builder(context, book)
                : null,
          ),
        ),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                book.title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.titleSmall?.copyWith(
                  color: tokens.cardForeground,
                  fontWeight: FontWeight.w600,
                ),
              ),
              if (book.author.isNotEmpty) ...[
                SizedBox(height: tokens.spacingXs),
                Text(
                  book.author,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    color: tokens.secondaryForeground,
                  ),
                ),
              ],
              SizedBox(height: tokens.spacingSm),
              Row(
                spacing: tokens.spacingXs,
                children: [
                  Icon(
                    QuarkIcons.access_time_outlined,
                    size: 16,
                    color: tokens.secondaryForeground,
                  ),
                  Flexible(
                    child: Text(
                      '$spentLabel spent',
                      key: const ValueKey('reading_insights_right_now_time'),
                      style: TextStyle(
                        fontSize: 13,
                        color: tokens.cardForeground,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                ],
              ),
              if (remaining != null && remaining.isNotEmpty) ...[
                SizedBox(height: tokens.spacingXs),
                Text(
                  remaining,
                  key: const ValueKey('reading_insights_right_now_left'),
                  style: TextStyle(
                    fontSize: 13,
                    color: tokens.secondaryForeground,
                  ),
                ),
              ],
              if (book.progressLabel.isNotEmpty) ...[
                SizedBox(height: tokens.spacingXs),
                Text(
                  book.progressLabel,
                  style: TextStyle(fontSize: 12, color: tokens.mutedForeground),
                ),
              ],
            ],
          ),
        ),
      ],
    );

    final tap = onOpen;
    return DecoratedBox(
      key: const ValueKey('reading_insights_right_now'),
      decoration: BoxDecoration(
        color: tokens.card,
        border: Border.all(color: tokens.border),
        borderRadius: BorderRadius.circular(tokens.radiusLg),
      ),
      child: Padding(
        padding: EdgeInsets.all(tokens.spacingMd),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Semantics(
              header: true,
              child: Text(
                'Right now',
                style: Theme.of(context).textTheme.titleMedium?.copyWith(
                  color: tokens.cardForeground,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            SizedBox(height: tokens.spacingMd),
            if (tap == null)
              rowContent
            else
              QuarkTappable(
                key: const ValueKey('reading_insights_right_now_open'),
                onTap: () => tap(book),
                borderRadius: BorderRadius.circular(tokens.radiusMd),
                child: rowContent,
              ),
          ],
        ),
      ),
    );
  }
}
