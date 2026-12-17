import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:quark/controllers/book_collections_controller.dart';
import 'package:quark/controllers/books_controller.dart';
import 'package:quark/models/book.dart';
import 'package:quark/models/book_collection.dart';
import 'package:quark/models/book_sort.dart';
import 'package:quark/models/book_view.dart';
import 'package:quark/services/books_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';
import 'package:quark_widgets/quark_widgets.dart'
    show BookCollectionItem, BookItem;
import 'package:shared_preferences/shared_preferences.dart';

/// State behind one book collection's page (#4895): the collection, its
/// books in the order the reader picks, and the changes the page makes —
/// taking a book out, renaming the collection, deleting it.
///
/// The Quark sends a collection's books oldest added first and sorts none
/// of them, so the order is put here: **Recently read** puts the books last
/// read first and the rest newest added first, **Recently added** means
/// added to this collection, and **Title** and **Author** go A to Z. The
/// order and the grid or list choice are the library's, remembered under
/// [BooksController.sortPrefKey] and [BooksController.viewPrefKey], so the
/// reader picks them once.
///
/// A collection the Quark no longer has — deleted on another device — sets
/// [missing] rather than [error].
class BookCollectionController extends ChangeNotifier with SafeNotifier {
  /// The collection [id]. Every call defaults to [BooksService], so a test
  /// passes fakes.
  BookCollectionController({
    required this.id,
    this.listCollections = BooksService.listCollections,
    this.listCollectionBooks = BooksService.listCollectionBooks,
    this.renameCollection = BooksService.renameCollection,
    this.deleteCollection = BooksService.deleteCollection,
    this.removeFromCollection = BooksService.removeFromCollection,
  }) {
    _loaded = _load();
  }

  /// The Quark's id for the collection.
  final int id;

  final ListCollectionsFn listCollections;
  final ListCollectionBooksFn listCollectionBooks;
  final RenameCollectionFn renameCollection;
  final DeleteCollectionFn deleteCollection;
  final ChangeCollectionBooksFn removeFromCollection;

  late final Future<void> _loaded;
  SharedPreferences? _prefs;
  BookCollection? _collection;
  List<Book> _added = const [];
  List<Book> _books = const [];
  Object? _error;
  bool _missing = false;
  BookSort _sort = BookSort.recent;
  BookView _view = BookView.grid;
  int _generation = 0;

  /// The collection, once the first listing is in; null before.
  BookCollection? get collection => _collection;

  /// [collection] as the package's widgets draw it; null before the first
  /// listing.
  BookCollectionItem? get item {
    final c = _collection;
    return c == null
        ? null
        : BookCollectionItem(
            id: '${c.id}',
            name: c.name,
            bookCount: c.bookCount,
            hasCover: c.hasCover,
          );
  }

  /// The books in it, in [sort] order.
  List<Book> get books => _books;

  /// [books] as the package's grid and list draw them.
  List<BookItem> get items => [
    for (final b in _books) BooksController.itemFor(b),
  ];

  /// The thrown object from the last failed refresh; null after a good one.
  Object? get error => _error;

  /// Whether the Quark has no collection [id] for this reader.
  bool get missing => _missing;

  /// The order the books are in.
  BookSort get sort => _sort;

  /// Whether the books show as a grid of covers or as a list.
  BookView get view => _view;

  /// The book an item from [items] stands for, or null when it has gone.
  Book? bookFor(BookItem item) {
    for (final b in _books) {
      if (b.key == item.id) return b;
    }
    return null;
  }

  Future<void> _load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      _prefs = prefs;
      _sort =
          BookSort.parse(prefs.getString(BooksController.sortPrefKey)) ?? _sort;
      _view =
          BookView.parse(prefs.getString(BooksController.viewPrefKey)) ?? _view;
    } catch (_) {
      // Unreadable preferences leave the defaults; the books still load.
    }
    notifyListeners();
  }

  /// Fetches the collection and its books again. A listing that lands after
  /// a newer one began is dropped.
  Future<void> refresh() async {
    await _loaded;
    final generation = ++_generation;
    try {
      final (collections, books) = await (
        listCollections(),
        listCollectionBooks(id),
      ).wait;
      if (generation != _generation) return;
      _collection = collections.where((c) => c.id == id).firstOrNull;
      _missing = _collection == null;
      _added = books;
      _apply();
      _error = null;
    } catch (e) {
      if (generation != _generation) return;
      final cause = e is ParallelWaitError ? _firstError(e) : e;
      _missing = cause is ApiException && cause.statusCode == 404;
      _error = _missing ? null : cause;
    }
    notifyListeners();
  }

  static Object? _firstError(ParallelWaitError e) {
    final (a, b) = e.errors as (AsyncError?, AsyncError?);
    return (a ?? b)?.error;
  }

  /// Puts [_added] in [sort] order.
  void _apply() {
    final newest = _added.reversed.toList();
    int byTitle(Book a, Book b) =>
        a.displayTitle.toLowerCase().compareTo(b.displayTitle.toLowerCase());
    final compare = switch (_sort) {
      BookSort.added => null,
      BookSort.recent => (Book a, Book b) {
        final ra = a.lastRead, rb = b.lastRead;
        if (ra == null || rb == null) {
          return (ra == null ? 1 : 0) - (rb == null ? 1 : 0);
        }
        return rb.compareTo(ra);
      },
      BookSort.title => byTitle,
      BookSort.author => (Book a, Book b) {
        final first = (a.authors.firstOrNull ?? '').toLowerCase().compareTo(
          (b.authors.firstOrNull ?? '').toLowerCase(),
        );
        return first != 0 ? first : byTitle(a, b);
      },
    };
    if (compare == null) {
      _books = newest;
      return;
    }
    // List.sort is not stable; the place a book was added breaks ties.
    final place = {for (var i = 0; i < newest.length; i++) newest[i]: i};
    _books = newest
      ..sort((a, b) {
        final c = compare(a, b);
        return c != 0 ? c : place[a]!.compareTo(place[b]!);
      });
  }

  /// Puts the books in [sort] order and remembers it for the library too.
  Future<void> setSort(BookSort sort) async {
    await _loaded;
    if (sort == _sort) return;
    _sort = sort;
    _apply();
    notifyListeners();
    await _prefs?.setString(BooksController.sortPrefKey, sort.id);
  }

  /// Shows the books as [view] and remembers it for the library too.
  Future<void> setView(BookView view) async {
    await _loaded;
    if (view == _view) return;
    _view = view;
    notifyListeners();
    await _prefs?.setString(BooksController.viewPrefKey, view.id);
  }

  /// Takes the book [item] stands for out of the collection, leaving the
  /// file where it is. Throws when the Quark refuses.
  Future<void> remove(BookItem item) async {
    final book = bookFor(item);
    if (book == null) return;
    _collection = await removeFromCollection(id, [book]);
    _added = [
      for (final b in _added)
        if (b.key != book.key) b,
    ];
    _apply();
    notifyListeners();
  }

  /// Renames the collection to [name]. Throws when the Quark refuses.
  Future<void> rename(String name) async {
    _collection = await renameCollection(id, name);
    notifyListeners();
  }

  /// Deletes the collection; its books stay where they are. Throws when the
  /// Quark refuses.
  Future<void> delete() => deleteCollection(id);
}
