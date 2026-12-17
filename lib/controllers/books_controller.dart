import 'package:flutter/foundation.dart';
import 'package:quark/models/book.dart';
import 'package:quark/models/book_sort.dart';
import 'package:quark/models/book_view.dart';
import 'package:quark/services/books_service.dart';
import 'package:quark/services/storage_service.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';
import 'package:quark_widgets/quark_widgets.dart' show BookItem;
import 'package:shared_preferences/shared_preferences.dart';

/// Fetches every book on the Quark, in the order asked for.
typedef ListBooksFn = Future<List<Book>> Function(BookSort sort);

/// Fetches the drives the Quark manages, to name the one a book is on.
typedef ListDrivesFn = Future<List<StorageDevice>> Function();

/// Marks a book finished, or unread, for the signed-in reader.
typedef SetBookFinishedFn =
    Future<void> Function(Book book, {required bool finished});

/// State behind the Books page (#1678, #4889): the books the Quark found, in
/// the chosen order, and whether they show as a grid of covers or a list.
///
/// The order and the view are remembered on this device, under
/// [sortPrefKey] and [viewPrefKey], not synced through the Quark. The first
/// refresh waits for them, so the page never fetches one order and then
/// another. Choosing a new order fetches the books again; a fetch that lands
/// after a newer one began is dropped.
///
/// When the books span more than one drive, each one's [Book.deviceName]
/// names its drive — "Built-in storage", or the USB drive's name — so two
/// books of one name tell apart (#3980). A failed refresh keeps the listing
/// it had and sets [error]; the next good one clears it, as on Slides.
///
/// [shelf] is the Continue reading row (#4891): the books the reader has
/// opened and not finished, most recently read first, whatever [sort] is.
/// It comes from the same listing, which carries each book's last read time,
/// so it costs no second call. [markFinished] and [markUnread] change a
/// book's state on the Quark and fetch the books again.
class BooksController extends ChangeNotifier with SafeNotifier {
  /// [listBooks] and [listDrives] default to the real services, so a test
  /// passes fakes.
  BooksController({
    this.listBooks = BooksService.list,
    this.listDrives = StorageService.listDevices,
    this.setFinished = BooksService.setFinished,
  }) {
    _loaded = _load();
  }

  final ListBooksFn listBooks;
  final ListDrivesFn listDrives;
  final SetBookFinishedFn setFinished;

  /// The most books on the Continue reading shelf.
  static const maxShelf = 10;

  /// What a book on the internal drive says it is on, as backups name it.
  static const builtInName = 'Built-in storage';

  /// What a book says it is on when its USB drive has no name the Quark gave.
  static const unnamedDriveName = 'USB drive';

  /// Where the device keeps the chosen order.
  static const sortPrefKey = 'books_sort';

  /// Where the device keeps the chosen view.
  static const viewPrefKey = 'books_view';

  late final Future<void> _loaded;
  SharedPreferences? _prefs;
  List<Book> _books = const [];
  List<BookItem> _items = const [];
  List<BookItem> _shelf = const [];
  Object? _error;
  BookSort _sort = BookSort.recent;
  BookView _view = BookView.grid;
  int _generation = 0;

  /// Every book from the last good listing, in [sort] order.
  List<Book> get books => _books;

  /// [books] as the package's grid and list draw them, in the same order.
  List<BookItem> get items => _items;

  /// The books in progress, most recently read first, at most [maxShelf].
  /// Empty when none is, and the page leaves the shelf out.
  List<BookItem> get shelf => _shelf;

  /// The thrown object from the last failed refresh, not its message — the
  /// page decides what it means. Null after a good one.
  Object? get error => _error;

  /// The order the books are in: recently read until the reader picks
  /// another.
  BookSort get sort => _sort;

  /// Whether the books show as a grid of covers or as a list.
  BookView get view => _view;

  /// The book an item from [items] stands for, or null when a refresh has
  /// since dropped it.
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
      _sort = BookSort.parse(prefs.getString(sortPrefKey)) ?? _sort;
      _view = BookView.parse(prefs.getString(viewPrefKey)) ?? _view;
    } catch (_) {
      // Unreadable preferences leave the defaults; the books still load.
    }
    notifyListeners();
  }

  /// Fetches the listing again, in [sort] order.
  Future<void> refresh() async {
    await _loaded;
    final generation = ++_generation;
    final sort = _sort;
    try {
      final books = await _named(await listBooks(sort));
      if (generation != _generation) return;
      _books = books;
      _items = [for (final b in books) _item(b)];
      final reading = [
        for (final b in books)
          if (b.inProgress) b,
      ]..sort((a, b) => b.lastRead!.compareTo(a.lastRead!));
      _shelf = [for (final b in reading.take(maxShelf)) _item(b)];
      _error = null;
    } catch (e) {
      if (generation != _generation) return;
      _error = e;
    }
    notifyListeners();
  }

  /// Puts the books in [sort] order, remembers it, and fetches them again.
  Future<void> setSort(BookSort sort) async {
    await _loaded;
    if (sort == _sort) return;
    _sort = sort;
    notifyListeners();
    await _prefs?.setString(sortPrefKey, sort.id);
    await refresh();
  }

  /// Marks the book [item] stands for finished, which takes it off [shelf],
  /// and fetches the books again. Throws when the Quark refuses.
  Future<void> markFinished(BookItem item) => _setFinished(item, true);

  /// Marks the book [item] stands for unread, forgetting the reader's place
  /// in it, and fetches the books again. Throws when the Quark refuses.
  Future<void> markUnread(BookItem item) => _setFinished(item, false);

  Future<void> _setFinished(BookItem item, bool finished) async {
    final book = bookFor(item);
    if (book == null) return;
    await setFinished(book, finished: finished);
    await refresh();
  }

  /// Shows the books as [view] and remembers it.
  Future<void> setView(BookView view) async {
    await _loaded;
    if (view == _view) return;
    _view = view;
    notifyListeners();
    await _prefs?.setString(viewPrefKey, view.id);
  }

  static BookItem _item(Book b) => BookItem(
    id: b.key,
    title: b.displayTitle,
    author: b.authors.join(', '),
    isPdf: b.isPdf,
    hasCover: b.hasCover,
    progress: b.progress,
    finished: b.finished,
    drive: b.deviceName,
  );

  /// [books] with their drive named, when they span more than one drive.
  /// A failed drive lookup still names the internal drive and calls the
  /// rest [unnamedDriveName]; it never fails the listing.
  Future<List<Book>> _named(List<Book> books) async {
    if ({for (final b in books) b.deviceSerial}.length < 2) return books;
    var names = const <String, String>{};
    try {
      names = {
        for (final d in await listDrives())
          if (d.serial.isNotEmpty && d.name.isNotEmpty) d.serial: d.name,
      };
    } catch (_) {}
    return [
      for (final b in books)
        b.onDrive(
          b.deviceSerial.isEmpty
              ? builtInName
              : names[b.deviceSerial] ?? unnamedDriveName,
        ),
    ];
  }
}
