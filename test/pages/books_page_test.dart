// cspell:ignore Atuan Earthsea Tenar Tehanu

import 'dart:async';
import 'dart:typed_data';

import 'package:quark/widgets/books/book_cover_image.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:quark/controllers/book_collections_controller.dart';
import 'package:quark/controllers/book_notes_controller.dart';
import 'package:quark/controllers/books_controller.dart';
import 'package:quark/controllers/reading_insights_controller.dart';
import 'package:quark/models/book.dart';
import 'package:quark/models/book_details.dart';
import 'package:quark/models/book_collection.dart';
import 'package:quark/models/book_edit.dart';
import 'package:quark/models/book_filters.dart';
import 'package:quark/models/book_group.dart';
import 'package:quark/models/book_sort.dart';
import 'package:quark/models/marked_book.dart';
import 'package:quark/models/reading_goals.dart';
import 'package:quark/models/reading_state.dart';
import 'package:quark/models/reading_stats.dart';
import 'package:quark/pages/books_page.dart';
import 'package:quark/router.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/services/storage_service.dart';
import 'package:quark/services/upload_manager.dart';
import 'package:quark/utils/books_config.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/upload_tree_utils.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/tap_target_guidelines.dart' as tap;
import '../support/text_scale.dart';

Book _node(
  String path, {
  String serial = '',
  String title = '',
  String author = '',
  String format = '',
  String type = '',
  double progress = 0,
  bool finished = false,
  DateTime? lastRead,
}) => Book(
  path: path,
  fileName: path.split('/').last,
  deviceSerial: serial,
  title: title,
  authors: [if (author.isNotEmpty) author],
  format: format,
  type: type,
  progress: progress,
  finished: finished,
  lastRead: lastRead,
);

/// The Books page (#1678, #4889): every PDF and EPUB the Quark found as a grid
/// of covers or a list, its order, its empty and error states, and opening
/// one in the file viewer.
void main() {
  late List<Book> listing;
  late List<RecentReading> recent;
  late Object? failure;
  late List<BookSort> asked;
  late List<(String, bool)> marked;
  late List<BookFilters> searched;
  late BookDetails? details;
  // What the book on the fake Quark says about itself, and every save.
  late BookEditValue ownDetails;
  late List<BookEditValue> savedDetails;
  late Object? editFailure;
  late Object? coverFailure;
  late Uint8List? pickedCover;
  late List<Uint8List> savedCovers;
  // The reader's collections on the fake Quark: names, and each one's books.
  late Map<int, String> collectionNames;
  // The Quark's authors and series lists (#4893).
  late List<BookGroup> authors;
  late List<BookGroup> series;
  late Map<int, List<Book>> collectionBooks;
  // Add books (#4900): what the picker hands back, the folders made, the
  // files sent as `folder/name`, and the queue's reports.
  late List<String> picked;
  late List<String> folders;
  late List<String> sent;
  late StreamController<UploadBatchResult> uploadResults;
  // The reader's insights on the fake Quark.
  late ReadingStats insightsStats;
  late bool keepReadingHistory;
  late ReadingGoals readingGoals;
  late Object? insightsFailure;
  late Object? goalsSaveFailure;
  late int clearHistoryCalls;
  late List<bool> savedKeepHistory;
  late List<ReadingGoals> savedReadingGoals;
  // The books the reader has marked on the fake Quark (#5454).
  late List<MarkedBook> markedBooks;
  late Object? notesFailure;

  setUp(() {
    markedBooks = [];
    notesFailure = null;
    picked = [];
    folders = [];
    sent = [];
    uploadResults = StreamController<UploadBatchResult>.broadcast();
    addTearDown(uploadResults.close);
    authors = [];
    series = [];
    collectionNames = {};
    collectionBooks = {};
    insightsStats = const ReadingStats();
    keepReadingHistory = true;
    readingGoals = const ReadingGoals();
    insightsFailure = null;
    goalsSaveFailure = null;
    clearHistoryCalls = 0;
    savedKeepHistory = [];
    savedReadingGoals = [];
    SharedPreferences.setMockInitialValues({});
    AppSettings.instance.refreshInterval.value = 15;
    listing = [];
    recent = [];
    failure = null;
    asked = [];
    marked = [];
    searched = [];
    details = null;
    ownDetails = const BookEditValue();
    savedDetails = [];
    editFailure = null;
    coverFailure = null;
    pickedCover = null;
    savedCovers = [];
  });

  BookCollection collectionAnswer(int id) => BookCollection(
    id: id,
    name: collectionNames[id]!,
    bookCount: collectionBooks[id]!.length,
  );

  Future<GoRouter> visit(
    WidgetTester tester, {
    Stream<FileEvent>? events,
    String initialLocation = AppRoutes.books,
  }) async {
    final collections = BookCollectionsController(
      listCollections: () async => [
        for (final id in collectionNames.keys) collectionAnswer(id),
      ],
      createCollection: (name) async {
        final id = collectionNames.length + 1;
        collectionNames[id] = name;
        collectionBooks[id] = [];
        return collectionAnswer(id);
      },
      listCollectionBooks: (id) async => collectionBooks[id]!,
      addToCollection: (id, books) async {
        collectionBooks[id]!.addAll(books);
        return collectionAnswer(id);
      },
      removeFromCollection: (id, books) async {
        final keys = {for (final b in books) b.key};
        collectionBooks[id]!.removeWhere((b) => keys.contains(b.key));
        return collectionAnswer(id);
      },
    );
    addTearDown(collections.dispose);
    final notes = BookNotesController(
      listMarkedBooks: () async {
        final err = notesFailure;
        if (err != null) throw err;
        return markedBooks;
      },
    );
    addTearDown(notes.dispose);
    final insights = ReadingInsightsController(
      now: () => DateTime(2026, 12, 16, 12),
      loadStats: ({required from, required to}) async {
        final err = insightsFailure;
        if (err != null) throw err;
        return insightsStats;
      },
      loadKeepHistory: () async => keepReadingHistory,
      saveKeepHistory: (enabled) async {
        savedKeepHistory.add(enabled);
        keepReadingHistory = enabled;
      },
      loadGoals: () async => readingGoals,
      saveGoals: (goals) async {
        final err = goalsSaveFailure;
        if (err != null) throw err;
        savedReadingGoals.add(goals);
        readingGoals = goals;
        return goals;
      },
      clearHistory: () async {
        clearHistoryCalls++;
        insightsStats = ReadingStats(
          from: insightsStats.from,
          to: insightsStats.to,
          finishedBooks: insightsStats.finishedBooks,
        );
      },
    );
    addTearDown(insights.dispose);
    final controller = BooksController(
      listBooks: (sort, filters) async {
        asked.add(sort);
        searched.add(filters);
        final f = failure;
        if (f != null) throw f;
        // The Quark's search and filters, as far as these tests need them.
        final q = filters.query.toLowerCase();
        return [
          for (final b in listing)
            if (b.displayTitle.toLowerCase().contains(q) &&
                switch (filters.status) {
                  BookStatusFilter.all => true,
                  BookStatusFilter.unread => b.lastRead == null,
                  BookStatusFilter.reading => b.inProgress,
                  BookStatusFilter.finished => b.finished,
                })
              b,
        ];
      },
      listRecent: () async => recent,
      setFinished: (book, {required finished}) async {
        marked.add((book.path, finished));
        listing = [
          for (final b in listing)
            b.path == book.path
                ? _node(
                    b.path,
                    title: b.title,
                    finished: finished,
                    progress: finished ? 1 : 0,
                    lastRead: finished ? b.lastRead : null,
                  )
                : b,
        ];
      },
      getDetails: (_) async => details,
      getEdit: (book) async => BookEdit(
        current: BookEditValue(
          title: book.title,
          authors: book.authors,
          series: book.series,
          seriesNumber: book.seriesIndex,
        ),
        own: ownDetails,
        hasCover: book.hasCover,
        coverVersion: book.coverVersion,
      ),
      saveEdit: (book, value) async {
        final f = editFailure;
        if (f != null) throw f;
        savedDetails.add(value);
        listing = [
          for (final b in listing)
            b.key == book.key
                ? b.withEdit(BookEdit(current: value, own: ownDetails))
                : b,
        ];
        return BookEdit(current: value, own: ownDetails);
      },
      dropEdit: (book) async {
        listing = [
          for (final b in listing)
            b.key == book.key
                ? b.withEdit(BookEdit(current: ownDetails, own: ownDetails))
                : b,
        ];
        return BookEdit(current: ownDetails, own: ownDetails);
      },
      pickCover: () async => pickedCover,
      saveCover: (book, picture) async {
        final f = coverFailure;
        if (f != null) throw f;
        savedCovers.add(picture);
        final edit = BookEdit(
          current: BookEditValue(title: book.title, authors: book.authors),
          own: ownDetails,
          hasCover: true,
          coverVersion: 'v${savedCovers.length}',
        );
        listing = [
          for (final b in listing) b.key == book.key ? b.withEdit(edit) : b,
        ];
        return edit;
      },
      dropCover: (book) async {
        final edit = BookEdit(
          current: BookEditValue(title: book.title, authors: book.authors),
          own: ownDetails,
        );
        listing = [
          for (final b in listing) b.key == book.key ? b.withEdit(edit) : b,
        ];
        return edit;
      },
      pickBooks: () async => [
        for (final name in picked)
          PendingUpload(relativeDir: '', name: name, build: () async => null),
      ],
      createFolder: (path, name, {serial}) async => folders.add(name),
      enqueueUploads: ({required uploads, required uploadPath, serial, note}) =>
          sent.addAll([for (final u in uploads) '$uploadPath/${u.name}']),
      uploadResults: uploadResults.stream,
      listUploadDrives: () async => const [
        StorageDevice(
          name: 'Quark',
          devicePath: '',
          mountPoint: '/',
          fileSystem: '',
          totalBytes: 0,
          usedBytes: 0,
          availableBytes: 0,
          isInternal: true,
          isEnabled: true,
        ),
      ],
      listAuthors: () async => authors,
      listSeries: () async => series,
      listDrives: () async => const [
        StorageDevice(
          name: 'Quark',
          devicePath: '',
          mountPoint: '/',
          fileSystem: '',
          totalBytes: 0,
          usedBytes: 0,
          availableBytes: 0,
          isInternal: true,
          isEnabled: true,
        ),
        StorageDevice(
          name: 'Holiday stick',
          devicePath: '',
          mountPoint: '/media/stick',
          fileSystem: '',
          totalBytes: 0,
          usedBytes: 0,
          availableBytes: 0,
          isInternal: false,
          isEnabled: true,
          serial: 'LAB-USB-STICK',
        ),
      ],
    );
    addTearDown(controller.dispose);
    final router = GoRouter(
      initialLocation: initialLocation,
      routes: [
        ...tabbedRoutes(
          path: AppRoutes.books,
          tabs: BooksTab.values,
          builder: (tab, onTabSelected) => BooksPage(
            tab: tab,
            onTabSelected: onTabSelected,
            controller: controller,
            collections: collections,
            notes: notes,
            insights: insights,
            events: events,
          ),
        ),
        GoRoute(
          path: '${AppRoutes.booksTab(BooksTab.collections)}/:id',
          builder: (_, state) =>
              Text('collection ${state.pathParameters['id']}'),
        ),
        GoRoute(
          path: '${AppRoutes.booksTab(BooksTab.authors)}/:name',
          builder: (_, state) => Text('author ${state.pathParameters['name']}'),
        ),
        GoRoute(
          path: '${AppRoutes.booksTab(BooksTab.series)}/:name',
          builder: (_, state) => Text('series ${state.pathParameters['name']}'),
        ),
        GoRoute(
          path: '${AppRoutes.viewFile}/:path(.*)',
          builder: (_, state) => Text(
            'viewer ${state.pathParameters['path']}'
            '${state.uri.queryParameters.containsKey(AppRoutes.notebookParam) ? ' at its notebook' : ''}',
          ),
        ),
        GoRoute(
          path: '${AppRoutes.bookReader}/:path(.*)',
          builder: (_, state) => Text(
            'reader ${state.pathParameters['path']}'
            '${state.uri.queryParameters.containsKey(AppRoutes.notebookParam) ? ' at its notebook' : ''}',
          ),
        ),
        GoRoute(
          path: '${AppRoutes.audiobook}/:path(.*)',
          builder: (_, state) =>
              Text('audiobook ${state.pathParameters['path']}'),
        ),
        GoRoute(
          path: '${AppRoutes.files}/:path(.*)',
          builder: (_, state) => Text('files ${state.pathParameters['path']}'),
        ),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(
      MaterialApp.router(
        theme: QuarkTheme.light(themeColor: QuarkThemeColor.classic),
        routerConfig: router,
      ),
    );
    await tester.pumpAndSettle();
    return router;
  }

  for (final (name, size) in [
    ('narrow', tap.narrowViewport),
    ('wide', tap.wideViewport),
  ]) {
    testWidgets('a Quark with no books says so ($name)', (tester) async {
      tap.setViewport(tester, size);
      await visit(tester);
      expect(find.text('No books yet'), findsOneWidget);
      expect(find.byType(QuarkLoader), findsNothing);
      expect(tester.takeException(), isNull);
      await tap.expectTapTargetGuidelines(tester);
    });

    testWidgets('the empty library adds books from its button ($name)', (
      tester,
    ) async {
      tap.setViewport(tester, size);
      picked = ['Dune.epub'];
      await visit(tester);
      expect(
        find.text(
          'Add PDF, EPUB and M4B books from this device. Books you put in Files '
          'show up here too.',
        ),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const ValueKey('books_add_empty')));
      await tester.pumpAndSettle();
      expect(folders, ['Books']);
      expect(sent, ['/Books/Dune.epub']);
      expect(
        find.text('Adding 1 book. It shows up here when it is ready.'),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('Add books sits in the bar, or floats on a phone ($name)', (
      tester,
    ) async {
      tap.setViewport(tester, size);
      listing = [_node('Manual.pdf')];
      picked = ['Dune.epub', 'Manual.pdf', 'holiday.jpg'];
      await visit(tester);
      final add = find.byKey(const ValueKey('books_add'));
      expect(add, findsOneWidget);
      expect(
        tester.widget(add),
        size == tap.narrowViewport
            ? isA<QuarkCreateFab>()
            : isA<QuarkBarChip>(),
      );
      await tap.expectTapTargetGuidelines(tester);

      await tester.tap(add);
      await tester.pumpAndSettle();
      expect(sent, ['/Books/Dune.epub', '/Books/Manual.pdf']);
      expect(
        find.text(
          'Adding 2 books. They show up here as they are ready. '
          '${Errors.notBooks(1)}',
        ),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('shows a grid of covers and opens one in the viewer ($name)', (
      tester,
    ) async {
      tap.setViewport(tester, size);
      listing = [
        _node(
          'library/sci fi/Dune.epub',
          title: 'Dune',
          author: 'Frank Herbert',
          progress: 0.3,
        ),
        _node('Manual.pdf'),
      ];
      final router = await visit(tester);
      expect(find.byType(QuarkBookGrid), findsOneWidget);
      expect(find.byType(QuarkBookCover), findsNWidgets(2));
      // The title and author show on the drawn cover and under it.
      expect(find.text('Dune'), findsNWidgets(2));
      expect(find.text('Frank Herbert'), findsNWidgets(2));
      expect(find.byKey(const ValueKey('book_cover_progress')), findsOneWidget);
      expect(find.byKey(const ValueKey('book_cover_pdf')), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tap.expectTapTargetGuidelines(tester);

      await tester.tap(
        find.byKey(const ValueKey('book_tile_library/sci fi/Dune.epub')),
      );
      await tester.pumpAndSettle();
      // The viewer's URL says it was opened from Books, so closing it comes
      // back here rather than to the book's folder.
      expect(
        router.routerDelegate.currentConfiguration.uri.toString(),
        '/view/library/sci%20fi/Dune.epub?from=/books',
      );
      expect(find.text('viewer library/sci fi/Dune.epub'), findsOneWidget);
    });

    testWidgets('the books in progress sit on a shelf at the top ($name)', (
      tester,
    ) async {
      tap.setViewport(tester, size);
      listing = [
        _node(
          'Old.epub',
          title: 'Old',
          progress: 0.2,
          lastRead: DateTime(2026, 12, 1),
        ),
        _node('Unread.epub', title: 'Unread'),
        _node(
          'New.epub',
          title: 'New',
          progress: 0.6,
          lastRead: DateTime(2026, 12, 9),
        ),
        _node(
          'Done.epub',
          title: 'Done',
          finished: true,
          progress: 1,
          lastRead: DateTime(2026, 12, 12),
        ),
      ];
      final router = await visit(tester);

      expect(find.text('Continue reading'), findsOneWidget);
      final shelf = find.byType(QuarkBookShelfRow);
      expect(tester.widget<QuarkBookShelfRow>(shelf).books.map((b) => b.id), [
        'New.epub',
        'Old.epub',
      ]);
      expect(
        find.descendant(of: shelf, matching: find.text('60% read')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
      await tap.expectTapTargetGuidelines(tester);

      // One tap opens it.
      await tester.tap(find.byKey(const ValueKey('book_shelf_tile_New.epub')));
      await tester.pumpAndSettle();
      expect(
        router.routerDelegate.currentConfiguration.uri.toString(),
        '/view/New.epub?from=/books',
      );
    });

    testWidgets('searches and filters the books, then clears them ($name)', (
      tester,
    ) async {
      tap.setViewport(tester, size);
      listing = [
        _node(
          'Dune.epub',
          title: 'Dune',
          progress: 0.3,
          lastRead: DateTime(2026, 12, 1),
        ),
        _node('Emma.epub', title: 'Emma'),
      ];
      await visit(tester);
      expect(find.byType(QuarkBookShelfRow), findsOneWidget);
      for (final chip in ['all', 'unread', 'reading', 'finished', 'more']) {
        final rect = tester.getRect(find.byKey(ValueKey('book_filter_$chip')));
        expect(rect.right, lessThanOrEqualTo(size.width));
      }

      await tester.enterText(
        find.byKey(const ValueKey('books_search')),
        'DUNE',
      );
      // Nothing is asked until typing pauses.
      await tester.pump(const Duration(milliseconds: 100));
      expect(searched.last.query, isEmpty);
      await tester.pump(BooksConfig.searchDebounce);
      await tester.pumpAndSettle();
      expect(searched.last.query, 'DUNE');
      expect(find.byKey(const ValueKey('book_tile_Dune.epub')), findsOneWidget);
      expect(find.byKey(const ValueKey('book_tile_Emma.epub')), findsNothing);
      // The shelf steps aside while searching.
      expect(find.byType(QuarkBookShelfRow), findsNothing);

      await tester.tap(find.byKey(const ValueKey('book_filter_finished')));
      await tester.pumpAndSettle();
      expect(searched.last.status, BookStatusFilter.finished);
      expect(searched.last.query, 'DUNE');
      expect(find.text('No books match'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tap.expectTapTargetGuidelines(tester);

      await tester.tap(find.byKey(const ValueKey('books_clear_filters')));
      await tester.pumpAndSettle();
      expect(searched.last.isActive, isFalse);
      expect(
        tester
            .widget<TextField>(
              find.descendant(
                of: find.byKey(const ValueKey('books_search')),
                matching: find.byType(TextField),
              ),
            )
            .controller!
            .text,
        isEmpty,
      );
      expect(find.byKey(const ValueKey('book_tile_Emma.epub')), findsOneWidget);
      expect(find.byType(QuarkBookShelfRow), findsOneWidget);
    });

    testWidgets('More filters picks a drive ($name)', (tester) async {
      tap.setViewport(tester, size);
      listing = [
        _node('Home.epub', title: 'Home'),
        _node('Trip.epub', title: 'Trip', serial: 'LAB-USB-STICK'),
      ];
      await visit(tester);

      await tester.tap(find.byKey(const ValueKey('book_filter_more')));
      await tester.pumpAndSettle();
      expect(find.text('Holiday stick'), findsOneWidget);
      await tester.tap(
        find.byKey(const ValueKey('book_filter_drive_LAB-USB-STICK')),
      );
      await tester.pumpAndSettle();

      expect(find.text('More filters (1)'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('book_tile_LAB-USB-STICK_Trip.epub')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('book_tile_Home.epub')), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('no book in progress, no shelf ($name)', (tester) async {
      tap.setViewport(tester, size);
      listing = [_node('Unread.epub', title: 'Unread')];
      await visit(tester);

      expect(find.byType(QuarkBookShelfRow), findsNothing);
      expect(find.text('Continue reading'), findsNothing);
    });

    testWidgets('switches to the list and remembers it ($name)', (
      tester,
    ) async {
      tap.setViewport(tester, size);
      listing = [_node('Dune.epub', title: 'Dune', author: 'Frank Herbert')];
      await visit(tester);

      // A phone's bar has one button that switches to the other view.
      final narrow = size == tap.narrowViewport;
      await tester.tap(
        find.byKey(ValueKey(narrow ? 'books_view_toggle' : 'bar_segment_list')),
      );
      await tester.pumpAndSettle();
      expect(find.byType(QuarkBookGrid), findsNothing);
      expect(find.byType(QuarkBookListRow), findsOneWidget);
      expect(find.byKey(const ValueKey('book_tile_Dune.epub')), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tap.expectTapTargetGuidelines(tester);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(BooksController.viewPrefKey), 'list');

      await tester.tap(
        find.byKey(ValueKey(narrow ? 'books_view_toggle' : 'bar_segment_grid')),
      );
      await tester.pumpAndSettle();
      expect(find.byType(QuarkBookGrid), findsOneWidget);
      expect(prefs.getString(BooksController.viewPrefKey), 'grid');
    });

    testWidgets('sorts the books and remembers the order ($name)', (
      tester,
    ) async {
      tap.setViewport(tester, size);
      listing = [_node('Dune.epub', title: 'Dune')];
      await visit(tester);
      expect(asked, [BookSort.recent]);

      await tester.tap(find.byKey(const ValueKey('books_sort')));
      await tester.pumpAndSettle();
      for (final s in BookSort.values) {
        expect(find.byKey(ValueKey('books_sort_${s.id}')), findsOneWidget);
      }
      await tester.tap(find.byKey(const ValueKey('books_sort_author')));
      await tester.pumpAndSettle();

      expect(asked, [BookSort.recent, BookSort.author]);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(BooksController.sortPrefKey), 'author');
      expect(tester.takeException(), isNull);
    });

    // Two drives can hold a book at the same path; each list row names its
    // drive so they tell apart (#3980).
    testWidgets('the list names the drive each book is on ($name)', (
      tester,
    ) async {
      tap.setViewport(tester, size);
      SharedPreferences.setMockInitialValues({
        BooksController.viewPrefKey: 'list',
      });
      listing = [
        _node('shelf.pdf', author: 'Ann'),
        _node('shelf.pdf', author: 'Ann', serial: 'LAB-USB-STICK'),
        _node('library/Odd.pdf', serial: 'GONE'),
      ];
      await visit(tester);
      expect(find.text('Ann · Built-in storage'), findsOneWidget);
      expect(find.text('Ann · Holiday stick'), findsOneWidget);
      expect(find.text('USB drive'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tap.expectTapTargetGuidelines(tester);
    });
  }

  testWidgets('a failed listing says so and retries', (tester) async {
    tap.setViewport(tester, tap.narrowViewport);
    failure = Exception('boom');
    await visit(tester);
    expect(find.text("Couldn't load your books."), findsOneWidget);
    expect(find.textContaining('boom'), findsNothing);

    failure = null;
    listing = [_node('Manual.pdf')];
    // The mixin debounces on the wall clock, which the fake one does not move.
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 1100)),
    );
    await tester.tap(find.byKey(const ValueKey('slides_retry')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('book_tile_Manual.pdf')), findsOneWidget);
  });

  testWidgets('opens a book on the drive it is on', (tester) async {
    tap.setViewport(tester, tap.narrowViewport);
    listing = [_node('library/Manual.pdf', serial: 'STICK')];
    final router = await visit(tester);
    await tester.tap(
      find.byKey(const ValueKey('book_tile_STICK_library/Manual.pdf')),
    );
    await tester.pumpAndSettle();
    expect(
      router.routerDelegate.currentConfiguration.uri.toString(),
      '/view/library/Manual.pdf?serial=STICK&from=/books',
    );
  });

  testWidgets('a file tree event refreshes the list', (tester) async {
    tap.setViewport(tester, tap.narrowViewport);
    AppSettings.instance.refreshInterval.value = 0;
    final events = StreamController<FileEvent>.broadcast();
    addTearDown(events.close);
    await visit(tester, events: events.stream);
    expect(find.text('No books yet'), findsOneWidget);

    // The mixin debounces on the wall clock, which the fake one does not move.
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 1100)),
    );
    listing = [_node('Manual.pdf')];
    events.add(const FileEvent(kind: 'upload', path: 'Manual.pdf'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('book_tile_Manual.pdf')), findsOneWidget);
  });

  // A phone's bar has no refresh slot (#4150), so the bar's refresh is a
  // wide-viewport control and a phone pulls the list down instead.
  testWidgets('the app bar refresh fetches the list again', (tester) async {
    tap.setViewport(tester, tap.wideViewport);
    await visit(tester);
    expect(find.text('No books yet'), findsOneWidget);

    listing = [_node('Manual.pdf')];
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 1100)),
    );
    await tester.tap(find.byType(RefreshIconButton));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('book_tile_Manual.pdf')), findsOneWidget);
  });

  testWidgets('a phone pulls the list down to fetch it again', (tester) async {
    tap.setViewport(tester, tap.narrowViewport);
    await visit(tester);
    expect(find.text('No books yet'), findsOneWidget);
    expect(find.byType(RefreshIconButton), findsNothing);

    listing = [_node('Manual.pdf')];
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 1100)),
    );
    await tester.fling(
      find.byType(RefreshIndicator),
      const Offset(0, 300),
      1000,
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('book_tile_Manual.pdf')), findsOneWidget);
  });

  testLargeText('the list fits', (tester, size) async {
    listing = [_node('deep/folder/A very long book title for a phone.epub')];
    await visit(tester);
    expect(tester.takeException(), isNull);
    expectNoClippedText(tester);
  });

  testWidgets('marking a book finished takes it off the shelf', (tester) async {
    listing = [
      _node(
        'Dune.epub',
        title: 'Dune',
        progress: 0.4,
        lastRead: DateTime(2026, 12, 1),
      ),
    ];
    await visit(tester);
    expect(find.byType(QuarkBookShelfRow), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('book_shelf_menu_Dune.epub')));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('book_mark_finished_Dune.epub')),
    );
    await tester.pumpAndSettle();

    expect(marked, [('Dune.epub', true)]);
    expect(find.byType(QuarkBookShelfRow), findsNothing);
    expect(find.byKey(const ValueKey('book_cover_finished')), findsOneWidget);
  });

  testWidgets('marking a book unread asks first, then forgets the place', (
    tester,
  ) async {
    listing = [
      _node(
        'Dune.epub',
        title: 'Dune',
        finished: true,
        progress: 1,
        lastRead: DateTime(2026, 12, 1),
      ),
    ];
    await visit(tester);

    // A long press opens the same menu as the three-dot button.
    await tester.longPress(find.byKey(const ValueKey('book_tile_Dune.epub')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('book_mark_unread_Dune.epub')));
    await tester.pumpAndSettle();
    expect(
      find.text('This forgets where you stopped reading.'),
      findsOneWidget,
    );

    // Cancel leaves it alone.
    await tester.tap(find.byKey(const ValueKey('book_unread_cancel')));
    await tester.pumpAndSettle();
    expect(marked, isEmpty);

    await tester.longPress(find.byKey(const ValueKey('book_tile_Dune.epub')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('book_mark_unread_Dune.epub')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('book_unread_confirm')));
    await tester.pumpAndSettle();

    expect(marked, [('Dune.epub', false)]);
    expect(find.byKey(const ValueKey('book_cover_finished')), findsNothing);
  });

  for (final (name, size) in [
    ('narrow', tap.narrowViewport),
    ('wide', tap.wideViewport),
  ]) {
    testWidgets('About this book shows the book and goes to its folder '
        '($name)', (tester) async {
      tap.setViewport(tester, size);
      listing = [
        _node(
          'Books/Earthsea/tombs.epub',
          title: 'The Tombs of Atuan',
          author: 'Ursula K. Le Guin',
        ),
      ];
      details = const BookDetails(
        publisher: 'Atheneum',
        language: 'en',
        description: 'Tenar is taken from her family.',
      );
      await visit(tester);

      await tester.tap(
        find.byKey(const ValueKey('book_menu_Books/Earthsea/tombs.epub')),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('book_about_Books/Earthsea/tombs.epub')),
      );
      await tester.pumpAndSettle();

      expect(find.byType(QuarkBookDetails), findsOneWidget);
      expect(find.text('About this book'), findsOneWidget);
      expect(find.text('Atheneum'), findsOneWidget);
      expect(find.text('English'), findsOneWidget);
      expect(find.text('Tenar is taken from her family.'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('quark_sheet_side_panel')),
        size.width >= QuarkAppBar.compactBreakpoint
            ? findsOneWidget
            : findsNothing,
      );
      expect(tester.takeException(), isNull);

      final files = find.byKey(const ValueKey('book_details_show_in_files'));
      await tester.ensureVisible(files);
      await tester.tap(files);
      await tester.pumpAndSettle();
      expect(find.text('files Books/Earthsea'), findsOneWidget);
    });
  }

  group('Edit details (#5228)', () {
    Future<void> openAbout(WidgetTester tester) async {
      await tester.tap(find.byKey(const ValueKey('book_menu_tombs.epub')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('book_about_tombs.epub')));
      await tester.pumpAndSettle();
    }

    Future<void> tapKey(WidgetTester tester, String key) async {
      final finder = find.byKey(ValueKey(key));
      await tester.ensureVisible(finder);
      await tester.pumpAndSettle();
      await tester.tap(finder);
      await tester.pumpAndSettle();
    }

    testWidgets('is not offered to someone who can only read', (tester) async {
      listing = [_node('tombs.epub', title: 'Unknown')];
      details = const BookDetails();
      await visit(tester);
      await openAbout(tester);
      expect(find.byType(QuarkBookDetails), findsOneWidget);
      expect(find.byKey(const ValueKey('book_details_edit')), findsNothing);
    });

    testWidgets('corrects the book here and in the library', (tester) async {
      listing = [_node('tombs.epub', title: 'Unknown')];
      ownDetails = const BookEditValue(title: 'Unknown');
      details = const BookDetails(canEdit: true);
      authors = [const BookGroup(name: 'Ursula K. Le Guin', bookCount: 3)];
      await visit(tester);
      await openAbout(tester);
      await tapKey(tester, 'book_details_edit');

      await tester.enterText(
        find.byKey(const ValueKey('book_edit_title')),
        'The Tombs of Atuan',
      );
      await tester.enterText(
        find.byKey(const ValueKey('book_edit_authors')),
        'le guin',
      );
      await tester.pumpAndSettle();
      expect(find.text('The book says: Unknown'), findsOneWidget);
      await tapKey(tester, 'book_edit_authors_suggestion_0');
      await tapKey(tester, 'book_edit_save');

      expect(savedDetails, [
        const BookEditValue(
          title: 'The Tombs of Atuan',
          authors: ['Ursula K. Le Guin'],
        ),
      ]);
      expect(find.byType(QuarkBookEditDialog), findsNothing);
      expect(
        tester.widget<QuarkBookDetails>(find.byType(QuarkBookDetails)).book,
        isA<BookDetailsItem>()
            .having((b) => b.title, 'title', 'The Tombs of Atuan')
            .having((b) => b.authors, 'authors', ['Ursula K. Le Guin']),
      );
    });

    testWidgets('goes back to what the book says after asking', (tester) async {
      listing = [_node('tombs.epub', title: 'The Tombs of Atuan')];
      ownDetails = const BookEditValue(title: 'Unknown');
      details = const BookDetails(canEdit: true);
      await visit(tester);
      await openAbout(tester);
      await tapKey(tester, 'book_details_edit');
      await tapKey(tester, 'book_edit_use_own');
      expect(listing.single.title, 'The Tombs of Atuan');
      await tapKey(tester, 'book_use_own_confirm');

      expect(find.byType(QuarkBookEditDialog), findsNothing);
      expect(
        tester
            .widget<QuarkBookDetails>(find.byType(QuarkBookDetails))
            .book
            .title,
        'Unknown',
      );
    });

    testWidgets('keeps what was typed when the Quark refuses', (tester) async {
      listing = [_node('tombs.epub', title: 'Unknown')];
      ownDetails = const BookEditValue(title: 'Unknown');
      details = const BookDetails(canEdit: true);
      editFailure = Exception('down');
      await visit(tester);
      await openAbout(tester);
      await tapKey(tester, 'book_details_edit');
      await tester.enterText(
        find.byKey(const ValueKey('book_edit_title')),
        'Tehanu',
      );
      await tester.pumpAndSettle();
      await tapKey(tester, 'book_edit_save');

      expect(find.byKey(const ValueKey('book_edit_error')), findsOneWidget);
      expect(find.widgetWithText(TextField, 'Tehanu'), findsOneWidget);
    });

    testWidgets('sends a picked cover on Save, and can drop it (#5229)', (
      tester,
    ) async {
      listing = [_node('tombs.epub', title: 'Unknown')];
      ownDetails = const BookEditValue(title: 'Unknown');
      details = const BookDetails(canEdit: true);
      pickedCover = Uint8List.fromList([1, 2, 3]);
      await visit(tester);
      await openAbout(tester);
      await tapKey(tester, 'book_details_edit');
      expect(
        find.byKey(const ValueKey('book_edit_use_own_cover')),
        findsNothing,
      );
      await tapKey(tester, 'book_edit_change_cover');
      expect(savedCovers, isEmpty);
      await tapKey(tester, 'book_edit_save');

      expect(savedCovers, [pickedCover]);
      expect(savedDetails, isEmpty);
      expect(listing.single.coverVersion, 'v1');
      expect(
        tester
            .widgetList<BookCoverImage>(find.byType(BookCoverImage))
            .map((c) => c.version)
            .toSet(),
        {'v1'},
      );

      await tapKey(tester, 'book_details_edit');
      await tapKey(tester, 'book_edit_use_own_cover');
      expect(
        find.byKey(const ValueKey('book_edit_own_cover_note')),
        findsOneWidget,
      );
      expect(listing.single.coverVersion, 'v1');
      await tapKey(tester, 'book_edit_save');
      expect(listing.single.coverVersion, '');
      expect(find.byType(QuarkBookEditDialog), findsNothing);
    });

    testWidgets('a saved cover is not sent again when the rest is retried', (
      tester,
    ) async {
      listing = [_node('tombs.epub', title: 'Unknown')];
      ownDetails = const BookEditValue(title: 'Unknown');
      details = const BookDetails(canEdit: true);
      pickedCover = Uint8List.fromList([1, 2, 3]);
      coverFailure = ApiException(415, 'cover');
      await visit(tester);
      await openAbout(tester);
      await tapKey(tester, 'book_details_edit');
      await tester.enterText(
        find.byKey(const ValueKey('book_edit_title')),
        'Tehanu',
      );
      await tapKey(tester, 'book_edit_change_cover');
      await tapKey(tester, 'book_edit_save');
      expect(find.text(Errors.avatarNotImage), findsOneWidget);
      expect(savedDetails, isEmpty);

      coverFailure = null;
      editFailure = Exception('down');
      await tapKey(tester, 'book_edit_save');
      expect(find.byType(QuarkBookEditDialog), findsOneWidget);
      editFailure = null;
      await tapKey(tester, 'book_edit_save');

      expect(savedCovers, hasLength(1));
      expect(savedDetails.single.title, 'Tehanu');
    });
  });

  testWidgets('Read in About this book opens the book', (tester) async {
    listing = [_node('Dune.epub', title: 'Dune')];
    await visit(tester);

    await tester.tap(find.byKey(const ValueKey('book_menu_Dune.epub')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('book_about_Dune.epub')));
    await tester.pumpAndSettle();
    // A book the Quark has not read yet still shows what the listing holds.
    expect(find.text('EPUB book'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('book_details_read')));
    await tester.pumpAndSettle();
    expect(find.text('viewer Dune.epub'), findsOneWidget);
  });

  testWidgets('Mark as finished in About this book updates it in place', (
    tester,
  ) async {
    listing = [_node('Dune.epub', title: 'Dune', progress: 0.3)];
    await visit(tester);

    await tester.tap(find.byKey(const ValueKey('book_menu_Dune.epub')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('book_about_Dune.epub')));
    await tester.pumpAndSettle();
    expect(find.text('Continue'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('book_details_mark_finished')));
    await tester.pumpAndSettle();
    expect(marked, [('Dune.epub', true)]);
    expect(
      find.byKey(const ValueKey('book_details_mark_unread')),
      findsOneWidget,
    );
    expect(find.text('Read'), findsOneWidget);
  });

  group('notes (#5454)', () {
    for (final (name, size) in [
      ('narrow', tap.narrowViewport),
      ('wide', tap.wideViewport),
    ]) {
      testWidgets('the Notes tab lists each marked book with its counts '
          '($name)', (tester) async {
        tap.setViewport(tester, size);
        listing = [_node('Emma.epub', title: 'Emma', author: 'Jane Austen')];
        markedBooks = const [
          MarkedBook(
            relPath: 'papers/manual.pdf',
            name: 'manual.pdf',
            bookmarks: 1,
          ),
          MarkedBook(
            relPath: 'Emma.epub',
            name: 'Emma.epub',
            highlights: 12,
            notes: 3,
          ),
        ];
        await visit(
          tester,
          initialLocation: AppRoutes.booksTab(BooksTab.notes),
        );

        // The latest marked first; a book in the library goes by its title
        // and author, one that is not by its file name.
        expect(
          tester
              .getTopLeft(
                find.byKey(const ValueKey('book_tile_papers/manual.pdf')),
              )
              .dy,
          lessThan(
            tester
                .getTopLeft(find.byKey(const ValueKey('book_tile_Emma.epub')))
                .dy,
          ),
        );
        expect(find.text('manual.pdf'), findsOneWidget);
        expect(find.text('PDF · 1 bookmark'), findsOneWidget);
        expect(find.text('Emma'), findsOneWidget);
        expect(find.text('Jane Austen'), findsOneWidget);
        expect(find.text('12 highlights · 3 notes'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await tap.expectTapTargetGuidelines(tester);
      });
    }

    testWidgets('a book opens at its notebook, and a PDF in the viewer', (
      tester,
    ) async {
      tap.setViewport(tester, tap.wideViewport);
      markedBooks = const [
        MarkedBook(
          relPath: 'papers/manual.pdf',
          deviceSerial: 'LAB-USB-STICK',
          name: 'manual.pdf',
          bookmarks: 1,
        ),
        MarkedBook(relPath: 'Emma.epub', name: 'Emma.epub', highlights: 1),
      ];
      final router = await visit(
        tester,
        initialLocation: AppRoutes.booksTab(BooksTab.notes),
      );

      await tester.tap(find.byKey(const ValueKey('book_tile_Emma.epub')));
      await tester.pumpAndSettle();
      expect(find.text('reader Emma.epub at its notebook'), findsOneWidget);
      expect(
        router.routerDelegate.currentConfiguration.uri.toString(),
        '/read/Emma.epub?notebook=1&from=/books/notes',
      );

      router.go(AppRoutes.booksTab(BooksTab.notes));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('book_tile_LAB-USB-STICK_papers/manual.pdf')),
      );
      await tester.pumpAndSettle();
      expect(
        find.text('viewer papers/manual.pdf at its notebook'),
        findsOneWidget,
      );
      expect(
        router.routerDelegate.currentConfiguration.uri.toString(),
        '/view/papers/manual.pdf?serial=LAB-USB-STICK&notebook=1'
        '&from=/books/notes',
      );
    });

    testWidgets('with nothing marked, it says how marks are made', (
      tester,
    ) async {
      tap.setViewport(tester, tap.narrowViewport);
      await visit(tester, initialLocation: AppRoutes.booksTab(BooksTab.notes));

      expect(find.byKey(const ValueKey('book_notes_empty')), findsOneWidget);
      expect(find.text('No notes yet'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a failed listing offers to try again', (tester) async {
      tap.setViewport(tester, tap.narrowViewport);
      notesFailure = ApiException(500, 'load your marked books');
      await visit(tester, initialLocation: AppRoutes.booksTab(BooksTab.notes));
      expect(find.byKey(const ValueKey('slides_retry')), findsOneWidget);

      notesFailure = null;
      markedBooks = const [
        MarkedBook(relPath: 'Emma.epub', name: 'Emma.epub', highlights: 1),
      ];
      // The mixin debounces on the wall clock, which the fake one does not move.
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 1100)),
      );
      await tester.tap(find.byKey(const ValueKey('slides_retry')));
      await tester.pumpAndSettle();
      expect(find.text('1 highlight'), findsOneWidget);
    });
  });

  group('collections (#4895)', () {
    for (final (name, size) in [
      ('narrow', tap.narrowViewport),
      ('wide', tap.wideViewport),
    ]) {
      testWidgets('the Collections tab shows a card for each ($name)', (
        tester,
      ) async {
        tap.setViewport(tester, size);
        collectionNames = {1: 'Book club', 2: 'Holiday'};
        collectionBooks = {
          1: [_node('Dune.epub'), _node('Emma.epub')],
          2: [],
        };
        await visit(
          tester,
          initialLocation: AppRoutes.booksTab(BooksTab.collections),
        );

        expect(find.byKey(const ValueKey('book_collection_1')), findsOneWidget);
        expect(find.text('2 books'), findsOneWidget);
        expect(find.text('No books'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('books_new_collection')),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
        await tap.expectTapTargetGuidelines(tester);
      });
    }

    testWidgets('make a collection from the bar, and land in it', (
      tester,
    ) async {
      tap.setViewport(tester, tap.narrowViewport);
      final router = await visit(tester);
      // A phone's tabs scroll; Collections is the last of four.
      await tester.ensureVisible(find.text('Collections'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Collections'));
      await tester.pumpAndSettle();
      expect(find.text('No collections yet'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('books_new_collection')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('name_dialog_field')),
        'Book club',
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('name_dialog_submit')));
      await tester.pumpAndSettle();

      expect(collectionNames, {1: 'Book club'});
      expect(
        router.routerDelegate.currentConfiguration.uri.toString(),
        '/books/collections/1',
      );
    });

    testWidgets('add a book from its menu, with a check where it is', (
      tester,
    ) async {
      tap.setViewport(tester, tap.narrowViewport);
      listing = [_node('Dune.epub', title: 'Dune')];
      collectionNames = {1: 'Book club', 2: 'Holiday'};
      collectionBooks = {
        1: [_node('Dune.epub')],
        2: [],
      };
      await visit(tester);

      await tester.tap(find.byKey(const ValueKey('book_menu_Dune.epub')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('book_add_to_collection_Dune.epub')),
      );
      await tester.pumpAndSettle();

      expect(find.text('Add "Dune" to a collection'), findsOneWidget);
      Finder check(int id) => find.descendant(
        of: find.byKey(ValueKey('book_collection_sheet_$id')),
        matching: find.byIcon(QuarkIcons.check_circle_outline),
      );
      expect(check(1), findsOneWidget);
      expect(check(2), findsNothing);

      await tester.tap(find.byKey(const ValueKey('book_collection_sheet_2')));
      await tester.pumpAndSettle();
      expect(collectionBooks[2]!.map((b) => b.path), ['Dune.epub']);
      expect(check(2), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('book_collection_sheet_1')));
      await tester.pumpAndSettle();
      expect(collectionBooks[1], isEmpty);

      await tester.tap(
        find.byKey(const ValueKey('book_collection_sheet_done')),
      );
      await tester.pumpAndSettle();
      expect(find.byType(QuarkBookCollectionSheet), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('About this book adds the book to a collection', (
      tester,
    ) async {
      tap.setViewport(tester, tap.narrowViewport);
      listing = [_node('Dune.epub', title: 'Dune')];
      collectionNames = {1: 'Book club'};
      collectionBooks = {1: []};
      await visit(tester);

      await tester.tap(find.byKey(const ValueKey('book_menu_Dune.epub')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('book_about_Dune.epub')));
      await tester.pumpAndSettle();
      await tester.ensureVisible(
        find.byKey(const ValueKey('book_details_add_to_collection')),
      );
      await tester.tap(
        find.byKey(const ValueKey('book_details_add_to_collection')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('book_collection_sheet_1')));
      await tester.pumpAndSettle();

      expect(collectionBooks[1]!.map((b) => b.path), ['Dune.epub']);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a new collection from the sheet holds the book', (
      tester,
    ) async {
      tap.setViewport(tester, tap.narrowViewport);
      listing = [_node('Dune.epub', title: 'Dune')];
      await visit(tester);

      await tester.longPress(find.byKey(const ValueKey('book_tile_Dune.epub')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('book_add_to_collection_Dune.epub')),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('no collections yet'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('book_collection_sheet_new')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('name_dialog_field')),
        'To read',
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('name_dialog_submit')));
      await tester.pumpAndSettle();

      expect(collectionNames, {1: 'To read'});
      expect(collectionBooks[1]!.map((b) => b.path), ['Dune.epub']);
      expect(find.text('To read'), findsOneWidget);
    });

    for (final (name, size) in [
      ('narrow', tap.narrowViewport),
      ('wide', tap.wideViewport),
    ]) {
      testWidgets('add several books at once ($name)', (tester) async {
        tap.setViewport(tester, size);
        listing = [
          _node('Dune.epub', title: 'Dune'),
          _node('Emma.epub', title: 'Emma'),
          _node('Beloved.epub', title: 'Beloved'),
        ];
        collectionNames = {1: 'Book club'};
        collectionBooks = {1: []};
        await visit(tester);

        if (size == tap.wideViewport) {
          await tester.tap(find.byKey(const ValueKey('books_select')));
        } else {
          // A phone's bar has no room for Select; each book's menu has it.
          expect(find.byKey(const ValueKey('books_select')), findsNothing);
          await tester.tap(find.byKey(const ValueKey('book_menu_Dune.epub')));
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const ValueKey('book_select_Dune.epub')));
        }
        await tester.pumpAndSettle();
        final add = find.byKey(
          const ValueKey('books_selection_add_to_collection'),
        );
        expect(add, findsOneWidget);

        if (size == tap.wideViewport) {
          await tester.tap(find.byKey(const ValueKey('book_tile_Dune.epub')));
        }
        await tester.tap(find.byKey(const ValueKey('book_tile_Emma.epub')));
        await tester.pumpAndSettle();
        // Tapping a book while selecting picks it rather than opening it.
        expect(find.textContaining('viewer'), findsNothing);
        expect(find.text('2 selected'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await tap.expectTapTargetGuidelines(tester);

        await tester.tap(add);
        await tester.pumpAndSettle();
        expect(find.text('Add 2 books to a collection'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('book_collection_sheet_1')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('book_collection_sheet_done')),
        );
        await tester.pumpAndSettle();

        expect(collectionBooks[1]!.map((b) => b.path), [
          'Dune.epub',
          'Emma.epub',
        ]);
        // Done with the sheet is done selecting.
        expect(add, findsNothing);
      });
    }
  });

  testWidgets('a failed add says so in plain words', (tester) async {
    tap.setViewport(tester, tap.wideViewport);
    picked = ['Dune.epub', 'Manual.pdf'];
    await visit(tester);
    await tester.tap(find.byKey(const ValueKey('books_add')));
    await tester.pumpAndSettle();
    ScaffoldMessenger.of(
      tester.element(find.byType(BooksPage)),
    ).removeCurrentSnackBar();

    uploadResults.add(
      const UploadBatchResult(total: 2, completed: 2, failed: 2),
    );
    await tester.pumpAndSettle();
    expect(find.text("Couldn't add the books."), findsOneWidget);
  });

  testWidgets('only other files adds nothing and says why', (tester) async {
    tap.setViewport(tester, tap.wideViewport);
    picked = ['holiday.jpg'];
    await visit(tester);
    await tester.tap(find.byKey(const ValueKey('books_add')));
    await tester.pumpAndSettle();
    expect(folders, isEmpty);
    expect(sent, isEmpty);
    expect(
      find.text(
        "1 file isn't a book, so it wasn't added. Books are EPUB, PDF, MOBI, "
        'AZW3, AZW, CBZ, CBR, CB7, CBT, or M4B files.',
      ),
      findsOneWidget,
    );
  });

  // #4893: the Authors and Series tabs.
  group('authors and series', () {
    for (final (name, size) in [
      ('narrow', tap.narrowViewport),
      ('wide', tap.wideViewport),
    ]) {
      testWidgets('Authors lists each with a count, then Unknown author, '
          'and opens one ($name)', (tester) async {
        tap.setViewport(tester, size);
        listing = [
          _node('Emma.epub', title: 'Emma', author: 'Jane Austen'),
          _node('notes.pdf'),
        ];
        authors = const [BookGroup(name: 'Jane Austen', bookCount: 1)];
        final router = await visit(
          tester,
          initialLocation: AppRoutes.booksTab(BooksTab.authors),
        );

        expect(find.text('Jane Austen'), findsWidgets);
        expect(find.text('Unknown author'), findsWidgets);
        expect(find.text('1 book'), findsNWidgets(2));
        expect(tester.takeException(), isNull);
        await tap.expectTapTargetGuidelines(tester);

        await tester.tap(find.byKey(const ValueKey('book_author_-')));
        await tester.pumpAndSettle();
        expect(
          router.routerDelegate.currentConfiguration.uri.toString(),
          '/books/authors/-',
        );

        router.go(AppRoutes.booksTab(BooksTab.authors));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('book_author_jane austen')));
        await tester.pumpAndSettle();
        expect(find.text('author Jane Austen'), findsOneWidget);
      });

      testWidgets('Series lists each and opens one ($name)', (tester) async {
        tap.setViewport(tester, size);
        series = const [BookGroup(name: 'Earthsea', bookCount: 4)];
        await visit(
          tester,
          initialLocation: AppRoutes.booksTab(BooksTab.series),
        );

        expect(find.text('4 books'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await tap.expectTapTargetGuidelines(tester);

        await tester.tap(find.byKey(const ValueKey('book_series_earthsea')));
        await tester.pumpAndSettle();
        expect(find.text('series Earthsea'), findsOneWidget);
      });
    }

    testWidgets('a library with no series says so', (tester) async {
      await visit(tester, initialLocation: AppRoutes.booksTab(BooksTab.series));
      expect(find.text('No series yet'), findsOneWidget);
    });
  });

  testWidgets('a started .txt appears on Continue reading and opens /read', (
    tester,
  ) async {
    tap.setViewport(tester, tap.wideViewport);
    recent = [
      RecentReading(
        relPath: 'novels/pride.txt',
        name: 'pride.txt',
        deviceSerial: 'LAB-USB-STICK',
        progress: 0.3,
        updatedAt: DateTime.utc(2026, 4, 2),
      ),
    ];
    final router = await visit(tester);
    final tile = find.byKey(
      const ValueKey('book_shelf_tile_LAB-USB-STICK_novels/pride.txt'),
    );
    expect(tile, findsOneWidget);
    // Not in the main library grid.
    expect(
      find.byKey(const ValueKey('book_tile_LAB-USB-STICK_novels/pride.txt')),
      findsNothing,
    );

    await tester.tap(tile);
    await tester.pumpAndSettle();
    expect(
      Uri.decodeFull(router.routerDelegate.currentConfiguration.uri.toString()),
      '/read/novels/pride.txt?serial=LAB-USB-STICK&from=/books',
    );
  });

  group('insights tab (#4918)', () {
    for (final (name, size) in [
      ('narrow', tap.narrowViewport),
      ('wide', tap.wideViewport),
    ]) {
      testWidgets('empty insights shows empty copy and privacy note ($name)', (
        tester,
      ) async {
        tap.setViewport(tester, size);
        await visit(
          tester,
          initialLocation: AppRoutes.booksTab(BooksTab.insights),
        );

        expect(find.text('Your reading will show up here.'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('books_insights_privacy_note')),
          findsOneWidget,
        );
        expect(
          find.text('Only you can see your reading history.'),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('books_insights_menu')),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
        await tap.expectTapTargetGuidelines(tester);
      });

      testWidgets(
        'populated insights shows week bars, streaks, current book, and finished books ($name)',
        (tester) async {
          tap.setViewport(tester, size);
          listing = [
            _node(
              'books/dune.epub',
              title: 'Dune',
              author: 'Frank Herbert',
              progress: 0.45,
              lastRead: DateTime.utc(2026, 12, 16, 10),
            ),
            _node(
              'books/earthsea.epub',
              title: 'A Wizard of Earthsea',
              author: 'Ursula K. Le Guin',
              progress: 1,
              finished: true,
              lastRead: DateTime.utc(2026, 8, 12),
            ),
          ];
          insightsStats = ReadingStats(
            from: '2026-01-01',
            to: '2026-12-16',
            days: const [
              ReadingDayTotal(day: '2026-12-14', seconds: 1800),
              ReadingDayTotal(day: '2026-12-15', seconds: 1200),
              ReadingDayTotal(day: '2026-12-16', seconds: 2400),
            ],
            books: const [
              ReadingBookTotal(
                relPath: 'books/dune.epub',
                title: 'Dune',
                seconds: 5400,
              ),
            ],
            currentStreakDays: 3,
            longestStreakDays: 11,
            finishedBooks: [
              FinishedBookEntry(
                relPath: 'books/earthsea.epub',
                name: 'earthsea.epub',
                title: 'A Wizard of Earthsea',
                finishedAt: DateTime.utc(2026, 8, 12),
              ),
            ],
          );

          await visit(
            tester,
            initialLocation: AppRoutes.booksTab(BooksTab.insights),
          );

          expect(find.byType(QuarkReadingWeekBars), findsOneWidget);
          expect(find.text('1h 30m'), findsOneWidget);
          expect(find.byType(QuarkReadingStreakTile), findsOneWidget);
          expect(find.text('3 days'), findsOneWidget);
          expect(find.text('11 days'), findsOneWidget);
          expect(
            find.byKey(const ValueKey('reading_insights_right_now')),
            findsOneWidget,
          );
          expect(find.text('1h 30m spent'), findsOneWidget);
          expect(find.text('45% read'), findsOneWidget);
          expect(find.byType(QuarkFinishedBooksRow), findsOneWidget);
          expect(find.text('1 book'), findsOneWidget);
          expect(
            find.byKey(const ValueKey('books_insights_privacy_note')),
            findsOneWidget,
          );
          expect(tester.takeException(), isNull);
          await tap.expectTapTargetGuidelines(tester);
        },
      );
    }

    testWidgets(
      'switching to Insights tab updates the route to /books/insights',
      (tester) async {
        tap.setViewport(tester, tap.wideViewport);
        final router = await visit(tester);
        await tester.tap(find.text('Insights'));
        await tester.pumpAndSettle();

        expect(
          router.routerDelegate.currentConfiguration.uri.toString(),
          AppRoutes.booksTab(BooksTab.insights),
        );
        expect(find.text('Your reading will show up here.'), findsOneWidget);
      },
    );

    testWidgets(
      'menu toggles Keep my reading history and clears with confirmation',
      (tester) async {
        tap.setViewport(tester, tap.wideViewport);
        insightsStats = const ReadingStats(
          from: '2026-01-01',
          to: '2026-12-16',
          days: [ReadingDayTotal(day: '2026-12-16', seconds: 1800)],
          books: [
            ReadingBookTotal(
              relPath: 'books/dune.epub',
              title: 'Dune',
              seconds: 1800,
            ),
          ],
          currentStreakDays: 2,
          longestStreakDays: 5,
        );

        await visit(
          tester,
          initialLocation: AppRoutes.booksTab(BooksTab.insights),
        );
        expect(find.byType(QuarkReadingWeekBars), findsOneWidget);

        // Toggle "Keep my reading history" off.
        await tester.tap(find.byKey(const ValueKey('books_insights_menu')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('books_insights_keep_history')).first,
        );
        await tester.pumpAndSettle();

        expect(savedKeepHistory, [false]);
        expect(
          find.byKey(const ValueKey('books_insights_history_off')),
          findsOneWidget,
        );

        // Open clear history dialog and cancel first.
        await tester.tap(find.byKey(const ValueKey('books_insights_menu')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('books_insights_clear_history')),
        );
        await tester.pumpAndSettle();
        expect(find.text('Clear your reading history?'), findsOneWidget);
        await tester.tap(
          find.byKey(const ValueKey('reading_history_clear_cancel')),
        );
        await tester.pumpAndSettle();
        expect(clearHistoryCalls, 0);
        expect(find.byType(QuarkReadingWeekBars), findsOneWidget);

        // Confirm clearing reading history.
        await tester.tap(find.byKey(const ValueKey('books_insights_menu')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('books_insights_clear_history')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('reading_history_clear_confirm')),
        );
        await tester.pumpAndSettle();

        expect(clearHistoryCalls, 1);
        expect(find.text('Your reading will show up here.'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('insights error state shows friendly copy and retries', (
      tester,
    ) async {
      tap.setViewport(tester, tap.narrowViewport);
      insightsFailure = const ApiException(500);
      await visit(
        tester,
        initialLocation: AppRoutes.booksTab(BooksTab.insights),
      );
      expect(
        find.text(
          Errors.message(const ApiException(500), 'load your reading insights'),
        ),
        findsOneWidget,
      );

      insightsFailure = null;
      // The mixin debounces on the wall clock, which the fake one does not move.
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 1100)),
      );
      await tester.tap(find.byKey(const ValueKey('slides_retry')));
      await tester.pumpAndSettle();
      expect(find.text('Your reading will show up here.'), findsOneWidget);
    });
  });

  group('reading goals (#4919)', () {
    for (final (name, size) in [
      ('narrow', tap.narrowViewport),
      ('wide', tap.wideViewport),
    ]) {
      testWidgets(
        'shows daily ring, yearly X of Y books, and quiet reached note ($name)',
        (tester) async {
          tap.setViewport(tester, size);
          readingGoals = const ReadingGoals(dailyMinutes: 30, yearlyBooks: 12);
          insightsStats = ReadingStats(
            from: '2026-01-01',
            to: '2026-12-16',
            days: const [ReadingDayTotal(day: '2026-12-16', seconds: 1800)],
            currentStreakDays: 1,
            longestStreakDays: 1,
            finishedBooks: [
              for (var i = 0; i < 7; i++)
                FinishedBookEntry(
                  relPath: 'books/book-$i.epub',
                  name: 'book-$i.epub',
                  title: 'Book $i',
                  finishedAt: DateTime.utc(2026, 2 + i, 1),
                ),
            ],
          );

          await visit(
            tester,
            initialLocation: AppRoutes.booksTab(BooksTab.insights),
          );

          expect(
            find.byKey(const ValueKey('books_reading_goals_card')),
            findsOneWidget,
          );
          expect(find.byType(QuarkReadingGoalRing), findsOneWidget);
          expect(find.text('30 of 30 min'), findsOneWidget);
          expect(
            find.byKey(const ValueKey('reading_daily_goal_reached')),
            findsOneWidget,
          );
          expect(find.text('Daily goal reached.'), findsOneWidget);
          expect(find.text('7 of 12 books'), findsOneWidget);
          expect(
            find.byKey(const ValueKey('reading_yearly_goal_progress')),
            findsOneWidget,
          );
          expect(tester.takeException(), isNull);
          await tap.expectTapTargetGuidelines(tester);
        },
      );
    }

    testWidgets(
      'sets, edits, validates, and clears goals from the Insights page',
      (tester) async {
        tap.setViewport(tester, tap.wideViewport);
        insightsStats = const ReadingStats(
          from: '2026-01-01',
          to: '2026-12-16',
          days: [ReadingDayTotal(day: '2026-12-16', seconds: 900)],
          currentStreakDays: 1,
          longestStreakDays: 1,
        );

        await visit(
          tester,
          initialLocation: AppRoutes.booksTab(BooksTab.insights),
        );

        // Both goals start off.
        expect(find.byType(QuarkReadingGoalRing), findsNothing);
        expect(
          find.byKey(const ValueKey('reading_daily_goal_reached')),
          findsNothing,
        );

        // Open dialog and validate out-of-range input.
        await tester.tap(
          find.byKey(const ValueKey('books_insights_edit_goals')),
        );
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const ValueKey('reading_goals_daily_field')),
          '0',
        );
        await tester.tap(find.byKey(const ValueKey('reading_goals_save')));
        await tester.pumpAndSettle();
        expect(find.text(Errors.dailyReadingGoalRange), findsOneWidget);
        expect(savedReadingGoals, isEmpty);

        // Save valid daily and yearly goals.
        await tester.enterText(
          find.byKey(const ValueKey('reading_goals_daily_field')),
          '30',
        );
        await tester.enterText(
          find.byKey(const ValueKey('reading_goals_yearly_field')),
          '12',
        );
        await tester.tap(find.byKey(const ValueKey('reading_goals_save')));
        await tester.pumpAndSettle();

        expect(savedReadingGoals, [
          const ReadingGoals(dailyMinutes: 30, yearlyBooks: 12),
        ]);
        expect(find.byType(QuarkReadingGoalRing), findsOneWidget);
        expect(find.text('15 of 30 min'), findsOneWidget);
        // Partial progress does not show the completion acknowledgment.
        expect(
          find.byKey(const ValueKey('reading_daily_goal_reached')),
          findsNothing,
        );
        expect(find.text('0 of 12 books'), findsOneWidget);

        // Clear both goals via the inline clear buttons.
        await tester.tap(
          find.byKey(const ValueKey('books_insights_edit_goals')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('reading_goals_daily_clear')),
        );
        await tester.tap(
          find.byKey(const ValueKey('reading_goals_yearly_clear')),
        );
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey('reading_goals_save')));
        await tester.pumpAndSettle();

        expect(savedReadingGoals.last, const ReadingGoals());
        expect(find.byType(QuarkReadingGoalRing), findsNothing);
        expect(find.text('0 of 12 books'), findsNothing);
      },
    );

    testWidgets(
      'surfaces save errors through Errors.message and lets empty state set goals',
      (tester) async {
        tap.setViewport(tester, tap.narrowViewport);
        await visit(
          tester,
          initialLocation: AppRoutes.booksTab(BooksTab.insights),
        );

        expect(find.text('Your reading will show up here.'), findsOneWidget);
        await tester.tap(
          find.byKey(const ValueKey('books_insights_set_goals_empty')),
        );
        await tester.pumpAndSettle();

        goalsSaveFailure = const ApiException(500);
        await tester.enterText(
          find.byKey(const ValueKey('reading_goals_daily_field')),
          '20',
        );
        await tester.tap(find.byKey(const ValueKey('reading_goals_save')));
        await tester.pumpAndSettle();

        expect(
          find.text(
            Errors.message(const ApiException(500), 'save your reading goals'),
          ),
          findsOneWidget,
        );

        goalsSaveFailure = null;
        await tester.tap(find.byKey(const ValueKey('reading_goals_save')));
        await tester.pumpAndSettle();

        expect(find.byType(QuarkReadingGoalRing), findsOneWidget);
        expect(find.text('0 of 20 min'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  });

  group('audiobooks and Continue listening (#4932)', () {
    testWidgets(
      'shows Continue listening beside Continue reading and opens /listen',
      (tester) async {
        tap.setViewport(tester, tap.wideViewport);
        listing = [
          _node(
            'Books/Novel.epub',
            title: 'Novel',
            format: 'epub',
            progress: 0.25,
            lastRead: DateTime.utc(2026, 12, 1),
          ),
          _node(
            'Audiobooks/Dune',
            title: 'Dune',
            author: 'Frank Herbert',
            format: 'audiobook',
            type: 'folder',
            progress: 0.5,
            lastRead: DateTime.utc(2026, 12, 2),
          ),
        ];
        final router = await visit(tester);

        expect(find.text('Continue reading'), findsOneWidget);
        expect(find.text('Continue listening'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('book_shelf_tile_Books/Novel.epub')),
          findsOneWidget,
        );
        expect(
          find.byKey(
            const ValueKey('book_listening_shelf_tile_Audiobooks/Dune'),
          ),
          findsOneWidget,
        );
        expect(find.text('50% listened'), findsOneWidget);

        await tester.tap(
          find.byKey(
            const ValueKey('book_listening_shelf_tile_Audiobooks/Dune'),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          router.routerDelegate.currentConfiguration.uri.toString(),
          '/listen/Audiobooks/Dune?from=/books',
        );
        expect(find.text('audiobook Audiobooks/Dune'), findsOneWidget);
      },
    );

    testWidgets('folder audiobook hides Download in About and opens folder', (
      tester,
    ) async {
      tap.setViewport(tester, tap.wideViewport);
      listing = [
        _node(
          'Audiobooks/Dune',
          title: 'Dune',
          author: 'Frank Herbert',
          format: 'audiobook',
          type: 'folder',
        ),
      ];
      final router = await visit(tester);

      await tester.tap(find.byKey(const ValueKey('book_menu_Audiobooks/Dune')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('book_about_Audiobooks/Dune')),
      );
      await tester.pumpAndSettle();

      expect(find.text('Audiobook'), findsOneWidget);
      expect(find.text('Listen'), findsOneWidget);
      expect(find.byKey(const ValueKey('book_details_download')), findsNothing);

      await tester.tap(
        find.byKey(const ValueKey('book_details_show_in_files')),
      );
      await tester.pumpAndSettle();
      expect(
        router.routerDelegate.currentConfiguration.uri.toString(),
        '/files/Audiobooks/Dune',
      );
    });
  });
}
