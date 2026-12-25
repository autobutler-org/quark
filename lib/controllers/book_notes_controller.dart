import 'package:flutter/foundation.dart';
import 'package:quark/models/book.dart';
import 'package:quark/models/marked_book.dart';
import 'package:quark/services/reading_annotations_service.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';
import 'package:quark_widgets/quark_widgets.dart' show BookItem;

/// Fetches the books the reader has marked, the latest marked first.
typedef ListMarkedBooksFn = Future<List<MarkedBook>> Function();

/// State behind the Books page's Notes tab (#5454): the books the reader has
/// bookmarked, highlighted or written a note in, the one marked most
/// recently first.
///
/// [refresh] keeps the last good list on screen while it fetches and after a
/// failure, so [error] only stands in for the list when there is none. A
/// refresh that an earlier one outlives is dropped.
class BookNotesController extends ChangeNotifier with SafeNotifier {
  /// [listMarkedBooks] defaults to [ReadingAnnotationsService], so a test
  /// passes a fake.
  BookNotesController({
    this.listMarkedBooks = ReadingAnnotationsService.listMarkedBooks,
  });

  final ListMarkedBooksFn listMarkedBooks;

  List<MarkedBook> _books = const [];
  Object? _error;
  bool _loaded = false;
  int _generation = 0;

  /// The reader's marked books, the latest marked first.
  List<MarkedBook> get books => _books;

  /// The thrown object from the last failed refresh; null after a good one.
  Object? get error => _error;

  /// Whether a listing has arrived, good or not.
  bool get loaded => _loaded;

  /// [books] as the package's list draws them, in the same order. A book in
  /// [libraryBooks] brings its title, author and cover; one that is not
  /// there yet goes by the title the listing gave, or its file name.
  List<BookItem> items(List<Book> libraryBooks) {
    final byKey = {for (final b in libraryBooks) b.key: b};
    return [for (final marked in _books) _item(marked, byKey[marked.key])];
  }

  static BookItem _item(MarkedBook marked, Book? book) => BookItem(
    id: marked.key,
    title:
        book?.displayTitle ??
        (marked.title.isNotEmpty ? marked.title : marked.name),
    author: book?.authors.join(', ') ?? '',
    isPdf: book?.isPdf ?? marked.isPdf,
    hasCover: book?.hasCover ?? false,
  );

  /// The marked book [item] stands for, or null when it has since gone.
  MarkedBook? bookFor(BookItem item) {
    for (final marked in _books) {
      if (marked.key == item.id) return marked;
    }
    return null;
  }

  /// What the row for [item] says about its marks, such as "12 highlights ·
  /// 3 notes".
  String summaryFor(BookItem item) => bookFor(item)?.summary ?? '';

  /// Fetches the list again.
  Future<void> refresh() async {
    final generation = ++_generation;
    try {
      final books = await listMarkedBooks();
      if (generation != _generation || isDisposed) return;
      _books = books;
      _error = null;
    } catch (e) {
      if (generation != _generation || isDisposed) return;
      _error = e;
    }
    _loaded = true;
    notifyListeners();
  }
}
