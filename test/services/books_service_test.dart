// cspell:ignore Atuan Earthsea Tehanu

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/models/book.dart';
import 'package:quark/models/book_collection.dart';
import 'package:quark/models/book_filters.dart';
import 'package:quark/models/book_sort.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/books_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart'
    show BookEditValue, BookKindFilter, BookStatusFilter;

import '../support/fake_quark_http.dart';

/// The books API (#1678, #4886): `GET /api/v1/books`, read into `Book`s.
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
        'coverVersion': 'v1',
        'progress': 0.25,
        'finished': false,
        'lastRead': '2026-12-01T10:00:00Z',
      },
    ]);

    final book = (await BooksService.list(BookSort.author)).single;

    expect(requests.single.method, 'GET');
    expect(requests.single.url.path, '$apiBasePath/books');
    expect(requests.single.url.queryParameters, {'sort': 'author'});
    expect(book.path, 'library/sci-fi/Dune.epub');
    expect(book.fileName, 'Dune.epub');
    expect(book.deviceSerial, 'STICK');
    expect(book.key, 'STICK_library/sci-fi/Dune.epub');
    expect(book.displayTitle, 'Dune');
    expect(book.authors, ['Frank Herbert']);
    expect(book.isPdf, isFalse);
    expect(book.hasCover, isTrue);
    expect(book.coverVersion, 'v1');
    expect(book.onDrive('attic').coverVersion, 'v1');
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

  test(
    'comics kind filter sends format=comic and parses cbr/cb7/cbt',
    () async {
      answer(200, [
        {
          'relPath': 'comics/a.cbr',
          'fileName': 'a.cbr',
          'deviceSerial': '',
          'format': 'cbr',
        },
        {
          'relPath': 'comics/b.cb7',
          'fileName': 'b.cb7',
          'deviceSerial': '',
          'format': 'cb7',
        },
        {
          'relPath': 'comics/c.cbt',
          'fileName': 'c.cbt',
          'deviceSerial': '',
          'format': 'cbt',
        },
      ]);

      final books = await BooksService.list(
        BookSort.title,
        const BookFilters(kind: BookKindFilter.cbz),
      );

      expect(requests.single.url.queryParameters['format'], 'comic');
      expect(books.map((b) => b.isComic), [true, true, true]);
    },
  );

  test('sends format=audiobook when filtering to audiobooks (#4932)', () async {
    answer(200, [
      {
        'relPath': 'Audiobooks/Dune',
        'fileName': 'Dune',
        'type': 'folder',
        'format': 'audiobook',
        'title': 'Dune',
        'authors': ['Frank Herbert'],
        'hasCover': true,
        'progress': 0.5,
      },
    ]);

    final books = await BooksService.list(
      BookSort.recent,
      const BookFilters(kind: BookKindFilter.audiobook),
    );

    expect(requests.single.url.queryParameters, {
      'sort': 'recent',
      'format': 'audiobook',
    });
    expect(books.single.isAudiobook, isTrue);
    expect(books.single.isFolder, isTrue);
  });

  test(
    'marks an audiobook finished through playback watched (#4932)',
    () async {
      answer(200, {'positionMs': 0, 'durationMs': 1000, 'watched': true});
      await BooksService.setFinished(
        const Book(
          path: 'Audiobooks/Dune',
          fileName: 'Dune',
          deviceSerial: 'STICK',
          format: 'audiobook',
          type: 'folder',
        ),
        finished: true,
      );

      expect(requests.single.method, 'PUT');
      expect(requests.single.url.path, '$apiBasePath/playback/watched');
      expect(jsonDecode(requests.single.body), {
        'relPath': 'Audiobooks/Dune',
        'deviceSerial': 'STICK',
        'watched': true,
      });
    },
  );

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
    expect(requests.single.url.path, '$apiBasePath/reading/finished');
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
    expect(requests.single.url.path, '$apiBasePath/books/details');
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

  group('correcting a book (#5228)', () {
    const book = Book(
      path: 'a/tombs.epub',
      fileName: 'tombs.epub',
      deviceSerial: 'STICK',
    );
    const corrected = {
      'title': 'The Tombs of Atuan',
      'authors': ['Ursula K. Le Guin'],
      'series': 'Earthsea',
      'seriesIndex': 2,
      'own': {
        'title': 'Unknown',
        'authors': <String>[],
        'series': '',
        'seriesIndex': 0,
      },
    };

    test('reads the details beside what the book says', () async {
      answer(200, corrected);
      final edit = await BooksService.getEdit(book);
      expect(requests.single.method, 'GET');
      expect(requests.single.url.path, '$apiBasePath/books/edits');
      expect(requests.single.url.queryParameters, {
        'path': 'a/tombs.epub',
        'serial': 'STICK',
      });
      expect(
        edit.current,
        const BookEditValue(
          title: 'The Tombs of Atuan',
          authors: ['Ursula K. Le Guin'],
          series: 'Earthsea',
          seriesNumber: 2,
        ),
      );
      expect(edit.own, const BookEditValue(title: 'Unknown'));
    });

    test('sends every field as it should read', () async {
      answer(200, corrected);
      await BooksService.saveEdit(
        book,
        const BookEditValue(title: 'Tehanu', series: 'Earthsea'),
      );
      expect(requests.single.method, 'PUT');
      expect(jsonDecode(requests.single.body), {
        'relPath': 'a/tombs.epub',
        'deviceSerial': 'STICK',
        'title': 'Tehanu',
        'authors': <String>[],
        'series': 'Earthsea',
        'seriesIndex': 0,
      });
    });

    test('sends a picture as the cover, and drops it (#5229)', () async {
      answer(200, {...corrected, 'hasCover': true, 'coverVersion': 'abc'});
      final edit = await BooksService.saveCover(
        book,
        Uint8List.fromList(utf8.encode('picture bytes')),
      );
      expect(requests.single.method, 'PUT');
      expect(requests.single.url.path, '$apiBasePath/books/cover');
      expect(requests.single.url.queryParameters, {
        'path': 'a/tombs.epub',
        'serial': 'STICK',
      });
      expect(requests.single.body, contains('name="cover"'));
      expect(requests.single.body, contains('picture bytes'));
      expect((edit.hasCover, edit.coverVersion), (true, 'abc'));

      requests.clear();
      answer(200, corrected);
      expect((await BooksService.dropCover(book)).coverVersion, '');
      expect(requests.single.method, 'DELETE');
      expect(requests.single.url.path, '$apiBasePath/books/cover');

      answer(415, {'error': 'not a picture'});
      await expectLater(
        BooksService.saveCover(book, Uint8List(1)),
        throwsA(isA<ApiException>().having((e) => e.statusCode, 'status', 415)),
      );
    });

    test('drops the corrections, and a refusal throws', () async {
      answer(200, corrected);
      await BooksService.dropEdit(book);
      expect(requests.single.method, 'DELETE');
      expect(requests.single.url.queryParameters['path'], 'a/tombs.epub');

      answer(403, {'error': 'no'});
      expect(
        () => BooksService.dropEdit(book),
        throwsA(isA<ApiException>().having((e) => e.statusCode, 'status', 403)),
      );
    });
  });

  test('renames an author and hands back what undoes it (#5230)', () async {
    const before = [
      {
        'relPath': 'a.epub',
        'deviceSerial': '',
        'authors': ['Le Guin, Ursula'],
        'authorSort': 'Le Guin, Ursula',
        'corrected': false,
      },
    ];
    answer(200, {'changed': 1, 'leftAlone': 2, 'before': before});
    final done = await BooksService.renameAuthor('Le Guin, Ursula', 'Le Guin');
    expect(requests.single.method, 'POST');
    expect(requests.single.url.path, '$apiBasePath/books/authors/rename');
    expect(jsonDecode(requests.single.body), {
      'from': 'Le Guin, Ursula',
      'to': 'Le Guin',
    });
    expect((done.changed, done.leftAlone), (1, 2));

    requests.clear();
    answer(200, {'changed': 1, 'leftAlone': 0, 'before': before});
    await BooksService.undoRenameAuthor(done);
    expect(requests.single.url.path, '$apiBasePath/books/authors/rename/undo');
    expect(jsonDecode(requests.single.body), {'before': before});

    answer(400, {'error': 'too many books'});
    await expectLater(
      BooksService.renameAuthor('a', 'b'),
      throwsA(
        isA<MessageException>().having(
          (e) => e.message,
          'message',
          'too many books',
        ),
      ),
    );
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

  group('collections (#4895)', () {
    const dune = Book(path: 'library/Dune.epub', fileName: 'Dune.epub');
    const emma = Book(
      path: 'Emma.epub',
      fileName: 'Emma.epub',
      deviceSerial: 'STICK',
    );
    const clubJson = {
      'id': 3,
      'name': 'Book club',
      'createdAt': '2026-12-01T10:00:00Z',
      'bookCount': 2,
      'cover': {
        'relPath': 'Emma.epub',
        'deviceSerial': 'STICK',
        'coverVersion': 'v2',
      },
    };

    test('lists them, each with its count and cover', () async {
      answer(200, [
        clubJson,
        {
          'id': 4,
          'name': 'Empty',
          'createdAt': '2026-12-01T10:00:00Z',
          'bookCount': 0,
        },
      ]);

      final list = await BooksService.listCollections();

      expect(requests.single.method, 'GET');
      expect(requests.single.url.path, '$apiBasePath/books/collections');
      expect(list.map((c) => c.name), ['Book club', 'Empty']);
      expect(list.first.id, 3);
      expect(list.first.bookCount, 2);
      expect(list.first.coverPath, 'Emma.epub');
      expect(list.first.coverSerial, 'STICK');
      expect(list.first.coverVersion, 'v2');
      expect(list.first.hasCover, isTrue);
      expect(list.last.hasCover, isFalse);
    });

    test('creates, renames and deletes one', () async {
      answer(201, clubJson);
      final made = await BooksService.createCollection('Book club');
      expect(requests.last.method, 'POST');
      expect(requests.last.url.path, '$apiBasePath/books/collections');
      expect(jsonDecode(requests.last.body), {'name': 'Book club'});
      expect(made.name, 'Book club');

      answer(200, clubJson);
      await BooksService.renameCollection(3, 'Reading group');
      expect(requests.last.method, 'PATCH');
      expect(requests.last.url.path, '$apiBasePath/books/collections/3');
      expect(jsonDecode(requests.last.body), {'name': 'Reading group'});

      answer(204, null);
      await BooksService.deleteCollection(3);
      expect(requests.last.method, 'DELETE');
      expect(requests.last.url.path, '$apiBasePath/books/collections/3');
    });

    test('a name already taken carries the Quark\'s sentence', () async {
      answer(409, {'error': 'a collection with that name already exists'});

      await expectLater(
        BooksService.createCollection('Book club'),
        throwsA(
          isA<MessageException>().having(
            (e) => Errors.message(e, 'make the collection'),
            'message',
            'A collection with that name already exists.',
          ),
        ),
      );
    });

    test('lists, adds and removes a collection\'s books', () async {
      answer(200, [
        {'relPath': 'library/Dune.epub', 'fileName': 'Dune.epub'},
      ]);
      final books = await BooksService.listCollectionBooks(3);
      expect(requests.last.url.path, '$apiBasePath/books/collections/3/books');
      expect(books.single.path, 'library/Dune.epub');

      answer(200, clubJson);
      final after = await BooksService.addToCollection(3, [dune, emma]);
      expect(requests.last.method, 'POST');
      expect(requests.last.url.path, '$apiBasePath/books/collections/3/books');
      expect(jsonDecode(requests.last.body), {
        'books': [
          {'relPath': 'library/Dune.epub', 'deviceSerial': ''},
          {'relPath': 'Emma.epub', 'deviceSerial': 'STICK'},
        ],
      });
      expect(after, isA<BookCollection>());
      expect(after.bookCount, 2);

      answer(200, clubJson);
      await BooksService.removeFromCollection(3, [emma]);
      expect(requests.last.method, 'DELETE');
      expect(jsonDecode(requests.last.body), {
        'books': [
          {'relPath': 'Emma.epub', 'deviceSerial': 'STICK'},
        ],
      });
    });

    test('a missing collection is a 404', () async {
      answer(404, {'error': 'collection not found'});

      await expectLater(
        BooksService.listCollectionBooks(9),
        throwsA(isA<ApiException>().having((e) => e.statusCode, 'status', 404)),
      );
    });
  });

  // #4893: the Authors and Series tabs.
  group('authors and series', () {
    test('lists the authors, each with its count and cover', () async {
      answer(200, [
        {
          'name': 'Jane Austen',
          'bookCount': 6,
          'cover': {
            'relPath': 'Emma.epub',
            'deviceSerial': 'STICK',
            'coverVersion': 'v2',
          },
        },
        {'name': 'Anon', 'bookCount': 1},
      ]);

      final list = await BooksService.listAuthors();

      expect(requests.single.method, 'GET');
      expect(requests.single.url.path, '$apiBasePath/books/authors');
      expect(list.map((a) => a.name), ['Jane Austen', 'Anon']);
      expect(list.first.bookCount, 6);
      expect(list.first.coverPath, 'Emma.epub');
      expect(list.first.coverSerial, 'STICK');
      expect(list.first.coverVersion, 'v2');
      expect(list.last.hasCover, isFalse);
    });

    test('lists the series', () async {
      answer(200, [
        {'name': 'Little House', 'bookCount': 41},
      ]);

      final list = await BooksService.listSeries();

      expect(requests.single.url.path, '$apiBasePath/books/series');
      expect(list.single.name, 'Little House');
      expect(list.single.bookCount, 41);
    });

    test('a refusal is an ApiException', () async {
      answer(500, {'error': 'boom'});
      await expectLater(
        BooksService.listSeries(),
        throwsA(isA<ApiException>()),
      );
    });
  });
}
