import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/books_controller.dart';
import 'package:quark/models/book.dart';
import 'package:quark/models/book_sort.dart';
import 'package:quark/models/book_view.dart';
import 'package:shared_preferences/shared_preferences.dart';

Book _book(String path, {String serial = '', String title = ''}) => Book(
  path: path,
  fileName: path.split('/').last,
  deviceSerial: serial,
  title: title,
);

/// The Books page's state (#1678, #4889): the listing in the chosen order,
/// the view, remembering both, and what a failed refresh leaves behind.
void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('lists the books in the order the Quark sends them', () async {
    final asked = <BookSort>[];
    final c = BooksController(
      listBooks: (sort) async {
        asked.add(sort);
        return [_book('z/Apple.epub', title: 'Apple'), _book('a/zebra.pdf')];
      },
    );
    addTearDown(c.dispose);
    expect(c.books, isEmpty);

    await c.refresh();

    // Recently read until the reader picks another order.
    expect(asked, [BookSort.recent]);
    expect(c.items.map((b) => b.title), ['Apple', 'zebra.pdf']);
    expect(c.items.map((b) => b.id), ['z/Apple.epub', 'a/zebra.pdf']);
    expect(c.items.last.isPdf, isTrue);
    expect(c.error, isNull);
    expect(c.bookFor(c.items.first)!.path, 'z/Apple.epub');
  });

  test('a new order fetches the books again and is remembered', () async {
    final asked = <BookSort>[];
    final c = BooksController(
      listBooks: (sort) async {
        asked.add(sort);
        return const [];
      },
    );
    addTearDown(c.dispose);
    await c.refresh();

    await c.setSort(BookSort.author);
    expect(c.sort, BookSort.author);
    expect(asked, [BookSort.recent, BookSort.author]);

    // The same order again is not a change.
    await c.setSort(BookSort.author);
    expect(asked, hasLength(2));

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString(BooksController.sortPrefKey), 'author');
  });

  test('the view is remembered', () async {
    final c = BooksController(listBooks: (_) async => const []);
    addTearDown(c.dispose);
    expect(c.view, BookView.grid);

    await c.setView(BookView.list);
    expect(c.view, BookView.list);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString(BooksController.viewPrefKey), 'list');
  });

  test('a new controller starts with the remembered order and view', () async {
    SharedPreferences.setMockInitialValues({
      BooksController.sortPrefKey: 'added',
      BooksController.viewPrefKey: 'list',
    });
    final asked = <BookSort>[];
    final c = BooksController(
      listBooks: (sort) async {
        asked.add(sort);
        return const [];
      },
    );
    addTearDown(c.dispose);

    await c.refresh();

    // The first fetch waits for the stored order, never fetching another.
    expect(asked, [BookSort.added]);
    expect(c.sort, BookSort.added);
    expect(c.view, BookView.list);
  });

  test('an unknown stored order or view falls back to the defaults', () async {
    SharedPreferences.setMockInitialValues({
      BooksController.sortPrefKey: 'shelf',
      BooksController.viewPrefKey: 'carousel',
    });
    final c = BooksController(listBooks: (_) async => const []);
    addTearDown(c.dispose);
    await c.refresh();

    expect(c.sort, BookSort.recent);
    expect(c.view, BookView.grid);
  });

  test('a slow fetch for an old order does not replace a newer one', () async {
    final slow = Completer<List<Book>>();
    final c = BooksController(
      listBooks: (sort) => sort == BookSort.recent
          ? slow.future
          : Future.value([_book('by-title.epub')]),
    );
    addTearDown(c.dispose);

    final first = c.refresh();
    await c.setSort(BookSort.title);
    slow.complete([_book('by-recent.epub')]);
    await first;

    expect(c.items.map((b) => b.id), ['by-title.epub']);
  });

  test('names the drive of each book when they span more than one', () async {
    final c = BooksController(
      listBooks: (_) async => [_book('a.pdf'), _book('b.pdf', serial: 'GONE')],
      listDrives: () async => throw Exception('down'),
    );
    addTearDown(c.dispose);
    await c.refresh();

    expect(c.items.map((b) => b.drive), [
      BooksController.builtInName,
      BooksController.unnamedDriveName,
    ]);
  });

  test(
    'a failed refresh keeps the listing and the next one clears the error',
    () async {
      Object? failure;
      final c = BooksController(
        listBooks: (_) async {
          final f = failure;
          if (f != null) throw f;
          return [_book('a.pdf')];
        },
      );
      addTearDown(c.dispose);
      await c.refresh();

      failure = Exception('down');
      await c.refresh();
      expect(c.error, same(failure));
      expect(c.items.single.title, 'a.pdf');

      failure = null;
      await c.refresh();
      expect(c.error, isNull);
    },
  );

  test('a refresh that lands after dispose notifies nobody', () async {
    final c = BooksController(listBooks: (_) async => [_book('a.pdf')]);
    final pending = c.refresh();
    c.dispose();
    await pending;
  });

  group('Continue reading (#4891)', () {
    Book read(String path, int day, {bool finished = false}) => Book(
      path: path,
      fileName: path,
      progress: finished ? 1 : 0.5,
      finished: finished,
      lastRead: DateTime.utc(2026, 12, day),
    );

    test('the shelf is the books in progress, last read first', () async {
      final c = BooksController(
        // Sorted by title, which the shelf ignores.
        listBooks: (_) async => [
          read('a.epub', 3),
          _book('b.epub'),
          read('c.epub', 9),
          read('d.epub', 12, finished: true),
          read('e.epub', 5),
        ],
      );
      addTearDown(c.dispose);
      await c.refresh();

      expect(c.shelf.map((b) => b.id), ['c.epub', 'e.epub', 'a.epub']);
      // Every book stays in the listing, in its own order.
      expect(c.items, hasLength(5));
    });

    test('the shelf holds at most ten', () async {
      final c = BooksController(
        listBooks: (_) async => [
          for (var day = 1; day <= 14; day++) read('$day.epub', day),
        ],
      );
      addTearDown(c.dispose);
      await c.refresh();

      expect(c.shelf, hasLength(BooksController.maxShelf));
      expect(c.shelf.first.id, '14.epub');
    });

    test('a book marked finished leaves the shelf', () async {
      var finished = false;
      final calls = <(String, bool)>[];
      final c = BooksController(
        listBooks: (_) async => [read('a.epub', 3, finished: finished)],
        setFinished: (book, {required finished}) async {
          calls.add((book.path, finished));
        },
      );
      addTearDown(c.dispose);
      await c.refresh();
      expect(c.shelf.map((b) => b.id), ['a.epub']);

      finished = true;
      await c.markFinished(c.shelf.single);

      expect(calls, [('a.epub', true)]);
      expect(c.shelf, isEmpty);
      expect(c.items.single.finished, isTrue);
    });

    test('mark unread clears the place and fetches again', () async {
      var unread = false;
      final calls = <(String, bool)>[];
      final c = BooksController(
        listBooks: (_) async => [
          unread
              ? const Book(path: 'a.epub', fileName: 'a.epub')
              : read('a.epub', 3, finished: true),
        ],
        setFinished: (book, {required finished}) async {
          calls.add((book.path, finished));
          unread = true;
        },
      );
      addTearDown(c.dispose);
      await c.refresh();

      await c.markUnread(c.items.single);

      expect(calls, [('a.epub', false)]);
      expect(c.items.single.finished, isFalse);
      expect(c.items.single.progress, 0);
      expect(c.shelf, isEmpty);
    });

    test('a refused mark throws and changes nothing', () async {
      var fetches = 0;
      final c = BooksController(
        listBooks: (_) async {
          fetches++;
          return [read('a.epub', 3)];
        },
        setFinished: (_, {required finished}) async =>
            throw Exception('refused'),
      );
      addTearDown(c.dispose);
      await c.refresh();

      await expectLater(c.markFinished(c.shelf.single), throwsException);
      expect(fetches, 1);
      expect(c.shelf, hasLength(1));
    });
  });
}
