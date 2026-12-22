import 'package:flutter/foundation.dart';
import 'package:quark/controllers/books_controller.dart';
import 'package:quark/models/author_rename.dart';
import 'package:quark/models/book.dart';
import 'package:quark/models/book_filters.dart';
import 'package:quark/models/book_group.dart';
import 'package:quark/models/book_sort.dart';
import 'package:quark/models/book_view.dart';
import 'package:quark/services/books_service.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';
import 'package:quark_widgets/quark_widgets.dart' show BookItem;
import 'package:shared_preferences/shared_preferences.dart';

/// Renames an author on the Quark.
typedef RenameAuthorFn = Future<AuthorRename> Function(String from, String to);

/// Puts back what a rename changed.
typedef UndoRenameAuthorFn = Future<AuthorRename> Function(AuthorRename rename);

/// State behind one author's or one series' page (#4893): the books of the
/// author or series [name], from the whole library.
///
/// The Quark has no author or series filter, so [refresh] asks for every
/// book by title and keeps this one's, matching the name without case as
/// the Quark's own lists do. An empty author [name] keeps the books that
/// name no author. An author's books stay in title order; a series' go in
/// series order, each titled with its number — "Book 2: The Two Towers" —
/// and those without a number after them. The grid or list choice is the
/// library's, under [BooksController.viewPrefKey].
class BookGroupController extends ChangeNotifier with SafeNotifier {
  /// The author or series [name], as [kind] says. [listBooks] defaults to
  /// [BooksService.list], so a test passes a fake.
  BookGroupController({
    required this.kind,
    required this.name,
    this.listBooks = BooksService.list,
    this.renameAuthor = BooksService.renameAuthor,
    this.undoRename = BooksService.undoRenameAuthor,
  }) {
    _loaded = _load();
  }

  /// Whether [name] is an author or a series.
  final BookGroupKind kind;

  /// The author's or the series' name; an empty author is "Unknown author".
  final String name;

  final ListBooksFn listBooks;
  final RenameAuthorFn renameAuthor;

  /// Puts back what a [rename] changed. It still works once the page, and this,
  /// have gone.
  final UndoRenameAuthorFn undoRename;

  late final Future<void> _loaded;
  List<Book> _books = const [];
  List<BookItem> _items = const [];
  Map<String, String> _authors = const {};
  bool _hasListed = false;
  Object? _error;
  BookView _view = BookView.grid;
  int _generation = 0;

  /// What the page is called: the name, or "Unknown author".
  String get title => name.isEmpty && kind == BookGroupKind.author
      ? BooksController.unknownAuthorName
      : name;

  /// The author's or the series' books, in order.
  List<Book> get books => _books;

  /// [books] as the package's grid and list draw them.
  List<BookItem> get items => _items;

  /// Whether a listing has come yet.
  bool get hasListed => _hasListed;

  /// The thrown object from the last failed refresh; null after a good one.
  Object? get error => _error;

  /// Whether the books show as a grid of covers or as a list.
  BookView get view => _view;

  /// The book an item from [items] stands for, or null when it has gone.
  Book? bookFor(BookItem item) =>
      _books.where((b) => b.key == item.id).firstOrNull;

  /// Whether there is an author here to rename (#5230): "Unknown author" is no
  /// one, and a name with no books has nothing to change.
  bool get canRename =>
      kind == BookGroupKind.author && name.isNotEmpty && _books.isNotEmpty;

  /// The author the library already has by [to], as it spells it, whom a rename
  /// would join this one to. Null when there is none, and for this author's own
  /// name in other capitals.
  String? authorToJoin(String to) {
    final key = tidyName(to).toLowerCase();
    return key == name.toLowerCase() ? null : _authors[key];
  }

  /// Renames the author to [to], for everyone, on every book the reader can
  /// change. Throws when the Quark refuses. The page goes to the new name: this
  /// one keeps the old.
  Future<AuthorRename> rename(String to) => renameAuthor(name, tidyName(to));

  /// [name] as the Quark keeps it, with one space between words.
  static String tidyName(String name) =>
      name.trim().replaceAll(RegExp(r'\s+'), ' ');

  Future<void> _load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      _view =
          BookView.parse(prefs.getString(BooksController.viewPrefKey)) ?? _view;
    } catch (_) {
      // Unreadable preferences leave the default; the books still load.
    }
  }

  /// Fetches the library and keeps this author's or series' books. A failed
  /// one keeps the books it had and sets [error].
  Future<void> refresh() async {
    await _loaded;
    final generation = ++_generation;
    try {
      final library = await listBooks(BookSort.title, const BookFilters());
      if (generation != _generation) return;
      _books = belongingTo(kind, name, library);
      _items = [for (final b in _books) _itemFor(b)];
      _authors = {
        for (final b in library.reversed)
          for (final a in b.authors) a.toLowerCase(): a,
      };
      _hasListed = true;
      _error = null;
    } catch (e) {
      if (generation != _generation) return;
      _error = e;
    }
    notifyListeners();
  }

  /// The books of [library] by the author, or in the series, [name], in the
  /// page's order.
  static List<Book> belongingTo(
    BookGroupKind kind,
    String name,
    Iterable<Book> library,
  ) {
    final key = name.toLowerCase();
    return switch (kind) {
      BookGroupKind.author => [
        for (final b in library)
          if (key.isEmpty
              ? b.authors.isEmpty
              : b.authors.any((a) => a.toLowerCase() == key))
            b,
      ],
      BookGroupKind.series => [
        for (final b in library)
          if (b.series.toLowerCase() == key) b,
      ]..sort(_bySeriesNumber),
    };
  }

  /// Series order: by number, with those that have none last, and books
  /// of one number by title.
  static int _bySeriesNumber(Book a, Book b) {
    double at(Book x) => x.seriesIndex > 0 ? x.seriesIndex : double.infinity;
    final byNumber = at(a).compareTo(at(b));
    return byNumber != 0
        ? byNumber
        : a.displayTitle.toLowerCase().compareTo(b.displayTitle.toLowerCase());
  }

  /// [b] as the grid and list draw it, numbered in a series.
  BookItem _itemFor(Book b) {
    final item = BooksController.itemFor(b);
    if (kind != BookGroupKind.series || b.seriesIndex <= 0) return item;
    return BookItem(
      id: item.id,
      title: 'Book ${seriesNumber(b.seriesIndex)}: ${item.title}',
      author: item.author,
      isPdf: item.isPdf,
      isAudiobook: item.isAudiobook,
      hasCover: item.hasCover,
      progress: item.progress,
      finished: item.finished,
      drive: item.drive,
    );
  }

  /// A series number as a reader writes it: "2", or "1.5" for a book
  /// between two.
  static String seriesNumber(double index) => index == index.truncateToDouble()
      ? index.toInt().toString()
      : index.toString();
}
