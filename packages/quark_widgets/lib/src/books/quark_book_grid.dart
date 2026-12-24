import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../models/book_item.dart';
import '../theme/quark_tokens.dart';
import 'book_grid_tile.dart';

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
/// When any of the menu's callbacks is set, each tile has a three-dot menu,
/// also opened by a long press, offering **About this book**, **Mark as finished**, **Mark as
/// unread**, **Add to collection…**, **Remove from collection** and
/// **Select**, each when its callback is set. [header], when set, scrolls
/// above the first row, as the Books page's Continue reading shelf does.
///
/// While books are being selected, [selectedIds] is set: every cover wears a
/// check, ticked for the ids in it, the menus step aside, and a tap still
/// calls [onOpen], for the caller to toggle the book.
///
/// Key prefixes: `book_tile_<id>` on each book's tile, `book_menu_<id>` on its
/// menu button, `book_check_<id>` on its check while selecting, and
/// `book_about_<id>`, `book_mark_finished_<id>`, `book_mark_unread_<id>`,
/// `book_add_to_collection_<id>`, `book_remove_from_collection_<id>` and
/// `book_select_<id>` on the menu's entries.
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
    this.onMarkFinished,
    this.onMarkUnread,
    this.onAbout,
    this.onAddToCollection,
    this.onRemoveFromCollection,
    this.onSelect,
    this.onSaveOffline,
    this.onCancelOffline,
    this.onRemoveOffline,
    this.saveOfflineLabel = 'Save on this phone',
    this.removeOfflineLabel = 'Remove from this phone',
    this.savedOfflineLabel = 'Saved on this phone',
    this.selectedIds,
    this.header,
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

  /// Called with the book whose menu's **Mark as finished** was chosen. Null,
  /// with [onMarkUnread], leaves the tiles without a menu.
  final ValueChanged<BookItem>? onMarkFinished;

  /// Called with the book whose menu's **Mark as unread** was chosen.
  final ValueChanged<BookItem>? onMarkUnread;

  /// Called with the book whose menu\'s **About this book** was chosen.
  final ValueChanged<BookItem>? onAbout;

  /// Called with the book whose menu's **Add to collection…** was chosen.
  final ValueChanged<BookItem>? onAddToCollection;

  /// Called with the book whose menu's **Remove from collection** was chosen.
  final ValueChanged<BookItem>? onRemoveFromCollection;

  /// Called with the book whose menu's **Select** was chosen.
  final ValueChanged<BookItem>? onSelect;

  /// Called with the book whose menu's **Save on this phone** was chosen.
  final ValueChanged<BookItem>? onSaveOffline;

  /// Called with the book whose menu's **Cancel download** was chosen.
  final ValueChanged<BookItem>? onCancelOffline;

  /// Called with the book whose menu's **Remove from this phone** was chosen.
  final ValueChanged<BookItem>? onRemoveOffline;

  /// Menu label for [onSaveOffline].
  final String saveOfflineLabel;

  /// Menu label for [onRemoveOffline].
  final String removeOfflineLabel;

  /// Plain badge label shown on saved books.
  final String savedOfflineLabel;

  /// The ids of the books selected, while books are being selected; null
  /// when they are not.
  final Set<String>? selectedIds;

  /// Shown above the first row, scrolling with the grid; null for none.
  final Widget? header;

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
        final header = this.header;
        final selectedIds = this.selectedIds;
        final skip = header == null ? 0 : 1;
        return ListView.builder(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: EdgeInsets.all(tokens.spacingSm),
          itemCount: rows + skip,
          itemBuilder: (context, i) {
            if (header != null && i == 0) return header;
            final row = i - skip;
            return Padding(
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
                              onMarkFinished: onMarkFinished,
                              onMarkUnread: onMarkUnread,
                              onAbout: onAbout,
                              onAddToCollection: onAddToCollection,
                              onRemoveFromCollection: onRemoveFromCollection,
                              onSelect: onSelect,
                              onSaveOffline: onSaveOffline,
                              onCancelOffline: onCancelOffline,
                              onRemoveOffline: onRemoveOffline,
                              saveOfflineLabel: saveOfflineLabel,
                              removeOfflineLabel: removeOfflineLabel,
                              savedOfflineLabel: savedOfflineLabel,
                              selected: selectedIds?.contains(
                                books[row * columns + c].id,
                              ),
                            )
                          : const SizedBox.shrink(),
                    ),
                ],
              ),
            );
          },
        );
      },
    );
  }
}
