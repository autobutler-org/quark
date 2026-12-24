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
/// Each book's menu also offers **Add to collection…**, **Remove from
/// collection** and **Select**, each when its callback is set, and while
/// books are being selected [selectedIds] puts a check on every cover
/// (#4895). A collection's page passes its own [emptyHeadline] and
/// [emptySubtext].
///
/// With [onAddBooks], the empty library has an **Add books** button that
/// opens the file picker (#4900).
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
/// `books_clear_filters` the no-match state's button, and `books_add_empty`
/// the empty library's Add books.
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
    this.listeningShelf = const [],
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
    this.emptyHeadline = 'No books yet',
    this.emptySubtext =
        'Add PDF, EPUB and M4B books from this device. Books you put in Files '
        'show up here too.',
    this.coverBuilder,
    this.filtered = false,
    this.onClearFilters,
    this.onAddBooks,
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

  /// The audiobooks in progress, for the Continue listening shelf (#4932);
  /// empty leaves the shelf out.
  final List<BookItem> listeningShelf;

  /// Called with the book whose menu's **Mark as finished** was chosen.
  final ValueChanged<BookItem>? onMarkFinished;

  /// Called with the book whose menu's **Mark as unread** was chosen.
  final ValueChanged<BookItem>? onMarkUnread;

  /// Called with the book whose menu's **About this book** was chosen.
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

  /// Label for [onSaveOffline].
  final String saveOfflineLabel;

  /// Label for [onRemoveOffline].
  final String removeOfflineLabel;

  /// Plain badge label for saved books.
  final String savedOfflineLabel;

  /// The ids of the books picked while selecting; null when not selecting.
  final Set<String>? selectedIds;

  /// The empty state's headline when nothing is filtered.
  final String emptyHeadline;

  /// The empty state's line under [emptyHeadline].
  final String emptySubtext;

  /// Builds a book's cover image; null draws every cover as a placeholder.
  final Widget Function(BuildContext context, BookItem book)? coverBuilder;

  /// Whether a search or filter narrows [books], which makes an empty list
  /// "No books match" rather than "No books yet".
  final bool filtered;

  /// Called by the no-match state's button, which clears the search and
  /// filters.
  final VoidCallback? onClearFilters;

  /// Called by the empty library's **Add books**; null leaves the button
  /// out.
  final VoidCallback? onAddBooks;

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
    // The shelves step aside while selecting, so a book is never on screen
    // twice with one check.
    QuarkBookShelfRow buildShelf(
      List<BookItem> items, {
      required String title,
      required String keyPrefix,
    }) => QuarkBookShelfRow(
      books: items,
      title: title,
      keyPrefix: keyPrefix,
      coverBuilder: coverBuilder,
      onOpen: onOpen,
      onMarkFinished: onMarkFinished,
      onMarkUnread: onMarkUnread,
      onAbout: onAbout,
      onAddToCollection: onAddToCollection,
      onSaveOffline: onSaveOffline,
      onCancelOffline: onCancelOffline,
      onRemoveOffline: onRemoveOffline,
      saveOfflineLabel: saveOfflineLabel,
      removeOfflineLabel: removeOfflineLabel,
      savedOfflineLabel: savedOfflineLabel,
    );
    final shelves = selectedIds != null
        ? const <Widget>[]
        : [
            if (shelf.isNotEmpty)
              buildShelf(
                shelf,
                title: 'Continue reading',
                keyPrefix: 'book_shelf',
              ),
            if (listeningShelf.isNotEmpty)
              buildShelf(
                listeningShelf,
                title: 'Continue listening',
                keyPrefix: 'book_listening_shelf',
              ),
          ];
    final Widget? header = switch (shelves.length) {
      0 => null,
      1 => shelves.single,
      _ => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: shelves,
      ),
    };
    if (books.isEmpty) {
      return CustomScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          if (header != null && !filtered) SliverToBoxAdapter(child: header),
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
                : EmptyStateWidget(
                    icon: QuarkIcons.menu_book_outlined,
                    headline: emptyHeadline,
                    subtext: emptySubtext,
                    action: onAddBooks == null
                        ? null
                        : FilledButton.icon(
                            key: const ValueKey('books_add_empty'),
                            onPressed: onAddBooks,
                            icon: const Icon(QuarkIcons.add),
                            label: const Text('Add books'),
                          ),
                  ),
          ),
        ],
      );
    }
    final skip = header == null ? 0 : 1;
    return switch (view) {
      BookView.grid => QuarkBookGrid(
        books: books,
        coverBuilder: coverBuilder,
        onOpen: onOpen,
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
        selectedIds: selectedIds,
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
                onAddToCollection: onAddToCollection,
                onRemoveFromCollection: onRemoveFromCollection,
                onSelect: onSelect,
                onSaveOffline: onSaveOffline,
                onCancelOffline: onCancelOffline,
                onRemoveOffline: onRemoveOffline,
                saveOfflineLabel: saveOfflineLabel,
                removeOfflineLabel: removeOfflineLabel,
                savedOfflineLabel: savedOfflineLabel,
                selected: selectedIds?.contains(books[i - skip].id),
              ),
      ),
    };
  }
}
