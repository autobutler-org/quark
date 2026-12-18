import 'package:material_ui/material_ui.dart';

import '../models/book_item.dart';
import '../theme/quark_tokens.dart';
import 'quark_finished_books_row/finished_book_tile.dart';

/// A "This year" card showing the covers of [books] finished this year along
/// with their count (#4918), or `"X of Y books"` progress when [goalBooks] is
/// set (#4919).
///
/// The covers scroll horizontally so any number of finished books fits narrow
/// and wide viewports alike. When [books] is empty, a quiet empty line is
/// shown under the heading and `0 books` count (or `0 of Y books` when
/// [goalBooks] is set). Tapping a book calls [onOpen] when provided.
///
/// Key prefixes: `finished_books_row` on the card, `finished_books_count` on
/// the count label, `finished_books_goal_progress` on the yearly goal progress
/// bar when [goalBooks] is set, and `finished_book_tile_<id>` on each book
/// tile.
///
/// ```dart
/// QuarkFinishedBooksRow(
///   books: finishedThisYear,
///   coverBuilder: (context, book) => Image.network(coverUrl(book)),
///   onOpen: openBook,
/// );
/// ```
class QuarkFinishedBooksRow extends StatelessWidget {
  /// Shows [books] finished this year under [title].
  const QuarkFinishedBooksRow({
    required this.books,
    this.goalBooks,
    this.title = 'This year',
    this.emptyLabel = 'No books finished this year yet.',
    this.onOpen,
    this.coverBuilder,
    super.key,
  });

  /// Width of each book cover tile in the horizontal row.
  static const double tileWidth = 104;

  /// Books finished this year, most recently finished first.
  final List<BookItem> books;

  /// Optional yearly reading goal in books. When positive, the header shows
  /// `"X of Y books"` alongside a progress bar.
  final int? goalBooks;

  /// The card heading, `This year` by default.
  final String title;

  /// Copy shown when [books] is empty.
  final String emptyLabel;

  /// Called with the book tapped; null leaves covers non-interactive.
  final ValueChanged<BookItem>? onOpen;

  /// Builds a book's cover image; null draws placeholders.
  final Widget Function(BuildContext context, BookItem book)? coverBuilder;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final count = books.length;
    final goal = goalBooks != null && goalBooks! > 0 ? goalBooks : null;
    final countLabel = goal != null
        ? '$count of $goal ${goal == 1 ? 'book' : 'books'}'
        : (count == 1 ? '1 book' : '$count books');
    return DecoratedBox(
      key: const ValueKey('finished_books_row'),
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
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: tokens.spacingSm,
              runSpacing: tokens.spacingXs,
              children: [
                Semantics(
                  header: true,
                  child: Text(
                    title,
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(
                      color: tokens.cardForeground,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                Text(
                  countLabel,
                  key: const ValueKey('finished_books_count'),
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(
                    color: tokens.secondaryForeground,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
            if (goal != null) ...[
              SizedBox(height: tokens.spacingSm),
              LinearProgressIndicator(
                key: const ValueKey('finished_books_goal_progress'),
                value: (count / goal).clamp(0.0, 1.0),
                minHeight: 6,
                borderRadius: BorderRadius.circular(tokens.radiusSm),
                backgroundColor: tokens.border,
                color: count >= goal ? tokens.success : tokens.primary,
              ),
            ],
            SizedBox(height: tokens.spacingMd),
            if (books.isEmpty)
              Text(
                emptyLabel,
                style: TextStyle(fontSize: 13, color: tokens.mutedForeground),
              )
            else
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: tokens.spacingSm,
                  children: [
                    for (final book in books)
                      FinishedBookTile(
                        book: book,
                        width: tileWidth,
                        onOpen: onOpen,
                        coverBuilder: coverBuilder,
                      ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}
