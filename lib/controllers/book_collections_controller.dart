import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:quark/models/book.dart';
import 'package:quark/models/book_collection.dart';
import 'package:quark/services/books_service.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';
import 'package:quark_widgets/quark_widgets.dart' show BookCollectionItem;

/// Fetches the reader's collections.
typedef ListCollectionsFn = Future<List<BookCollection>> Function();

/// Makes a collection called the given name.
typedef CreateCollectionFn = Future<BookCollection> Function(String name);

/// Renames a collection.
typedef RenameCollectionFn =
    Future<BookCollection> Function(int id, String name);

/// Deletes a collection, leaving its books where they are.
typedef DeleteCollectionFn = Future<void> Function(int id);

/// Fetches the books in a collection, the oldest added first.
typedef ListCollectionBooksFn = Future<List<Book>> Function(int id);

/// Puts books in a collection, or takes them out, answering the collection
/// with its new count.
typedef ChangeCollectionBooksFn =
    Future<BookCollection> Function(int id, List<Book> books);

/// State behind the Books page's Collections tab and its **Add to
/// collection** sheet (#4895): the reader's own collections, by name, and
/// the changes to them.
///
/// [create], [rename] and [delete] change a collection on the Quark and
/// then the list here, so the tab never waits on a second fetch. Each
/// throws when the Quark refuses, for the page to say why.
///
/// The sheet works on the books [startAdding] was given — one from a book's
/// menu, or the library's selection. It opens loading, while the books in
/// every collection are fetched, and [checkedIds] then holds the
/// collections that already have every one of them. [setIn] puts the books
/// in a collection or takes them out, and [createWithBooks] makes a new
/// collection holding them. A collection waiting on the Quark is in
/// [busyIds].
class BookCollectionsController extends ChangeNotifier with SafeNotifier {
  /// Every call defaults to [BooksService], so a test passes fakes.
  BookCollectionsController({
    this.listCollections = BooksService.listCollections,
    this.createCollection = BooksService.createCollection,
    this.renameCollection = BooksService.renameCollection,
    this.deleteCollection = BooksService.deleteCollection,
    this.listCollectionBooks = BooksService.listCollectionBooks,
    this.addToCollection = BooksService.addToCollection,
    this.removeFromCollection = BooksService.removeFromCollection,
  });

  final ListCollectionsFn listCollections;
  final CreateCollectionFn createCollection;
  final RenameCollectionFn renameCollection;
  final DeleteCollectionFn deleteCollection;
  final ListCollectionBooksFn listCollectionBooks;
  final ChangeCollectionBooksFn addToCollection;
  final ChangeCollectionBooksFn removeFromCollection;

  List<BookCollection> _collections = const [];
  Object? _error;
  bool _loaded = false;
  int _generation = 0;

  List<Book> _adding = const [];
  final Set<int> _checked = {};
  final Set<int> _busy = {};
  bool _sheetLoading = false;
  Object? _sheetError;

  /// The reader's collections, by name without case.
  List<BookCollection> get collections => _collections;

  /// [collections] as the package's widgets draw them, in the same order.
  List<BookCollectionItem> get items => [
    for (final c in _collections)
      BookCollectionItem(
        id: '${c.id}',
        name: c.name,
        bookCount: c.bookCount,
        hasCover: c.hasCover,
      ),
  ];

  /// The thrown object from the last failed refresh; null after a good one.
  Object? get error => _error;

  /// Whether a listing has arrived, good or not.
  bool get loaded => _loaded;

  /// The collection [item] stands for, or null when it has since gone.
  BookCollection? collectionFor(BookCollectionItem item) {
    for (final c in _collections) {
      if ('${c.id}' == item.id) return c;
    }
    return null;
  }

  /// The books the sheet is adding.
  List<Book> get adding => _adding;

  /// The ids, as [items] writes them, of the collections that hold every
  /// one of [adding].
  Set<String> get checkedIds => {for (final id in _checked) '$id'};

  /// The ids of the collections a change from the sheet is on its way to.
  Set<String> get busyIds => {for (final id in _busy) '$id'};

  /// Whether the sheet is still finding which collections hold the books.
  bool get sheetLoading => _sheetLoading;

  /// The thrown object from the sheet's last failed load, or null.
  Object? get sheetError => _sheetError;

  /// Fetches the collections again. A listing that lands after a newer one
  /// began is dropped.
  Future<void> refresh() async {
    final generation = ++_generation;
    try {
      final collections = await listCollections();
      if (generation != _generation) return;
      _collections = _sorted(collections);
      _error = null;
    } catch (e) {
      if (generation != _generation) return;
      _error = e;
    }
    _loaded = true;
    notifyListeners();
  }

  /// Makes an empty collection called [name] and lists it.
  Future<BookCollection> create(String name) async {
    final collection = await createCollection(name);
    _put(collection);
    notifyListeners();
    return collection;
  }

  /// Renames the collection [id] to [name].
  Future<BookCollection> rename(int id, String name) async {
    final collection = await renameCollection(id, name);
    _put(collection);
    notifyListeners();
    return collection;
  }

  /// Deletes the collection [id]. Its books stay where they are.
  Future<void> delete(int id) async {
    await deleteCollection(id);
    _collections = [
      for (final c in _collections)
        if (c.id != id) c,
    ];
    _checked.remove(id);
    notifyListeners();
  }

  /// Opens the sheet on [books]: fetches the collections and the books in
  /// each, and checks the ones holding every one of [books].
  Future<void> startAdding(List<Book> books) async {
    final adding = _adding = List.unmodifiable(books);
    _checked.clear();
    _busy.clear();
    _sheetLoading = true;
    _sheetError = null;
    notifyListeners();
    try {
      await refresh();
      final error = _error;
      if (error != null) throw error;
      final keys = {for (final b in adding) b.key};
      // An empty collection holds none of them, so it is not asked.
      final holding = await Future.wait([
        for (final c in _collections)
          if (c.bookCount > 0)
            listCollectionBooks(c.id).then(
              (inside) => {for (final b in inside) b.key}.containsAll(keys)
                  ? c.id
                  : null,
            ),
      ]);
      // A sheet opened on other books since then has its own load.
      if (!identical(_adding, adding)) return;
      _checked.addAll(holding.whereType<int>());
    } catch (e) {
      if (!identical(_adding, adding)) return;
      _sheetError = e;
    }
    _sheetLoading = false;
    notifyListeners();
  }

  /// Puts [adding] in the collection [item] stands for when [checked], or
  /// takes them out of it. Throws when the Quark refuses, leaving the check
  /// as it was.
  Future<void> setIn(BookCollectionItem item, bool checked) async {
    final collection = collectionFor(item);
    if (collection == null || _busy.contains(collection.id)) return;
    _busy.add(collection.id);
    notifyListeners();
    try {
      _put(
        await (checked ? addToCollection : removeFromCollection)(
          collection.id,
          _adding,
        ),
      );
      checked ? _checked.add(collection.id) : _checked.remove(collection.id);
    } finally {
      _busy.remove(collection.id);
      notifyListeners();
    }
  }

  /// Makes a collection called [name] holding [adding], and checks it.
  Future<BookCollection> createWithBooks(String name) async {
    var collection = await create(name);
    if (_adding.isEmpty) return collection;
    collection = await addToCollection(collection.id, _adding);
    _put(collection);
    _checked.add(collection.id);
    notifyListeners();
    return collection;
  }

  /// Closes the sheet's work: forgets the books it was adding.
  void stopAdding() {
    _adding = const [];
    _checked.clear();
    _busy.clear();
    _sheetError = null;
    _sheetLoading = false;
  }

  /// Lists [collection] in place of the one with its id, or adds it.
  void _put(BookCollection collection) {
    _collections = _sorted([
      for (final c in _collections)
        if (c.id != collection.id) c,
      collection,
    ]);
  }

  static List<BookCollection> _sorted(List<BookCollection> collections) =>
      [...collections]
        ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
}
