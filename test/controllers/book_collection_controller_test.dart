import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/book_collection_controller.dart';
import 'package:quark/controllers/books_controller.dart';
import 'package:quark/models/book.dart';
import 'package:quark/models/book_collection.dart';
import 'package:quark/models/book_sort.dart';
import 'package:quark/models/book_view.dart';
import 'package:quark/utils/error_text.dart';
import 'package:shared_preferences/shared_preferences.dart';

Book _book(String title, {String author = '', DateTime? lastRead}) => Book(
  path: '$title.epub',
  fileName: '$title.epub',
  title: title,
  authors: [if (author.isNotEmpty) author],
  lastRead: lastRead,
);

/// One collection's page state (#4895): its books in the order picked, put
/// in order here since the Quark sends them oldest added first, and taking
/// a book out, renaming and deleting.
void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  // Oldest added first, as the Quark sends them.
  final added = [
    _book('Emma', author: 'Austen', lastRead: DateTime.utc(2026, 1, 2)),
    _book('Dune', author: 'Herbert'),
    _book('Persuasion', author: 'Austen', lastRead: DateTime.utc(2026, 3, 1)),
    _book('Beloved', author: 'Morrison'),
  ];

  BookCollectionController controller({
    List<Book>? books,
    List<String>? calls,
    Object? failure,
  }) {
    var name = 'Book club';
    var inside = [...books ?? added];
    BookCollection answer() =>
        BookCollection(id: 7, name: name, bookCount: inside.length);
    final c = BookCollectionController(
      id: 7,
      listCollections: () async => [
        answer(),
        const BookCollection(id: 8, name: 'Other'),
      ],
      listCollectionBooks: (id) async =>
          failure != null ? throw failure : inside,
      renameCollection: (id, newName) async {
        calls?.add('rename $id $newName');
        name = newName;
        return answer();
      },
      deleteCollection: (id) async => calls?.add('delete $id'),
      removeFromCollection: (id, books) async {
        calls?.add('remove $id ${books.single.path}');
        inside = [
          for (final b in inside)
            if (b.key != books.single.key) b,
        ];
        return answer();
      },
    );
    addTearDown(c.dispose);
    return c;
  }

  test('shows the collection and its books, recently read first', () async {
    final c = controller();
    await c.refresh();

    expect(c.collection!.name, 'Book club');
    expect(c.item!.countLabel, '4 books');
    expect(c.missing, isFalse);
    expect(c.sort, BookSort.recent);
    // Read books by when, then the rest newest added first.
    expect(c.items.map((b) => b.title), [
      'Persuasion',
      'Emma',
      'Beloved',
      'Dune',
    ]);
  });

  test('every order sorts here, and is remembered for the library', () async {
    final c = controller();
    await c.refresh();

    await c.setSort(BookSort.title);
    expect(c.items.map((b) => b.title), [
      'Beloved',
      'Dune',
      'Emma',
      'Persuasion',
    ]);
    await c.setSort(BookSort.author);
    expect(c.items.map((b) => b.title), [
      'Emma',
      'Persuasion',
      'Dune',
      'Beloved',
    ]);
    await c.setSort(BookSort.added);
    expect(c.items.map((b) => b.title), [
      'Beloved',
      'Persuasion',
      'Dune',
      'Emma',
    ]);
    await c.setView(BookView.list);

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString(BooksController.sortPrefKey), 'added');
    expect(prefs.getString(BooksController.viewPrefKey), 'list');
  });

  test('starts in the order and view the library chose', () async {
    SharedPreferences.setMockInitialValues({
      BooksController.sortPrefKey: 'title',
      BooksController.viewPrefKey: 'list',
    });
    final c = controller();
    await c.refresh();

    expect(c.sort, BookSort.title);
    expect(c.view, BookView.list);
    expect(c.items.first.title, 'Beloved');
  });

  test('removing a book takes it out and recounts', () async {
    final calls = <String>[];
    final c = controller(calls: calls);
    await c.refresh();

    await c.remove(c.items.firstWhere((b) => b.title == 'Dune'));

    expect(calls, ['remove 7 Dune.epub']);
    expect(c.items.map((b) => b.title), isNot(contains('Dune')));
    expect(c.item!.countLabel, '3 books');
  });

  test('rename and delete reach the Quark', () async {
    final calls = <String>[];
    final c = controller(calls: calls);
    await c.refresh();

    await c.rename('Reading group');
    expect(c.collection!.name, 'Reading group');
    await c.delete();
    expect(calls, ['rename 7 Reading group', 'delete 7']);
  });

  test(
    'a collection the Quark no longer has is missing, not an error',
    () async {
      final c = controller(failure: ApiException(404, 'list'));
      await c.refresh();

      expect(c.missing, isTrue);
      expect(c.error, isNull);

      final broken = controller(failure: ApiException(500, 'list'));
      await broken.refresh();
      expect(broken.missing, isFalse);
      expect(broken.error, isA<ApiException>());
    },
  );
}
