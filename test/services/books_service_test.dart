import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/models/book.dart';
import 'package:quark/models/book_filters.dart';
import 'package:quark/models/book_sort.dart';
import 'package:quark/services/books_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart'
    show BookKindFilter, BookStatusFilter;

import '../support/fake_quark_http.dart';

/// The books API (#1678, #4886): `GET /api/v0/books`, read into `Book`s.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  useFakeQuark();

  test('lists the books the Quark found, in the order asked for', () async {
    answer(200, [
      {
        'relPath': 'library/sci-fi/Dune.epub',
        'fileName': 'Dune.epub',
        'size': 2048,
        'type': 'epub',
        'mtime': 1767225600,
        'deviceSerial': 'STICK',
        'title': 'Dune',
        'authors': ['Frank Herbert'],
        'series': '',
        'seriesIndex': 0,
        'format': 'epub',
        'hasCover': true,
        'progress': 0.25,
        'finished': false,
        'lastRead': '2026-12-01T10:00:00Z',
      },
    ]);

    final book = (await BooksService.list(BookSort.author)).single;

    expect(requests.single.method, 'GET');
    expect(requests.single.url.path, '/api/v0/books');
    expect(requests.single.url.queryParameters, {'sort': 'author'});
    expect(book.path, 'library/sci-fi/Dune.epub');
    expect(book.fileName, 'Dune.epub');
    expect(book.deviceSerial, 'STICK');
    expect(book.key, 'STICK_library/sci-fi/Dune.epub');
    expect(book.displayTitle, 'Dune');
    expect(book.authors, ['Frank Herbert']);
    expect(book.isPdf, isFalse);
    expect(book.hasCover, isTrue);
    expect(book.progress, 0.25);
    expect(book.finished, isFalse);
    expect(book.lastRead, DateTime.utc(2026, 12, 1, 10));
    expect(book.inProgress, isTrue);
  });

  test('sends the search, reading state and kind to the Quark', () async {
    answer(200, const []);

    await BooksService.list(
      BookSort.title,
      const BookFilters(
        query: 'dune',
        status: BookStatusFilter.reading,
        kind: BookKindFilter.pdf,
        drive: 'STICK',
      ),
    );

    // The drive is not the Quark's to filter.
    expect(requests.single.url.queryParameters, {
      'sort': 'title',
      'q': 'dune',
      'status': 'reading',
      'format': 'pdf',
    });
  });

  test('a book with no title of its own is called by its file name', () async {
    answer(200, [
      {
        'relPath': '/Manual.pdf',
        'fileName': 'Manual.pdf',
        'deviceSerial': '',
        'format': 'pdf',
      },
    ]);

    final book = (await BooksService.list(BookSort.title)).single;

    expect(book.path, 'Manual.pdf');
    expect(book.key, 'Manual.pdf');
    expect(book.displayTitle, 'Manual.pdf');
    expect(book.authors, isEmpty);
    expect(book.isPdf, isTrue);
    expect(book.hasCover, isFalse);
    expect(book.progress, 0);
    expect(book.lastRead, isNull);
    expect(book.inProgress, isFalse);
  });

  test('a Quark with no books lists none', () async {
    answer(200, const <Object>[]);
    expect(await BooksService.list(BookSort.recent), isEmpty);
  });

  test('a refusal throws the status for Errors to read', () async {
    answer(500, {'error': 'error walking directory /data/files'});
    await expectLater(
      BooksService.list(BookSort.recent),
      throwsA(isA<ApiException>().having((e) => e.statusCode, 'status', 500)),
    );
  });

  test('marks a book finished or unread for the reader (#4891)', () async {
    answer(200, {'progress': 0, 'finished': false});
    await BooksService.setFinished(
      const Book(
        path: 'a/Dune.epub',
        fileName: 'Dune.epub',
        deviceSerial: 'STICK',
      ),
      finished: false,
    );

    expect(requests.single.method, 'PUT');
    expect(requests.single.url.path, '/api/v0/reading/finished');
    expect(jsonDecode(requests.single.body), {
      'relPath': 'a/Dune.epub',
      'deviceSerial': 'STICK',
      'finished': false,
    });
  });

  test('a refused mark throws the status for Errors to read', () async {
    answer(404, {'error': 'book not found'});
    await expectLater(
      BooksService.setFinished(
        const Book(path: 'gone.epub', fileName: 'gone.epub'),
        finished: true,
      ),
      throwsA(isA<ApiException>()),
    );
  });

  test('reads a book\'s details for About this book (#4896)', () async {
    answer(200, {
      'language': 'en',
      'publisher': 'Atheneum',
      'published': '1971',
      'description': 'One.\n\nTwo.',
      'pageCount': 0,
      'startedAt': '2026-12-01T10:00:00Z',
    });
    final details = await BooksService.details(
      const Book(
        path: 'a/Tombs.epub',
        fileName: 'Tombs.epub',
        deviceSerial: 'STICK',
      ),
    );

    expect(requests.single.method, 'GET');
    expect(requests.single.url.path, '/api/v0/books/details');
    expect(requests.single.url.queryParameters, {
      'path': 'a/Tombs.epub',
      'serial': 'STICK',
    });
    expect(details!.language, 'en');
    expect(details.publisher, 'Atheneum');
    expect(details.published, '1971');
    expect(details.description, 'One.\n\nTwo.');
    expect(details.startedAt, DateTime.utc(2026, 12, 1, 10));
    expect(details.finishedAt, isNull);
  });

  test('a book the Quark has not read yet has no details', () async {
    answer(404, {'error': 'book not found'});
    expect(
      await BooksService.details(const Book(path: 'a.pdf', fileName: 'a.pdf')),
      isNull,
    );
    expect(requests.single.url.queryParameters, {'path': 'a.pdf'});
  });

  test('a failed details answer throws the status for Errors', () async {
    answer(500, {'error': 'boom'});
    await expectLater(
      BooksService.details(const Book(path: 'a.pdf', fileName: 'a.pdf')),
      throwsA(isA<ApiException>().having((e) => e.statusCode, 'status', 500)),
    );
  });
}
