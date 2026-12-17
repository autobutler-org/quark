import 'package:flutter_test/flutter_test.dart';
import 'package:quark/models/book_sort.dart';
import 'package:quark/services/books_service.dart';
import 'package:quark/utils/error_text.dart';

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
}
