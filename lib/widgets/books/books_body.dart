import 'package:material_ui/material_ui.dart';
import 'package:quark/models/book_view.dart';
import 'package:quark/widgets/slides/slides_error_view.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Everything under the Books app bar: the load state, the error or
/// disconnected view, the empty state, or the books as a [QuarkBookGrid] of
/// covers or a list of [QuarkBookListRow]s (#1678, #4889). When the books
/// span more than one drive, each list row names its drive, as Docs, Sheets
/// and Slides do (#3980).
///
/// Above the books, a [QuarkBookShelfRow] of [shelf] — Continue reading —
/// scrolls with them, and is left out when [shelf] is empty (#4891). Each
/// book's menu offers **About this book**, **Mark as finished** and **Mark
/// as unread**.
///
/// While a search or filter is on ([filtered]), an empty listing reads "No
/// books match", with a button that clears them (#4892).
///
/// Every state scrolls, so a phone, whose bar has no refresh button, can
/// pull it to refresh (#4150).
///
/// Key prefixes: `book_tile_<path>` on a book on the internal drive, and
/// `book_tile_<serial>_<path>` on any other drive, where the path is the
/// book's path under that drive's files root, in both views; the same id
/// after `book_shelf_tile_` on the shelf, after `book_menu_` and
/// `book_shelf_menu_` on the menu buttons, and after `book_about_` on the
/// menu's About this book.
/// [SlidesErrorView]'s `slides_retry` is the retry button, and
/// `books_clear_filters` the no-match state's button.
class BooksBody extends StatelessWidget {
  /// Shows [books], or the state standing in for them.
  const BooksBody({
    required this.loading,
    required this.error,
    required this.books,
    required this.view,
    required this.onRetry,
    required this.onOpen,
    this.shelf = const [],
    this.onMarkFinished,
    this.onMarkUnread,
    this.onAbout,
    this.coverBuilder,
    this.filtered = false,
    this.onClearFilters,
    super.key,
  });

  /// Whether the first listing is still on its way, with nothing to show.
  final bool loading;

  /// The thrown object from the last refresh, not its message —
  /// [SlidesErrorView] decides what it means.
  final Object? error;

  /// The books to show, in order.
  final List<BookItem> books;

  /// Whether to show a grid of covers or a list.
  final BookView view;

  /// Called by the error view's retry button.
  final VoidCallback onRetry;

  /// Called with the book tapped.
  final ValueChanged<BookItem> onOpen;

  /// The books in progress, for the Continue reading shelf; empty leaves
  /// the shelf out.
  final List<BookItem> shelf;

  /// Called with the book whose menu's **Mark as finished** was chosen.
  final ValueChanged<BookItem>? onMarkFinished;

  /// Called with the book whose menu's **Mark as unread** was chosen.
  final ValueChanged<BookItem>? onMarkUnread;

  /// Called with the book whose menu's **About this book** was chosen.
  final ValueChanged<BookItem>? onAbout;

  /// Builds a book's cover image; null draws every cover as a placeholder.
  final Widget Function(BuildContext context, BookItem book)? coverBuilder;

  /// Whether a search or filter narrows [books], which makes an empty list
  /// "No books match" rather than "No books yet".
  final bool filtered;

  /// Called by the no-match state's button, which clears the search and
  /// filters.
  final VoidCallback? onClearFilters;

  @override
  Widget build(BuildContext context) {
    if (loading) return const Center(child: QuarkLoader());
    final error = this.error;
    if (error != null) {
      return SlidesErrorView(
        error: error,
        action: 'load your books',
        onRetry: onRetry,
      );
    }
    if (books.isEmpty) {
      return CustomScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          SliverFillRemaining(
            hasScrollBody: false,
            child: filtered
                ? EmptyStateWidget(
                    icon: QuarkIcons.menu_book_outlined,
                    headline: 'No books match',
                    subtext: 'Try other words, or show every book.',
                    action: FilledButton(
                      key: const ValueKey('books_clear_filters'),
                      onPressed: onClearFilters,
                      child: const Text('Clear search and filters'),
                    ),
                  )
                : const EmptyStateWidget(
                    icon: QuarkIcons.menu_book_outlined,
                    headline: 'No books yet',
                    subtext:
                        'PDF and EPUB files you add to Files show up here.',
                  ),
          ),
        ],
      );
    }
    final header = shelf.isEmpty
        ? null
        : QuarkBookShelfRow(
            books: shelf,
            coverBuilder: coverBuilder,
            onOpen: onOpen,
            onMarkFinished: onMarkFinished,
            onMarkUnread: onMarkUnread,
            onAbout: onAbout,
          );
    final skip = header == null ? 0 : 1;
    return switch (view) {
      BookView.grid => QuarkBookGrid(
        books: books,
        coverBuilder: coverBuilder,
        onOpen: onOpen,
        onMarkFinished: onMarkFinished,
        onMarkUnread: onMarkUnread,
        onAbout: onAbout,
        header: header,
      ),
      BookView.list => ListView.separated(
        physics: const AlwaysScrollableScrollPhysics(),
        itemCount: books.length + skip,
        separatorBuilder: (_, _) => const Divider(height: 1),
        itemBuilder: (context, i) => header != null && i == 0
            ? header
            : QuarkBookListRow(
                book: books[i - skip],
                coverBuilder: coverBuilder,
                onOpen: onOpen,
                onMarkFinished: onMarkFinished,
                onMarkUnread: onMarkUnread,
                onAbout: onAbout,
              ),
      ),
    };
  }
}
