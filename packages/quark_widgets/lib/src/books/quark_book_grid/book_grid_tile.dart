import 'package:material_ui/material_ui.dart';

import '../../models/book_item.dart';
import '../../theme/quark_tokens.dart';
import '../quark_book_cover.dart';

/// One book in a `QuarkBookGrid`: its cover, and its title and author under
/// it. The whole tile is one tap target, read by screen readers as the
/// title, the author and how far along the book is.
///
/// Key prefix: `book_tile_<id>` on the tappable tile.
class BookGridTile extends StatelessWidget {
  /// Shows [book], calling [onOpen] with it when tapped.
  const BookGridTile({
    required this.book,
    required this.onOpen,
    this.coverBuilder,
    super.key,
  });

  /// The book to show.
  final BookItem book;

  /// Called with [book] when the tile is tapped.
  final ValueChanged<BookItem> onOpen;

  /// Builds [book]'s cover image; asked only when [BookItem.hasCover].
  final Widget Function(BuildContext context, BookItem book)? coverBuilder;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final book = this.book;
    final coverBuilder = this.coverBuilder;
    final radius = BorderRadius.circular(tokens.radiusMd);
    return Semantics(
      button: true,
      label: [
        book.title,
        if (book.author.isNotEmpty) 'by ${book.author}',
        if (book.isPdf) 'PDF',
        if (book.progressLabel.isNotEmpty) book.progressLabel,
      ].join(', '),
      // The words below are folded into the label, so the tap is given here
      // rather than left on the excluded InkWell.
      excludeSemantics: true,
      onTap: () => onOpen(book),
      child: Material(
        type: MaterialType.transparency,
        borderRadius: radius,
        child: InkWell(
          key: ValueKey('book_tile_${book.id}'),
          borderRadius: radius,
          onTap: () => onOpen(book),
          child: Padding(
            padding: EdgeInsets.all(tokens.spacingXs),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                QuarkBookCover(
                  title: book.title,
                  author: book.author,
                  progress: book.progress,
                  finished: book.finished,
                  isPdf: book.isPdf,
                  coverBuilder: book.hasCover && coverBuilder != null
                      ? (context) => coverBuilder(context, book)
                      : null,
                ),
                SizedBox(height: tokens.spacingSm),
                Text(
                  book.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: tokens.foreground,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                if (book.author.isNotEmpty)
                  Text(
                    book.author,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: tokens.mutedForeground),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
