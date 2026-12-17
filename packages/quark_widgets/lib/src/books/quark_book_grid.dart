import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../models/book_item.dart';
import '../theme/quark_tokens.dart';
import 'quark_book_grid/book_grid_tile.dart';

/// A scrolling grid of book covers, each with its title and author under it,
/// in the order given.
///
/// It picks its own number of columns from its width ([columnsFor]): two on a
/// phone, so each cover stays large enough to tap and read, and more as the
/// space grows. Rows are built as they scroll into view, each as tall as its
/// tallest title, so a large text size never clips a title. The grid always
/// scrolls, so a `RefreshIndicator` around it can pull even a short list.
///
/// The cover image comes from [coverBuilder], asked only for a book whose
/// [BookItem.hasCover] is true; every other book gets `QuarkBookCover`'s
/// placeholder.
///
/// Key prefix: `book_tile_<id>` on each book's tile.
///
/// ```dart
/// QuarkBookGrid(
///   books: books,
///   coverBuilder: (context, book) => Image.network(coverUrl(book)),
///   onOpen: open,
/// );
/// ```
class QuarkBookGrid extends StatelessWidget {
  /// Lays out [books] in a grid.
  const QuarkBookGrid({
    required this.books,
    required this.onOpen,
    this.coverBuilder,
    super.key,
  });

  /// The narrowest a column gets before the grid drops one.
  static const double minColumnWidth = 150;

  /// The most columns the grid uses, however wide it is.
  static const int maxColumns = 8;

  /// The books, in order.
  final List<BookItem> books;

  /// Called with the book tapped.
  final ValueChanged<BookItem> onOpen;

  /// Builds a book's cover image. Null draws every cover as a placeholder.
  final Widget Function(BuildContext context, BookItem book)? coverBuilder;

  /// How many columns fit in [width]: at least two, at most [maxColumns].
  static int columnsFor(double width) =>
      (width / minColumnWidth).floor().clamp(2, maxColumns);

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final gap = tokens.spacingSm;
    return LayoutBuilder(
      builder: (context, constraints) {
        final columns = columnsFor(
          math.max(0, constraints.maxWidth - 2 * tokens.spacingSm),
        );
        final rows = (books.length + columns - 1) ~/ columns;
        return ListView.builder(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: EdgeInsets.all(tokens.spacingSm),
          itemCount: rows,
          itemBuilder: (context, row) => Padding(
            padding: EdgeInsets.only(bottom: gap),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: gap,
              children: [
                for (var c = 0; c < columns; c++)
                  Expanded(
                    child: row * columns + c < books.length
                        ? BookGridTile(
                            book: books[row * columns + c],
                            onOpen: onOpen,
                            coverBuilder: coverBuilder,
                          )
                        : const SizedBox.shrink(),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}
