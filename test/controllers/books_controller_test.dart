// cspell:ignore Atuan Earthsea Tenar Tehanu

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/books_controller.dart';
import 'package:quark/models/book.dart';
import 'package:quark/models/book_details.dart';
import 'package:quark/models/book_edit.dart';
import 'package:quark/models/book_filters.dart';
import 'package:quark/models/book_group.dart';
import 'package:quark/models/book_sort.dart';
import 'package:quark/models/book_view.dart';
import 'package:quark/models/reading_state.dart';
import 'package:quark/services/storage_service.dart';
import 'package:quark/services/upload_manager.dart';
import 'package:quark/utils/books_config.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/upload_tree_utils.dart';
import 'package:quark_widgets/quark_widgets.dart'
    show
        BookDrive,
        BookEditValue,
        BookKindFilter,
        BookStatusFilter,
        UploadTarget;
import 'package:shared_preferences/shared_preferences.dart';

Book _book(String path, {String serial = '', String title = ''}) => Book(
  path: path,
  fileName: path.split('/').last,
  deviceSerial: serial,
  title: title,
);

PendingUpload _file(String name) =>
    PendingUpload(relativeDir: '', name: name, build: () async => null);

StorageDevice _drive(String name, {String serial = ''}) => StorageDevice(
  name: name,
  devicePath: '',
  mountPoint: serial.isEmpty ? '/' : '/media/$serial',
  fileSystem: '',
  totalBytes: 0,
  usedBytes: 0,
  availableBytes: 0,
  isInternal: serial.isEmpty,
  isEnabled: true,
  serial: serial,
);

/// The Books page's state (#1678, #4889): the listing in the chosen order,
/// the view, remembering both, and what a failed refresh leaves behind.
void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('lists the books in the order the Quark sends them', () async {
    final asked = <BookSort>[];
    final c = BooksController(
      listBooks: (sort, _) async {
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
      listBooks: (sort, _) async {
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
    final c = BooksController(listBooks: (_, _) async => const []);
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
      listBooks: (sort, _) async {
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
    final c = BooksController(listBooks: (_, _) async => const []);
    addTearDown(c.dispose);
    await c.refresh();

    expect(c.sort, BookSort.recent);
    expect(c.view, BookView.grid);
  });

  test('a slow fetch for an old order does not replace a newer one', () async {
    final slow = Completer<List<Book>>();
    final c = BooksController(
      listBooks: (sort, _) => sort == BookSort.recent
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
      listBooks: (_, _) async => [
        _book('a.pdf'),
        _book('b.pdf', serial: 'GONE'),
      ],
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
        listBooks: (_, _) async {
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
    final c = BooksController(listBooks: (_, _) async => [_book('a.pdf')]);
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
        listBooks: (_, _) async => [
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
        listBooks: (_, _) async => [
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
        listBooks: (_, _) async => [read('a.epub', 3, finished: finished)],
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
        listBooks: (_, _) async => [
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
        listBooks: (_, _) async {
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
  group('search and filters (#4892)', () {
    const wait = Duration(milliseconds: 40);

    test('typing asks once, after the pause', () async {
      final asked = <String>[];
      final c = BooksController(
        searchDebounce: wait,
        listBooks: (_, f) async {
          asked.add(f.query);
          return const [];
        },
      );
      addTearDown(c.dispose);
      await c.refresh();

      c.setQuery('d');
      c.setQuery('du');
      c.setQuery('dun ');
      await Future<void>.delayed(wait ~/ 2);
      expect(asked, ['']);
      await Future<void>.delayed(wait * 2);

      expect(asked, ['', 'dun']);
      expect(c.filters.query, 'dun');

      // The same words again, spaces aside, are not a new search.
      c.setQuery(' dun');
      await Future<void>.delayed(wait * 2);
      expect(asked, hasLength(2));
    });

    test('a newer search wins over an older one still on its way', () async {
      final slow = Completer<List<Book>>();
      final c = BooksController(
        searchDebounce: Duration.zero,
        listBooks: (_, f) => switch (f.query) {
          'old' => slow.future,
          _ => Future.value([_book('${f.query}.epub')]),
        },
      );
      addTearDown(c.dispose);

      c.setQuery('old');
      await Future<void>.delayed(wait);
      c.setQuery('new');
      await Future<void>.delayed(wait);
      slow.complete([_book('old.epub')]);
      await Future<void>.delayed(wait);

      expect(c.items.map((b) => b.id), ['new.epub']);
    });

    test('filters combine with the search and the order', () async {
      final asked = <(BookSort, BookFilters)>[];
      final c = BooksController(
        searchDebounce: const Duration(hours: 1),
        listBooks: (sort, f) async {
          asked.add((sort, f));
          return const [];
        },
      );
      addTearDown(c.dispose);
      await c.setSort(BookSort.author);

      // A chip takes the search still waiting with it.
      c.setQuery('herbert');
      await c.setStatus(BookStatusFilter.reading);
      await c.setKind(BookKindFilter.epub);

      final (sort, f) = asked.last;
      expect(sort, BookSort.author);
      expect(f.query, 'herbert');
      expect(f.status, BookStatusFilter.reading);
      expect(f.kind, BookKindFilter.epub);

      await c.setSort(BookSort.title);
      expect(asked.last.$1, BookSort.title);
      expect(asked.last.$2.query, 'herbert');
      expect(asked.last.$2.status, BookStatusFilter.reading);
    });

    test('the drive narrows the listing without asking again', () async {
      var fetches = 0;
      final c = BooksController(
        listBooks: (_, _) async {
          fetches++;
          return [_book('a.pdf'), _book('b.pdf', serial: 'STICK')];
        },
        listDrives: () async => const [],
      );
      addTearDown(c.dispose);
      await c.refresh();
      expect(c.drives, const [
        BookDrive(id: 'internal', name: BooksController.builtInName),
        BookDrive(id: 'STICK', name: BooksController.unnamedDriveName),
      ]);

      c.setDrive('STICK');
      expect(c.items.map((b) => b.id), ['STICK_b.pdf']);
      c.setDrive('internal');
      expect(c.items.map((b) => b.id), ['a.pdf']);
      expect(fetches, 1);
    });

    test('a narrowed listing keeps the drive choice', () async {
      final c = BooksController(
        listBooks: (_, f) async => [
          _book('a.pdf'),
          if (f.kind == BookKindFilter.all) _book('b.epub', serial: 'STICK'),
        ],
        listDrives: () async => const [],
      );
      addTearDown(c.dispose);
      await c.refresh();

      await c.setKind(BookKindFilter.pdf);
      expect(c.items, hasLength(1));
      expect(c.drives, hasLength(2));
    });

    test('the shelf hides while a filter is on', () async {
      final c = BooksController(
        listBooks: (_, _) async => [
          Book(
            path: 'a.epub',
            fileName: 'a.epub',
            progress: 0.5,
            lastRead: DateTime.utc(2026, 12, 1),
          ),
        ],
      );
      addTearDown(c.dispose);
      await c.refresh();
      expect(c.shelf, hasLength(1));

      await c.setStatus(BookStatusFilter.reading);
      expect(c.shelf, isEmpty);
      expect(c.items, hasLength(1));

      await c.clearFilters();
      expect(c.shelf, hasLength(1));
    });

    test('clearing drops a search still waiting', () async {
      final asked = <BookFilters>[];
      final c = BooksController(
        searchDebounce: wait,
        listBooks: (_, f) async {
          asked.add(f);
          return const [];
        },
      );
      addTearDown(c.dispose);
      await c.setStatus(BookStatusFilter.finished);

      c.setQuery('dune');
      await c.clearFilters();
      await Future<void>.delayed(wait * 2);

      expect(c.filters.isActive, isFalse);
      expect(asked.last.isActive, isFalse);
    });
  });

  group('About this book (#4896)', () {
    const tombs = Book(
      path: 'Books/Earthsea/tombs.epub',
      fileName: 'tombs.epub',
      title: 'The Tombs of Atuan',
      authors: ['Ursula K. Le Guin'],
      series: 'Earthsea',
      seriesIndex: 2,
      size: 2048,
      progress: 0.5,
    );

    test('shows the listing at once and the details once they come', () async {
      final answer = Completer<BookDetails?>();
      final c = BooksController(
        listBooks: (_, _) async => [tombs],
        getDetails: (_) => answer.future,
      );
      addTearDown(c.dispose);
      await c.refresh();

      final opened = c.openAbout(c.items.single);
      expect(c.aboutLoading, isTrue);
      var item = c.aboutItem!;
      expect(item.title, 'The Tombs of Atuan');
      expect(item.seriesLabel, 'Earthsea, book 2');
      expect(item.size, 2048);
      expect(item.drive, BooksController.builtInName);
      expect(item.folder, 'Books/Earthsea');
      expect(item.description, isEmpty);

      answer.complete(
        BookDetails(
          language: 'EN',
          publisher: 'Atheneum',
          description: 'Tenar.',
          startedAt: DateTime.utc(2026, 12, 1),
        ),
      );
      await opened;
      expect(c.aboutLoading, isFalse);
      item = c.aboutItem!;
      expect(item.language, 'English');
      expect(item.publisher, 'Atheneum');
      expect(item.description, 'Tenar.');
      expect(item.startedAt, DateTime.utc(2026, 12, 1));

      expect(c.descriptionExpanded, isFalse);
      c.toggleDescription();
      expect(c.descriptionExpanded, isTrue);

      c.closeAbout();
      expect(c.aboutItem, isNull);
    });

    test('details that land after closing are dropped', () async {
      final answer = Completer<BookDetails?>();
      final c = BooksController(
        listBooks: (_, _) async => [tombs],
        getDetails: (_) => answer.future,
      );
      addTearDown(c.dispose);
      await c.refresh();

      final opened = c.openAbout(c.items.single);
      c.closeAbout();
      answer.complete(const BookDetails(publisher: 'Late'));
      await opened;
      expect(c.about, isNull);
      expect(c.aboutLoading, isFalse);
    });

    test('a failed fetch keeps what the listing holds', () async {
      final c = BooksController(
        listBooks: (_, _) async => [tombs],
        getDetails: (_) async => throw Exception('down'),
      );
      addTearDown(c.dispose);
      await c.refresh();

      await c.openAbout(c.items.single);
      expect(c.aboutError, isNotNull);
      expect(c.aboutItem!.title, 'The Tombs of Atuan');
    });

    test(
      'a corrected title shows though the search misses it (#5228)',
      () async {
        const value = BookEditValue(title: 'Tehanu', authors: ['Le Guin']);
        var saved = false;
        final c = BooksController(
          listBooks: (_, _) async => saved ? const [] : [tombs],
          getDetails: (_) async => const BookDetails(canEdit: true),
          saveEdit: (_, value) async {
            saved = true;
            return BookEdit(current: value, own: const BookEditValue());
          },
          listAuthors: () async => [
            if (saved) const BookGroup(name: 'Le Guin', bookCount: 1),
          ],
          listSeries: () async => const [],
        );
        addTearDown(c.dispose);
        await c.refresh();
        expect(c.canEditAbout, isFalse);
        await c.openAbout(c.items.single);
        expect(c.canEditAbout, isTrue);

        await c.saveAboutEdit(c.about!, value);
        expect(c.items, isEmpty);
        expect(c.aboutItem!.title, 'Tehanu');
        expect(c.aboutItem!.authors, ['Le Guin']);
        expect(c.authorNames, ['Le Guin']);
      },
    );

    test('marking the book from About shows the change', () async {
      var isFinished = false;
      var fetched = 0;
      final c = BooksController(
        listBooks: (_, _) async => [
          Book(
            path: tombs.path,
            fileName: tombs.fileName,
            title: tombs.title,
            finished: isFinished,
          ),
        ],
        setFinished: (_, {required finished}) async => isFinished = finished,
        getDetails: (_) async {
          fetched++;
          return BookDetails(
            finishedAt: isFinished ? DateTime.utc(2026, 12, 2) : null,
          );
        },
      );
      addTearDown(c.dispose);
      await c.refresh();
      await c.openAbout(c.items.single);

      await c.markFinished(c.aboutBook!);
      expect(c.aboutItem!.finished, isTrue);
      expect(c.aboutItem!.finishedAt, DateTime.utc(2026, 12, 2));
      expect(fetched, 2);
    });
  });

  test('selecting picks books, and the picked ones are the books', () async {
    final c = BooksController(
      listBooks: (_, _) async => [_book('a.epub'), _book('b.epub')],
    );
    addTearDown(c.dispose);
    await c.refresh();
    expect(c.selecting, isFalse);
    expect(c.selectedIds, isNull);

    c.startSelecting(c.items.last);
    expect(c.selecting, isTrue);
    expect(c.selectedIds, {'b.epub'});

    c.toggleSelected(c.items.first);
    expect(c.selectedBooks.map((b) => b.path), ['a.epub', 'b.epub']);
    c.toggleSelected(c.items.last);
    expect(c.selectedIds, {'a.epub'});

    c.deselectAll();
    expect(c.selectedIds, isEmpty);
    expect(c.selecting, isTrue);
    c.selectAll();
    expect(c.selectedIds, {'a.epub', 'b.epub'});

    c.stopSelecting();
    expect(c.selectedIds, isNull);
    // Toggling outside selecting starts nothing.
    c.toggleSelected(c.items.first);
    expect(c.selecting, isFalse);
  });

  /// Add books (#4900), with a fake folder, queue and drives.
  group('add books', () {
    late List<(String, String, String?)> folders;
    late List<({List<String> names, String path, String? serial})> sent;
    late StreamController<UploadBatchResult> results;
    late List<StorageDevice> drives;
    late Object? folderFailure;

    setUp(() {
      folders = [];
      sent = [];
      drives = [_drive('Quark')];
      folderFailure = null;
      results = StreamController<UploadBatchResult>.broadcast();
      addTearDown(results.close);
    });

    BooksController controller({bool isAdmin = true, String? username}) {
      final c = BooksController(
        listBooks: (_, _) async => const [],
        listUploadDrives: () async => drives,
        isAdmin: () => isAdmin,
        currentUsername: () => username,
        createFolder: (path, name, {serial}) async {
          final f = folderFailure;
          if (f != null) throw f;
          folders.add((path, name, serial));
        },
        enqueueUploads:
            ({required uploads, required uploadPath, serial, note}) =>
                sent.add((
                  names: [for (final u in uploads) u.name],
                  path: uploadPath,
                  serial: serial,
                )),
        uploadResults: results.stream,
      );
      addTearDown(c.dispose);
      return c;
    }

    Future<UploadTarget?> noChoice(
      List<UploadTarget> targets,
      UploadTarget initial,
      String? notice,
    ) async => fail('one drive needs no choice');

    test('makes the Books folder once and sends every book to it', () async {
      final c = controller();
      final outcome = await c.addBooks([
        _file('Dune.epub'),
        _file('Manual.PDF'),
        _file('Tombs of Atuan.epub'),
      ], chooseDrive: noChoice);

      expect(outcome, (added: 3, refused: 0));
      expect(folders, [('', BooksConfig.folderName, null)]);
      expect(sent, hasLength(1));
      expect(sent.single.names, [
        'Dune.epub',
        'Manual.PDF',
        'Tombs of Atuan.epub',
      ]);
      expect(sent.single.path, '/Books');
      expect(sent.single.serial, isNull);
    });

    // #5130: only an admin may write the top of a drive.
    test('an account that is not an admin adds into its home', () async {
      final c = controller(isAdmin: false, username: 'ada');
      final outcome = await c.addBooks([
        _file('Dune.epub'),
      ], chooseDrive: noChoice);

      expect(outcome, (added: 1, refused: 0));
      expect(folders, [('/users/ada', 'Books', null)]);
      expect(sent.single.path, '/users/ada/Books');
      expect(sent.single.serial, isNull);
    });

    test('a home is only on built-in storage, so a member is not asked '
        'which drive', () async {
      drives = [_drive('Quark'), _drive('Stick', serial: 'S1')];
      final c = controller(isAdmin: false, username: 'ada');
      await c.addBooks([_file('Dune.epub')], chooseDrive: noChoice);

      expect(folders, [('/users/ada', 'Books', null)]);
      expect(sent.single.serial, isNull);
    });

    test('turns away a file that is not a book', () async {
      final c = controller();
      final outcome = await c.addBooks([
        _file('Dune.epub'),
        _file('Issue1.cbz'),
        _file('Issue2.cbr'),
        _file('Issue3.cb7'),
        _file('Issue4.cbt'),
        _file('Audio.m4b'),
        _file('holiday.jpg'),
        _file('notes'),
      ], chooseDrive: noChoice);

      expect(outcome, (added: 6, refused: 2));
      expect(sent.single.names, [
        'Dune.epub',
        'Issue1.cbz',
        'Issue2.cbr',
        'Issue3.cb7',
        'Issue4.cbt',
        'Audio.m4b',
      ]);
      expect(
        Errors.notBooks(2),
        "2 files aren't books, so they weren't added. Books are EPUB, PDF, "
        'MOBI, AZW3, AZW, CBZ, CBR, CB7, CBT, or M4B files.',
      );
    });

    test('nothing but other files sends nothing and makes no folder', () async {
      final c = controller();
      final outcome = await c.addBooks([
        _file('holiday.jpg'),
      ], chooseDrive: noChoice);

      expect(outcome, (added: 0, refused: 1));
      expect(folders, isEmpty);
      expect(sent, isEmpty);
    });

    test('asks which drive when there are two, starting on built-in', () async {
      drives = [
        _drive('Holiday stick', serial: 'LAB-USB-STICK'),
        _drive('Quark'),
      ];
      final c = controller();
      UploadTarget? offered;
      final outcome = await c.addBooks(
        [_file('Dune.epub')],
        chooseDrive: (targets, initial, _) async {
          offered = initial;
          return targets.firstWhere((t) => t.serial == 'LAB-USB-STICK');
        },
      );

      expect(offered!.serial, '');
      expect(outcome, (added: 1, refused: 0));
      expect(folders, [('', 'Books', 'LAB-USB-STICK')]);
      expect(sent.single.serial, 'LAB-USB-STICK');
    });

    test('closing the drive sheet sends nothing', () async {
      drives = [_drive('Quark'), _drive('Stick', serial: 'S1')];
      final c = controller();
      final outcome = await c.addBooks([
        _file('Dune.epub'),
      ], chooseDrive: (_, _, _) async => null);

      expect(outcome, isNull);
      expect(folders, isEmpty);
      expect(sent, isEmpty);
    });

    test('a folder the Quark will not make stops the books', () async {
      folderFailure = const ApiException(500, 'Failed to create folder');
      final c = controller();

      await expectLater(
        c.addBooks([_file('Dune.epub')], chooseDrive: noChoice),
        throwsA(isA<ApiException>()),
      );
      expect(sent, isEmpty);
    });

    test('says how the books went once the queue drains', () async {
      final c = controller();
      final reports = <String>[];
      c.addReports.listen(reports.add);

      // A run the Books page did not start says nothing here.
      results.add(const UploadBatchResult(total: 1, completed: 1, failed: 0));
      await Future<void>.delayed(Duration.zero);
      expect(reports, isEmpty);

      await c.addBooks([
        _file('Dune.epub'),
        _file('Manual.pdf'),
      ], chooseDrive: noChoice);
      results.add(const UploadBatchResult(total: 2, completed: 2, failed: 0));
      await Future<void>.delayed(Duration.zero);
      expect(reports, ['Added 2 books.']);
    });

    test('a failed upload reports through Errors', () async {
      final c = controller();
      final reports = <String>[];
      c.addReports.listen(reports.add);

      await c.addBooks([
        _file('Dune.epub'),
        _file('Manual.pdf'),
      ], chooseDrive: noChoice);
      results.add(
        UploadBatchResult(
          total: 2,
          completed: 2,
          failed: 1,
          firstError: Errors.fileNameTaken,
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(reports, [
        Errors.booksNotAdded(failed: 1, total: 2, reason: Errors.fileNameTaken),
      ]);
      expect(
        reports.single,
        "Couldn't add 1 of 2 books. There's already a file with that name "
        'here.',
      );
    });
  });

  // #4893: the Authors and Series tabs, and the next book in a series.
  group('authors and series', () {
    test('lists both, and the books that name no author last', () async {
      final c = BooksController(
        listBooks: (_, _) async => [
          const Book(
            path: 'a.epub',
            fileName: 'a.epub',
            authors: ['Jane Austen'],
          ),
          const Book(path: 'anon.epub', fileName: 'anon.epub', hasCover: true),
          const Book(path: 'anon2.pdf', fileName: 'anon2.pdf'),
        ],
        listAuthors: () async => const [
          BookGroup(name: 'Jane Austen', bookCount: 1, coverPath: 'a.epub'),
        ],
        listSeries: () async => const [
          BookGroup(name: 'Little House', bookCount: 41),
        ],
      );
      addTearDown(c.dispose);
      expect(c.groupsLoaded, isFalse);

      await c.refresh();
      await c.refreshGroups();

      expect(c.groupsLoaded, isTrue);
      expect(c.authors.map((a) => a.name), ['Jane Austen', 'Unknown author']);
      expect(c.authors.map((a) => a.id), [
        'jane austen',
        BooksController.unknownAuthorId,
      ]);
      expect(c.authors.last.bookCount, 2);
      expect(c.authors.last.hasCover, isTrue);
      expect(c.series.single.name, 'Little House');
      expect(c.series.single.countLabel, '41 books');

      expect(
        c.groupFor(BookGroupKind.author, c.authors.first)?.coverPath,
        'a.epub',
      );
      final unknown = c.groupFor(BookGroupKind.author, c.authors.last)!;
      expect(unknown.name, isEmpty);
      expect(unknown.coverPath, 'anon.epub');
      expect(
        c.groupFor(BookGroupKind.series, c.series.single)?.name,
        'Little House',
      );
      // An author's item is not a series.
      expect(c.groupFor(BookGroupKind.series, c.authors.first), isNull);
    });

    test(
      'a search keeps "Unknown author" as the whole library had it',
      () async {
        var query = '';
        final c = BooksController(
          searchDebounce: Duration.zero,
          listBooks: (_, filters) async {
            query = filters.query;
            return [
              if (query.isEmpty)
                const Book(path: 'anon.epub', fileName: 'anon.epub'),
            ];
          },
          listAuthors: () async => const [],
          listSeries: () async => const [],
        );
        addTearDown(c.dispose);
        await c.refresh();
        await c.refreshGroups();
        expect(c.authors.single.name, 'Unknown author');

        await c.setStatus(BookStatusFilter.finished);
        expect(c.authors.single.name, 'Unknown author');
      },
    );

    test('a failure keeps the lists and is reported', () async {
      var fail = false;
      final c = BooksController(
        listBooks: (_, _) async => const [],
        listAuthors: () async {
          if (fail) throw StateError('down');
          return const [BookGroup(name: 'Jane Austen', bookCount: 1)];
        },
        listSeries: () async => const [],
      );
      addTearDown(c.dispose);
      await c.refreshGroups();
      fail = true;
      await c.refreshGroups();

      expect(c.groupsError, isA<StateError>());
      expect(c.authors.single.name, 'Jane Austen');

      fail = false;
      await c.refreshGroups();
      expect(c.groupsError, isNull);
    });
  });

  group('next in the series', () {
    Book entry(String path, double index, {String series = 'Earthsea'}) =>
        Book(path: path, fileName: path, series: series, seriesIndex: index);

    test('is the next number up', () {
      final one = entry('1.epub', 1);
      expect(
        BooksController.nextInSeries(one, [
          entry('3.epub', 3),
          one,
          entry('2.epub', 2),
        ])?.path,
        '2.epub',
      );
    });

    test('skips a number the library lacks', () {
      final two = entry('2.epub', 2);
      expect(
        BooksController.nextInSeries(two, [
          entry('1.epub', 1),
          two,
          entry('5.epub', 5),
          entry('4.epub', 4),
        ])?.path,
        '4.epub',
      );
    });

    test('matches the series without case, and no other series', () {
      final one = entry('1.epub', 1);
      expect(
        BooksController.nextInSeries(one, [
          one,
          entry('other.epub', 2, series: 'Little House'),
          entry('2.epub', 2, series: 'EARTHSEA'),
        ])?.path,
        '2.epub',
      );
    });

    test('is none after the last, or without a series or number', () {
      final last = entry('3.epub', 3);
      expect(
        BooksController.nextInSeries(last, [entry('1.epub', 1), last]),
        isNull,
      );
      expect(
        BooksController.nextInSeries(entry('x.epub', 0), [entry('1.epub', 1)]),
        isNull,
      );
      expect(
        BooksController.nextInSeries(entry('y.epub', 1, series: ''), [
          entry('2.epub', 2, series: ''),
        ]),
        isNull,
      );
    });
  });

  test(
    'in-progress plain-text files from recent reading appear on the shelf only',
    () async {
      final earlier = DateTime.utc(2026, 4, 1, 10);
      final later = DateTime.utc(2026, 4, 2, 10);
      final c = BooksController(
        listBooks: (_, _) async => [
          Book(
            path: 'books/dune.epub',
            fileName: 'dune.epub',
            title: 'Dune',
            format: 'epub',
            progress: 0.4,
            lastRead: earlier,
          ),
        ],
        listRecent: () async => [
          RecentReading(
            relPath: 'novels/lighthouse.txt',
            name: 'lighthouse.txt',
            progress: 0.25,
            updatedAt: later,
          ),
          // Already in the library: should not be duplicated on the shelf.
          RecentReading(
            relPath: 'books/dune.epub',
            name: 'dune.epub',
            progress: 0.4,
            updatedAt: earlier,
          ),
        ],
      );
      addTearDown(c.dispose);
      await c.refresh();

      // Only the EPUB is in the library listing.
      expect(c.books.map((b) => b.path), ['books/dune.epub']);
      // Both appear on the Continue reading shelf, most recent first.
      expect(c.shelf.map((b) => b.id), [
        'novels/lighthouse.txt',
        'books/dune.epub',
      ]);
      expect(c.shelf.first.title, 'lighthouse');
      final resolved = c.bookFor(c.shelf.first);
      expect(resolved, isNotNull);
      expect(resolved!.isText, isTrue);
    },
  );

  group('audiobooks and Continue listening (#4932)', () {
    test('separates started audiobooks into listeningShelf', () async {
      final c = BooksController(
        listBooks: (_, _) async => [
          Book(
            path: 'Books/Dune.epub',
            fileName: 'Dune.epub',
            title: 'Dune',
            format: 'epub',
            progress: 0.3,
            lastRead: DateTime.utc(2026, 12, 2),
          ),
          Book(
            path: 'Audiobooks/Hobbit',
            fileName: 'Hobbit',
            title: 'The Hobbit',
            format: 'audiobook',
            type: 'folder',
            progress: 0.4,
            lastRead: DateTime.utc(2026, 12, 5),
          ),
          Book(
            path: 'Audiobooks/Finished.m4b',
            fileName: 'Finished.m4b',
            title: 'Finished',
            format: 'audiobook',
            progress: 1,
            finished: true,
            lastRead: DateTime.utc(2026, 12, 6),
          ),
        ],
        listDrives: () async => const [],
      );
      addTearDown(c.dispose);

      await c.refresh();

      expect(c.shelf.map((b) => b.id), ['Books/Dune.epub']);
      expect(c.listeningShelf.map((b) => b.id), ['Audiobooks/Hobbit']);
      expect(c.listeningShelf.single.isAudiobook, isTrue);
      expect(c.listeningShelf.single.progressLabel, '40% listened');

      await c.setKind(BookKindFilter.audiobook);
      expect(c.shelf, isEmpty);
      expect(c.listeningShelf, isEmpty);
    });
  });
}
