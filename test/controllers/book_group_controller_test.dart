// cspell:ignore Atuan Earthsea Tehanu

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/book_group_controller.dart';
import 'package:quark/controllers/books_controller.dart';
import 'package:quark/models/book.dart';
import 'package:quark/models/book_group.dart';
import 'package:quark/models/book_sort.dart';
import 'package:quark/models/book_view.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _library = [
  Book(
    path: 'tombs.epub',
    fileName: 'tombs.epub',
    title: 'The Tombs of Atuan',
    authors: ['Ursula K. Le Guin'],
    series: 'Earthsea',
    seriesIndex: 2,
  ),
  Book(
    path: 'wizard.epub',
    fileName: 'wizard.epub',
    title: 'A Wizard of Earthsea',
    authors: ['ursula k. le guin'],
    series: 'EARTHSEA',
    seriesIndex: 1,
  ),
  Book(
    path: 'tales.epub',
    fileName: 'tales.epub',
    title: 'Tales from Earthsea',
    authors: ['Ursula K. Le Guin'],
    series: 'Earthsea',
  ),
  Book(
    path: 'tehanu.epub',
    fileName: 'tehanu.epub',
    title: 'Tehanu',
    authors: ['Ursula K. Le Guin'],
    series: 'Earthsea',
    seriesIndex: 4.5,
  ),
  Book(path: 'anon.pdf', fileName: 'anon.pdf'),
  Book(
    path: 'emma.epub',
    fileName: 'emma.epub',
    title: 'Emma',
    authors: ['Jane Austen'],
  ),
];

/// One author's or one series' page (#4893): its books from the whole
/// library, matched without case, in title or series order.
void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  BookGroupController controller(BookGroupKind kind, String name) {
    final c = BookGroupController(
      kind: kind,
      name: name,
      listBooks: (sort, filters) async {
        // The whole library, in title order.
        expect(sort, BookSort.title);
        expect(filters.isActive, isFalse);
        return _library;
      },
    );
    addTearDown(c.dispose);
    return c;
  }

  test('an author keeps their books, without case', () async {
    final c = controller(BookGroupKind.author, 'Ursula K. Le Guin');
    expect(c.hasListed, isFalse);
    await c.refresh();

    expect(c.hasListed, isTrue);
    expect(c.title, 'Ursula K. Le Guin');
    expect(c.books.map((b) => b.path), [
      'tombs.epub',
      'wizard.epub',
      'tales.epub',
      'tehanu.epub',
    ]);
    // An author's books are not numbered.
    expect(c.items.first.title, 'The Tombs of Atuan');
    expect(c.bookFor(c.items.first)?.path, 'tombs.epub');
  });

  test('"Unknown author" keeps the books that name none', () async {
    final c = controller(BookGroupKind.author, '');
    await c.refresh();
    expect(c.title, BooksController.unknownAuthorName);
    expect(c.books.single.path, 'anon.pdf');
  });

  test('a series goes in series order, numbered, unnumbered last', () async {
    final c = controller(BookGroupKind.series, 'Earthsea');
    await c.refresh();

    expect(c.items.map((b) => b.title), [
      'Book 1: A Wizard of Earthsea',
      'Book 2: The Tombs of Atuan',
      'Book 4.5: Tehanu',
      'Tales from Earthsea',
    ]);
  });

  test('a failure keeps the books and is reported', () async {
    var fail = false;
    final c = BookGroupController(
      kind: BookGroupKind.author,
      name: 'Jane Austen',
      listBooks: (_, _) async {
        if (fail) throw StateError('down');
        return _library;
      },
    );
    addTearDown(c.dispose);
    await c.refresh();
    fail = true;
    await c.refresh();

    expect(c.error, isA<StateError>());
    expect(c.books.single.title, 'Emma');
  });

  test('follows the library\'s grid or list', () async {
    SharedPreferences.setMockInitialValues({
      BooksController.viewPrefKey: BookView.list.id,
    });
    final c = controller(BookGroupKind.series, 'Earthsea');
    await c.refresh();
    expect(c.view, BookView.list);
  });

  test('a series number reads as a reader writes it', () {
    expect(BookGroupController.seriesNumber(2), '2');
    expect(BookGroupController.seriesNumber(1.5), '1.5');
  });
}
