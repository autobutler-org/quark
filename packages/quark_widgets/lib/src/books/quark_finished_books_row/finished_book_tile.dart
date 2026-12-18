import 'package:material_ui/material_ui.dart';

import '../../core/quark_tappable.dart';
import '../../models/book_item.dart';
import '../../theme/quark_tokens.dart';
import '../quark_book_cover.dart';

/// One finished book cover inside `QuarkFinishedBooksRow` (#4918): a compact
/// [QuarkBookCover] above a two-line title, optionally tappable.
class FinishedBookTile extends StatelessWidget {
  /// Shows [book] at [width] logical pixels wide.
  const FinishedBookTile({
    required this.book,
    required this.width,
    this.onOpen,
    this.coverBuilder,
    super.key,
  });

  /// The finished book to display.
  final BookItem book;

  /// Tile width in logical pixels.
  final double width;

  /// Called when the tile is tapped; null leaves it non-interactive.
  final ValueChanged<BookItem>? onOpen;

  /// Builds the cover image for [book]; null draws the placeholder.
  final Widget Function(BuildContext context, BookItem book)? coverBuilder;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final builder = coverBuilder;
    final content = SizedBox(
      width: width,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          QuarkBookCover(
            title: book.title,
            author: book.author,
            finished: true,
            isPdf: book.isPdf,
            coverBuilder: book.hasCover && builder != null
                ? (context) => builder(context, book)
                : null,
          ),
          SizedBox(height: tokens.spacingXs),
          Text(
            book.title,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 12,
              color: tokens.cardForeground,
              fontWeight: FontWeight.w500,
              height: 1.25,
            ),
          ),
        ],
      ),
    );
    final tap = onOpen;
    if (tap == null) {
      return KeyedSubtree(
        key: ValueKey('finished_book_tile_${book.id}'),
        child: content,
      );
    }
    return QuarkTappable(
      key: ValueKey('finished_book_tile_${book.id}'),
      onTap: () => tap(book),
      borderRadius: BorderRadius.circular(tokens.radiusMd),
      child: content,
    );
  }
}
