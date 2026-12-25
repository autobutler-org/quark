import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/book_notes_controller.dart';
import 'package:quark/models/book.dart';
import 'package:quark/models/marked_book.dart';
import 'package:quark/utils/error_text.dart';

/// The Books page's Notes tab state (#5454): the listing, what each row
/// says, and what a failed or overtaken refresh leaves behind.
void main() {
  const novel = MarkedBook(
    relPath: 'books/novel.epub',
    name: 'novel.epub',
    title: 'A Novel',
    highlights: 12,
    notes: 1,
    bookmarks: 2,
  );
  const manual = MarkedBook(
    relPath: 'papers/manual.pdf',
    deviceSerial: 'STICK',
    name: 'manual.pdf',
    bookmarks: 1,
  );

  test('parses the listing and counts in words', () {
    final parsed = MarkedBook.fromJson(const {
      'deviceSerial': 'STICK',
      'relPath': 'papers/manual.pdf',
      'name': 'manual.pdf',
      'title': '',
      'bookmarks': 1,
      'highlights': 0,
      'notes': 0,
      'lastMarkedAt': '2026-12-24T10:00:00Z',
    });
    expect(parsed.key, 'STICK_papers/manual.pdf');
    expect(parsed.isPdf, isTrue);
    expect(parsed.lastMarkedAt, DateTime.utc(2026, 12, 24, 10));
    expect(parsed.summary, '1 bookmark');
    expect(novel.summary, '12 highlights · 1 note · 2 bookmarks');
    expect(novel.isPdf, isFalse);
  });

  test('lists the marked books in the order the Quark gave', () async {
    final controller = BookNotesController(
      listMarkedBooks: () async => const [manual, novel],
    );
    addTearDown(controller.dispose);
    expect(controller.loaded, isFalse);

    await controller.refresh();

    expect(controller.loaded, isTrue);
    expect(controller.error, isNull);
    final items = controller.items(const []);
    expect(items.map((i) => i.id), ['STICK_papers/manual.pdf', novel.key]);
    // With no library book to go by: the listing's title, or the file name.
    expect(items.map((i) => i.title), ['manual.pdf', 'A Novel']);
    expect(items.map((i) => i.isPdf), [true, false]);
    expect(items.map((i) => i.hasCover), [false, false]);
    expect(controller.summaryFor(items.last), novel.summary);
    expect(controller.bookFor(items.first), same(manual));
  });

  test('a book in the library brings its title, author and cover', () async {
    final controller = BookNotesController(
      listMarkedBooks: () async => const [novel],
    );
    addTearDown(controller.dispose);
    await controller.refresh();

    final item = controller.items(const [
      Book(
        path: 'books/novel.epub',
        fileName: 'novel.epub',
        title: 'A Corrected Title',
        authors: ['Jane Austen', 'A. Lady'],
        hasCover: true,
      ),
    ]).single;

    expect(item.title, 'A Corrected Title');
    expect(item.author, 'Jane Austen, A. Lady');
    expect(item.hasCover, isTrue);
  });

  test('a failed refresh keeps the last good list', () async {
    Object? failure;
    final controller = BookNotesController(
      listMarkedBooks: () async {
        final err = failure;
        if (err != null) throw err;
        return const [novel];
      },
    );
    addTearDown(controller.dispose);
    await controller.refresh();

    failure = ApiException(500, 'load your marked books');
    await controller.refresh();

    expect(controller.error, same(failure));
    expect(controller.books, const [novel]);

    failure = null;
    await controller.refresh();
    expect(controller.error, isNull);
  });
}
