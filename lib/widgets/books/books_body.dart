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
/// Every state scrolls, so a phone, whose bar has no refresh button, can
/// pull it to refresh (#4150).
///
/// Key prefixes: `book_tile_<path>` on a book on the internal drive, and
/// `book_tile_<serial>_<path>` on any other drive, where the path is the
/// book's path under that drive's files root, in both views.
/// [SlidesErrorView]'s `slides_retry` is the retry button.
class BooksBody extends StatelessWidget {
  /// Shows [books], or the state standing in for them.
  const BooksBody({
    required this.loading,
    required this.error,
    required this.books,
    required this.view,
    required this.onRetry,
    required this.onOpen,
    this.coverBuilder,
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

  /// Builds a book's cover image; null draws every cover as a placeholder.
  final Widget Function(BuildContext context, BookItem book)? coverBuilder;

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
      return const CustomScrollView(
        physics: AlwaysScrollableScrollPhysics(),
        slivers: [
          SliverFillRemaining(
            hasScrollBody: false,
            child: EmptyStateWidget(
              icon: QuarkIcons.menu_book_outlined,
              headline: 'No books yet',
              subtext: 'PDF and EPUB files you add to Files show up here.',
            ),
          ),
        ],
      );
    }
    return switch (view) {
      BookView.grid => QuarkBookGrid(
        books: books,
        coverBuilder: coverBuilder,
        onOpen: onOpen,
      ),
      BookView.list => ListView.separated(
        physics: const AlwaysScrollableScrollPhysics(),
        itemCount: books.length,
        separatorBuilder: (_, _) => const Divider(height: 1),
        itemBuilder: (context, i) => QuarkBookListRow(
          book: books[i],
          coverBuilder: coverBuilder,
          onOpen: onOpen,
        ),
      ),
    };
  }
}
