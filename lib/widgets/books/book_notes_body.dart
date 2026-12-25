import 'package:material_ui/material_ui.dart';
import 'package:quark/widgets/slides/slides_error_view.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The Books page's Notes tab (#5454): the load state, the error or
/// disconnected view, an empty state that says how marks are made, or the
/// books the reader has marked as [QuarkBookListRow]s, the one marked most
/// recently first, each saying how many highlights, notes and bookmarks it
/// holds.
///
/// Every state scrolls, so a phone, whose bar has no refresh button, can
/// pull it to refresh (#4150). An error with books already listed leaves
/// them on screen.
///
/// Key prefixes: [QuarkBookListRow]'s `book_tile_<id>` on each book,
/// `book_notes_empty` on the empty state, and [SlidesErrorView]'s
/// `slides_retry`.
class BookNotesBody extends StatelessWidget {
  /// Shows [books], or the state standing in for them.
  const BookNotesBody({
    required this.loading,
    required this.error,
    required this.books,
    required this.summaryFor,
    required this.onRetry,
    required this.onOpen,
    this.coverBuilder,
    super.key,
  });

  /// Whether the first listing is still on its way, with nothing to show.
  final bool loading;

  /// The thrown object from the last refresh, not its message.
  final Object? error;

  /// The books the reader has marked, the latest marked first.
  final List<BookItem> books;

  /// What a book's row says about its marks, such as "12 highlights · 3
  /// notes".
  final String Function(BookItem book) summaryFor;

  /// Called by the error view's retry button.
  final VoidCallback onRetry;

  /// Called with the book tapped, to open it at its notebook.
  final ValueChanged<BookItem> onOpen;

  /// Builds a book's cover image; null draws placeholders.
  final Widget Function(BuildContext context, BookItem book)? coverBuilder;

  @override
  Widget build(BuildContext context) {
    if (loading) return const Center(child: QuarkLoader());
    final error = this.error;
    if (error != null && books.isEmpty) {
      return SlidesErrorView(
        error: error,
        action: 'load your notes',
        onRetry: onRetry,
      );
    }
    if (books.isEmpty) {
      return CustomScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          SliverFillRemaining(
            hasScrollBody: false,
            child: EmptyStateWidget(
              key: const ValueKey('book_notes_empty'),
              icon: QuarkIcons.reader_note,
              headline: 'No notes yet',
              subtext:
                  'Books you bookmark, highlight or write a note in show '
                  'here. While reading, select some words and tap '
                  'Highlight, or tap the bookmark at the top of the page.',
            ),
          ),
        ],
      );
    }
    return ListView.builder(
      physics: const AlwaysScrollableScrollPhysics(),
      itemCount: books.length,
      itemBuilder: (context, i) => QuarkBookListRow(
        book: books[i],
        detail: summaryFor(books[i]),
        onOpen: onOpen,
        coverBuilder: coverBuilder,
      ),
    );
  }
}
