import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:quark_widgets/src/books/quark_book_view/book_selectable_slice.dart';

import '../support/pump.dart';

void main() {
  /// A book's table of contents (#4846): nested entries indented under their
  /// parent, the entry the reader is in marked and scrolled into view, taps,
  /// and a book without contents.
  group('QuarkBookContents', () {
    late List<BookContentsEntry> selected;
    late int closed;

    setUp(() {
      selected = [];
      closed = 0;
    });

    const nested = [
      BookContentsEntry(title: 'Cover', chapter: 0),
      BookContentsEntry(
        title: 'Part One',
        chapter: -1,
        children: [
          BookContentsEntry(title: 'The Old Sea-dog', chapter: 1),
          BookContentsEntry(
            title: 'Black Dog',
            chapter: 2,
            anchor: 'dog',
            children: [BookContentsEntry(title: 'A note', chapter: 2)],
          ),
        ],
      ),
      BookContentsEntry(title: 'Part Two', chapter: 4),
    ];

    Widget contents({
      List<BookContentsEntry> entries = nested,
      int currentChapter = 0,
      bool isOpen = true,
    }) => QuarkBookContents(
      isOpen: isOpen,
      page: const SizedBox.expand(key: ValueKey('page')),
      entries: entries,
      currentChapter: currentChapter,
      onSelect: selected.add,
      onClose: () => closed++,
    );

    Finder entry(int index) =>
        find.byKey(ValueKey('book_contents_entry_$index'));

    test('flatten lists every entry in reading order with its depth', () {
      final flat = BookContentsEntry.flatten(nested);
      expect(
        [for (final item in flat) item.entry.title],
        [
          'Cover',
          'Part One',
          'The Old Sea-dog',
          'Black Dog',
          'A note',
          'Part Two',
        ],
      );
      expect([for (final item in flat) item.depth], [0, 0, 1, 1, 2, 0]);
    });

    test('the current entry is the latest at or before the chapter', () {
      final flat = BookContentsEntry.flatten(nested);
      expect(BookContentsEntry.currentIn(flat, 0), 0);
      expect(BookContentsEntry.currentIn(flat, 1), 2);
      // Black Dog and the note under it both point at chapter 2; the more
      // deeply nested is marked.
      expect(BookContentsEntry.currentIn(flat, 2), 4);
      // Chapter 3 is not in the contents; the reader is still there.
      expect(BookContentsEntry.currentIn(flat, 3), 4);
      expect(BookContentsEntry.currentIn(flat, 9), 5);
      expect(
        BookContentsEntry.currentIn(
          BookContentsEntry.flatten(const [
            BookContentsEntry(title: 'Later', chapter: 3),
          ]),
          1,
        ),
        isNull,
      );
    });

    testBothViewports('shows nested entries indented under their parent', (
      tester,
      size,
    ) async {
      await pumpAt(tester, contents(), size: size);
      final part = tester.getTopLeft(find.text('Part One')).dx;
      final chapter = tester.getTopLeft(find.text('The Old Sea-dog')).dx;
      final note = tester.getTopLeft(find.text('A note')).dx;
      expect(chapter, greaterThan(part));
      expect(note, greaterThan(chapter));
      expect(tester.takeException(), isNull);
    });

    testBothViewports('marks the entry the reader is in', (tester, size) async {
      await pumpAt(tester, contents(currentChapter: 1), size: size);
      expect(
        find.bySemanticsLabel('The Old Sea-dog, where you are now'),
        findsOneWidget,
      );
      expect(
        find.bySemanticsLabel(RegExp('where you are now')),
        findsOneWidget,
      );
      // The Old Sea-dog and Black Dog sit at the same depth; only the
      // current one is bold.
      final current = tester.widget<Text>(find.text('The Old Sea-dog'));
      final other = tester.widget<Text>(find.text('Black Dog'));
      expect(current.style?.fontWeight, FontWeight.w600);
      expect(other.style?.fontWeight, FontWeight.w400);
    });

    testBothViewports('scrolls the current entry into view in a long book', (
      tester,
      size,
    ) async {
      final long = [
        for (var i = 0; i < 80; i++)
          BookContentsEntry(title: 'Chapter ${i + 1}', chapter: i),
      ];
      await pumpAt(
        tester,
        contents(entries: long, currentChapter: 60),
        size: size,
      );
      await tester.pump();
      final panel = tester.getRect(
        find.byKey(const ValueKey('book_contents_panel')),
      );
      final current = tester.getRect(find.text('Chapter 61'));
      expect(panel.contains(current.center), isTrue);
      expect(panel.contains(tester.getCenter(find.text('Chapter 1'))), isFalse);
    });

    testBothViewports('never covers the page', (tester, size) async {
      final long = [
        for (var i = 0; i < 40; i++)
          BookContentsEntry(title: 'Chapter ${i + 1}', chapter: i),
      ];
      await pumpAt(tester, contents(entries: long), size: size);
      final page = tester.getRect(find.byKey(const ValueKey('page')));
      final panel = tester.getRect(
        find.byKey(const ValueKey('book_contents_panel')),
      );
      expect(page.overlaps(panel), isFalse);
      if (size == narrowViewport) {
        expect(
          panel.height,
          lessThanOrEqualTo(size.height * QuarkBookContents.maxHeightFactor),
        );
      } else {
        expect(panel.width, QuarkReaderPanel.sideWidth);
      }
      expect(tester.takeException(), isNull);
    });

    testWidgets('tapping an entry selects it; a heading does nothing', (
      tester,
    ) async {
      await pumpAt(tester, contents(), size: narrowViewport);
      await tester.tap(entry(3));
      await tester.tap(entry(1));
      expect(selected, [nested[1].children[1]]);
    });

    testWidgets('close calls back, and a closed panel shows only the page', (
      tester,
    ) async {
      await pumpAt(tester, contents(), size: narrowViewport);
      await tester.tap(find.byKey(const ValueKey('book_contents_close')));
      expect(closed, 1);

      await pumpAt(tester, contents(isOpen: false), size: narrowViewport);
      expect(find.byKey(const ValueKey('book_contents_panel')), findsNothing);
    });

    testWidgets('a book without contents says so', (tester) async {
      await pumpAt(tester, contents(entries: const []), size: narrowViewport);
      expect(find.byKey(const ValueKey('book_contents_empty')), findsOneWidget);
    });

    testWidgets(
      'with a pages view and an outline, opens outline first and switches to pages',
      (tester) async {
        await pumpAt(
          tester,
          QuarkBookContents(
            isOpen: true,
            page: const SizedBox.expand(key: ValueKey('page')),
            entries: nested,
            currentChapter: 0,
            onSelect: selected.add,
            onClose: () => closed++,
            pages: const Center(
              key: ValueKey('custom_pages_view'),
              child: Text('Thumbnails'),
            ),
          ),
          size: narrowViewport,
        );
        expect(find.text('The Old Sea-dog'), findsOneWidget);
        expect(find.byKey(const ValueKey('custom_pages_view')), findsNothing);

        await tester.tap(find.byKey(const ValueKey('book_contents_tab_pages')));
        await tester.pump();
        expect(find.byKey(const ValueKey('custom_pages_view')), findsOneWidget);
        expect(find.text('The Old Sea-dog'), findsNothing);

        await tester.tap(
          find.byKey(const ValueKey('book_contents_tab_outline')),
        );
        await tester.pump();
        expect(find.text('The Old Sea-dog'), findsOneWidget);
      },
    );

    testWidgets(
      'with a pages view and no outline, opens straight to pages with no switcher',
      (tester) async {
        await pumpAt(
          tester,
          QuarkBookContents(
            isOpen: true,
            page: const SizedBox.expand(key: ValueKey('page')),
            entries: const [],
            currentChapter: 0,
            onSelect: selected.add,
            onClose: () => closed++,
            pages: const Center(
              key: ValueKey('custom_pages_view'),
              child: Text('Thumbnails'),
            ),
          ),
          size: narrowViewport,
        );
        expect(find.byKey(const ValueKey('custom_pages_view')), findsOneWidget);
        expect(find.byKey(const ValueKey('book_contents_empty')), findsNothing);
        expect(
          find.byKey(const ValueKey('book_contents_tab_outline')),
          findsNothing,
        );
      },
    );

    testBothViewports('meets the tap target guidelines', (tester, size) async {
      await pumpAt(tester, contents(), size: size);
      await expectTapTargetGuidelines(tester);
    });
  });

  /// Page thumbnails grid and Go to page controls (#4905): highlights the
  /// current page, selects a thumbnail, validates 1..pageCount on Enter and Go,
  /// survives narrow and wide viewports, uses theme tokens, and meets tap target
  /// guidelines.
  group('QuarkBookPageThumbnails', () {
    late List<int> selectedPages;
    late List<int> wentToPages;

    setUp(() {
      selectedPages = [];
      wentToPages = [];
    });

    Widget thumbnails({int pageCount = 12, int currentPage = 3}) => SizedBox(
      height: 480,
      child: QuarkBookPageThumbnails(
        pageCount: pageCount,
        currentPage: currentPage,
        thumbnailBuilder: (context, pageNumber) =>
            Center(child: Text('Preview $pageNumber')),
        onSelectPage: selectedPages.add,
        onGoToPage: wentToPages.add,
      ),
    );

    testBothViewports(
      'highlights current page and selects a tapped thumbnail',
      (tester, size) async {
        await pumpAt(tester, thumbnails(currentPage: 2), size: size);
        expect(tester.takeException(), isNull);
        expect(
          find.bySemanticsLabel('Page 2, where you are now'),
          findsOneWidget,
        );
        expect(find.bySemanticsLabel('Page 1'), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('book_page_thumbnail_4')));
        await tester.pump();
        expect(selectedPages, [4]);
      },
    );

    testWidgets('Go to page submits on Enter and Go button, validates range', (
      tester,
    ) async {
      await pumpAt(tester, thumbnails(pageCount: 10), size: narrowViewport);

      // Out-of-range shows validation error and does not navigate.
      await tester.enterText(
        find.byKey(const ValueKey('book_go_to_page_field')),
        '11',
      );
      await tester.tap(find.byKey(const ValueKey('book_go_to_page_submit')));
      await tester.pump();
      expect(wentToPages, isEmpty);
      expect(
        find.byKey(const ValueKey('book_go_to_page_error')),
        findsOneWidget,
      );
      expect(find.text('Enter a page between 1 and 10.'), findsOneWidget);

      // Zero is also invalid.
      await tester.enterText(
        find.byKey(const ValueKey('book_go_to_page_field')),
        '0',
      );
      await tester.testTextInput.receiveAction(TextInputAction.go);
      await tester.pump();
      expect(wentToPages, isEmpty);
      expect(
        find.byKey(const ValueKey('book_go_to_page_error')),
        findsOneWidget,
      );

      // Valid page via Go button.
      await tester.enterText(
        find.byKey(const ValueKey('book_go_to_page_field')),
        '7',
      );
      await tester.pump();
      expect(find.byKey(const ValueKey('book_go_to_page_error')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('book_go_to_page_submit')));
      await tester.pump();
      expect(wentToPages, [7]);

      // Valid page via Enter / keyboard go action.
      await tester.enterText(
        find.byKey(const ValueKey('book_go_to_page_field')),
        '1',
      );
      await tester.testTextInput.receiveAction(TextInputAction.go);
      await tester.pump();
      expect(wentToPages, [7, 1]);
    });

    testWidgets('zero pages shows empty state', (tester) async {
      await pumpAt(tester, thumbnails(pageCount: 0), size: narrowViewport);
      expect(
        find.byKey(const ValueKey('book_page_thumbnails_empty')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('book_go_to_page_field')), findsNothing);
    });

    testBothViewports('meets the tap target guidelines', (tester, size) async {
      await pumpAt(tester, thumbnails(), size: size);
      await expectTapTargetGuidelines(tester);
    });
  });

  /// End-of-book panel (#4978): plain heading, optional Mark as finished action,
  /// Back to Books action, and clean composition with QuarkBookNextUp.
  group('QuarkBookEndPanel', () {
    final finishButton = find.byKey(const ValueKey('book_end_finish'));
    final backButton = find.byKey(const ValueKey('book_end_back'));

    testBothViewports(
      'renders both actions when unfinished and fires each once',
      (tester, size) async {
        final events = <String>[];
        await pumpAt(
          tester,
          SingleChildScrollView(
            child: QuarkBookEndPanel(
              finished: false,
              onMarkFinished: () => events.add('finish'),
              onBackToBooks: () => events.add('back'),
            ),
          ),
          size: size,
        );

        expect(find.text("You've reached the end"), findsOneWidget);
        expect(find.text('Mark as finished'), findsOneWidget);
        expect(find.text('Back to Books'), findsOneWidget);
        expect(finishButton, findsOneWidget);
        expect(backButton, findsOneWidget);

        await tester.tap(finishButton);
        await tester.tap(backButton);
        expect(events, ['finish', 'back']);
        expect(tester.takeException(), isNull);
      },
    );

    testBothViewports('hides Mark as finished when already finished', (
      tester,
      size,
    ) async {
      final events = <String>[];
      await pumpAt(
        tester,
        SingleChildScrollView(
          child: QuarkBookEndPanel(
            finished: true,
            onMarkFinished: () => events.add('finish'),
            onBackToBooks: () => events.add('back'),
          ),
        ),
        size: size,
      );

      expect(find.text("You've reached the end"), findsOneWidget);
      expect(finishButton, findsNothing);
      expect(find.text('Mark as finished'), findsNothing);
      expect(backButton, findsOneWidget);

      await tester.tap(backButton);
      expect(events, ['back']);
      expect(tester.takeException(), isNull);
    });

    testBothViewports(
      'composes cleanly with QuarkBookNextUp without duplicate heading',
      (tester, size) async {
        final events = <String>[];
        await pumpAt(
          tester,
          SingleChildScrollView(
            child: QuarkBookEndPanel(
              finished: false,
              onMarkFinished: () => events.add('finish'),
              onBackToBooks: () => events.add('back'),
              nextUp: QuarkBookNextUp(
                next: const BookItem(
                  id: 'b2',
                  title: 'The Two Towers',
                  author: 'J. R. R. Tolkien',
                ),
                series: 'The Lord of the Rings',
                showHeading: false,
                onOpen: (b) => events.add('next:${b.id}'),
              ),
            ),
          ),
          size: size,
        );

        expect(find.text("You've reached the end"), findsOneWidget);
        expect(find.text('The end'), findsNothing);
        expect(
          find.text('The next book in The Lord of the Rings is ready.'),
          findsOneWidget,
        );
        expect(find.text('Next: The Two Towers'), findsOneWidget);
        expect(finishButton, findsOneWidget);
        expect(backButton, findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('book_next_b2')));
        await tester.tap(finishButton);
        await tester.tap(backButton);
        expect(events, ['next:b2', 'finish', 'back']);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('disables buttons when callbacks are omitted', (tester) async {
      await pumpAt(
        tester,
        const SingleChildScrollView(child: QuarkBookEndPanel(finished: false)),
      );

      expect(tester.widget<ButtonStyleButton>(finishButton).onPressed, isNull);
      expect(tester.widget<ButtonStyleButton>(backButton).onPressed, isNull);
    });

    testWidgets('shows a QuarkLoader and disables finish while marking', (
      tester,
    ) async {
      var tapped = 0;
      await pumpAt(
        tester,
        SingleChildScrollView(
          child: QuarkBookEndPanel(
            finished: false,
            isMarkingFinished: true,
            onMarkFinished: () => tapped++,
            onBackToBooks: () {},
          ),
        ),
      );

      expect(find.byType(QuarkLoader), findsOneWidget);
      expect(tester.widget<ButtonStyleButton>(finishButton).onPressed, isNull);
      await tester.tap(finishButton);
      expect(tapped, 0);
    });
  });

  /// The end of a book with a next one: "The end", the series, the next
  /// book's cover, and one button that opens it.
  group('QuarkBookNextUp', () {
    testBothViewports('offers the next book and opens it on a tap', (
      tester,
      size,
    ) async {
      final opened = <String>[];
      final asked = <String>[];
      await pumpAt(
        tester,
        SingleChildScrollView(
          child: QuarkBookNextUp(
            next: const BookItem(
              id: 'b2',
              title: 'The Two Towers',
              author: 'J. R. R. Tolkien',
              hasCover: true,
            ),
            series: 'The Lord of the Rings',
            coverBuilder: (context, b) {
              asked.add(b.id);
              return const SizedBox.shrink();
            },
            onOpen: (b) => opened.add(b.id),
          ),
        ),
        size: size,
      );

      expect(find.text('The end'), findsOneWidget);
      expect(
        find.text('The next book in The Lord of the Rings is ready.'),
        findsOneWidget,
      );
      expect(find.text('Next: The Two Towers'), findsOneWidget);
      expect(asked, ['b2']);
      await tester.tap(find.byKey(const ValueKey('book_next_b2')));
      expect(opened, ['b2']);
      expect(tester.takeException(), isNull);
    });

    testWidgets('without a series name it still says what is next', (
      tester,
    ) async {
      await pumpAt(
        tester,
        SingleChildScrollView(
          child: QuarkBookNextUp(
            next: const BookItem(id: 'b3', title: 'Book three'),
            onOpen: (_) {},
          ),
        ),
      );
      expect(
        find.text('The next book in the series is ready.'),
        findsOneWidget,
      );
      expect(find.text('Next: Book three'), findsOneWidget);
    });

    testWidgets('omits the heading when composed inside an end panel', (
      tester,
    ) async {
      await pumpAt(
        tester,
        SingleChildScrollView(
          child: QuarkBookNextUp(
            next: const BookItem(id: 'b4', title: 'Book four'),
            series: 'Chronicles',
            showHeading: false,
            onOpen: (_) {},
          ),
        ),
      );
      expect(find.text('The end'), findsNothing);
      expect(
        find.text('The next book in Chronicles is ready.'),
        findsOneWidget,
      );
      expect(find.text('Next: Book four'), findsOneWidget);
    });
  });

  /// Verifies `QuarkBookView.highlightedRange` paints a search-match highlight on
  /// the matched text in both paged and scrolling reading modes (#4876).
  group('QuarkBookSearchHighlight', () {
    final blocks = [
      QuarkDocumentHeading(
        level: 1,
        runs: [const QuarkDocumentRun(text: 'Chapter One')],
        characters: 11,
      ),
      QuarkDocumentParagraph(
        runs: [
          const QuarkDocumentRun(
            text: 'He spoke of buried treasure hidden on the island.',
          ),
        ],
        characters: 49,
      ),
    ];

    final matchRange = BookLocatorRange(
      start: const BookLocator(chapter: 0, block: 1, offset: 19),
      end: const BookLocator(chapter: 0, block: 1, offset: 27),
    );

    for (final mode in BookReadingMode.values) {
      testWidgets('highlights active search match in ${mode.name} mode', (
        tester,
      ) async {
        await pumpAt(
          tester,
          QuarkBookView(
            chapterCount: 1,
            chapterBuilder: (_) => BookChapterLoaded(blocks),
            mode: mode,
            highlightedRange: matchRange,
          ),
        );
        await tester.pumpAndSettle();

        final painters = tester
            .widgetList<CustomPaint>(find.byType(CustomPaint))
            .map((w) => w.painter)
            .whereType<BookSliceHighlightPainter>()
            .toList();
        expect(painters, isNotEmpty);

        final matchingRects = [
          for (final painter in painters)
            if (painter.highlightedRange != null)
              ...painter.rectsForRange(painter.highlightedRange!),
        ];
        expect(matchingRects, isNotEmpty);
        expect(tester.takeException(), isNull);

        // Clearing highlightedRange removes the highlight.
        await pumpAt(
          tester,
          QuarkBookView(
            chapterCount: 1,
            chapterBuilder: (_) => BookChapterLoaded(blocks),
            mode: mode,
            highlightedRange: null,
          ),
        );
        await tester.pumpAndSettle();

        final clearedPainters = tester
            .widgetList<CustomPaint>(find.byType(CustomPaint))
            .map((w) => w.painter)
            .whereType<BookSliceHighlightPainter>()
            .toList();
        expect(
          clearedPainters.every((p) => p.highlightedRange == null),
          isTrue,
        );
      });
    }
  });

  /// In-book search results panel (#4876): chapter-grouped snippets with bold
  /// matches, loading, error, no-matches, pagination count ("200+ matches"),
  /// scroll-triggered loading, compact match-stepping bar, both viewports, and
  /// both themes.
  group('QuarkBookSearchResults', () {
    const sampleHits = [
      BookSearchHit(
        locator: BookLocator(chapter: 0, block: 1, offset: 12),
        length: 8,
        chapter: 'The Old Sea-dog',
        snippet: 'He spoke of treasure buried on the island.',
        matchStart: 12,
        matchEnd: 20,
      ),
      BookSearchHit(
        locator: BookLocator(chapter: 0, block: 4, offset: 4),
        length: 8,
        chapter: 'The Old Sea-dog',
        snippet: 'The treasure map lay folded in the chest.',
        matchStart: 4,
        matchEnd: 12,
      ),
      BookSearchHit(
        locator: BookLocator(chapter: 2, block: 0, offset: 0),
        length: 8,
        chapter: 'Black Dog',
        snippet: 'Treasure was all the crew spoke about.',
        matchStart: 0,
        matchEnd: 8,
      ),
    ];

    late List<String> queries;
    late List<String> submitted;
    late List<int> selected;
    late List<String> events;

    setUp(() {
      queries = [];
      submitted = [];
      selected = [];
      events = [];
    });

    Widget panel({
      bool isOpen = true,
      String query = 'treasure',
      List<BookSearchHit> results = sampleHits,
      bool hasSearched = true,
      bool isLoading = false,
      bool isLoadingMore = false,
      bool hasMore = false,
      String? error,
      int? activeIndex,
      VoidCallback? onLoadMore,
      VoidCallback? onRetry,
      VoidCallback? onPrevious,
      VoidCallback? onNext,
      VoidCallback? onReopen,
      VoidCallback? onDismissSearch,
    }) => QuarkBookSearchResults(
      isOpen: isOpen,
      page: const SizedBox.expand(key: ValueKey('book_page_placeholder')),
      query: query,
      results: results,
      hasSearched: hasSearched,
      isLoading: isLoading,
      isLoadingMore: isLoadingMore,
      hasMore: hasMore,
      error: error,
      activeIndex: activeIndex,
      onQueryChanged: queries.add,
      onQuerySubmitted: submitted.add,
      onSelect: selected.add,
      onLoadMore: onLoadMore,
      onRetry: onRetry,
      onClose: () => events.add('close'),
      onPrevious: onPrevious,
      onNext: onNext,
      onReopen: onReopen,
      onDismissSearch: onDismissSearch,
    );

    test('utf16OffsetForRune handles supplementary Unicode code points', () {
      // 😀 is 1 Unicode code point (rune) but 2 UTF-16 code units.
      const text = 'A😀BC';
      expect(BookSearchHit.utf16OffsetForRune(text, 0), 0);
      expect(BookSearchHit.utf16OffsetForRune(text, 1), 1);
      expect(BookSearchHit.utf16OffsetForRune(text, 2), 3);
      expect(BookSearchHit.utf16OffsetForRune(text, 3), 4);
      expect(BookSearchHit.utf16OffsetForRune(text, 99), 5);
    });

    testWidgets('shows a loader while initial results are loading', (
      tester,
    ) async {
      await pumpAt(
        tester,
        panel(results: const [], isLoading: true, hasSearched: false),
      );
      expect(find.byType(QuarkLoader), findsOneWidget);
      expect(find.byKey(const ValueKey('book_search_empty')), findsNothing);
      expect(find.byKey(const ValueKey('book_search_error')), findsNothing);
    });

    testWidgets('renders the error sentence and Retry callback', (
      tester,
    ) async {
      await pumpAt(
        tester,
        panel(
          results: const [],
          error: "Couldn't search this book.",
          onRetry: () => events.add('retry'),
        ),
      );
      expect(find.byKey(const ValueKey('book_search_error')), findsOneWidget);
      expect(find.text("Couldn't search this book."), findsOneWidget);
      expect(find.byType(QuarkLoader), findsNothing);

      await tester.tap(find.byKey(const ValueKey('book_search_retry')));
      await tester.pump();
      expect(events, ['retry']);
    });

    for (final (name, query, searched) in [
      ('no matches', 'telegraph', true),
      ('a query that is too short', 't', false),
    ]) {
      testLargeText('fits $name in a short window', (tester, size) async {
        await pumpAt(
          tester,
          panel(query: query, results: const [], hasSearched: searched),
          size: Size(size.width, 240),
        );
        expect(tester.takeException(), isNull);
      });
    }

    testBothViewports('shows the no-matches state cleanly', (
      tester,
      size,
    ) async {
      await pumpAt(
        tester,
        panel(query: 'telegraph', results: const [], hasSearched: true),
        size: size,
      );
      expect(find.byKey(const ValueKey('book_search_empty')), findsOneWidget);
      expect(find.text('No matches'), findsOneWidget);
      expect(find.byType(QuarkLoader), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('renders custom emptyMessage when provided', (tester) async {
      await pumpAt(
        tester,
        QuarkBookSearchResults(
          isOpen: true,
          page: const SizedBox.expand(key: ValueKey('book_page_placeholder')),
          query: 'treasure',
          results: const [],
          hasSearched: true,
          emptyMessage: 'This PDF has no searchable text',
          onQueryChanged: queries.add,
          onSelect: selected.add,
          onClose: () => events.add('close'),
        ),
      );
      expect(find.byKey(const ValueKey('book_search_empty')), findsOneWidget);
      expect(find.text('This PDF has no searchable text'), findsOneWidget);
    });

    testWidgets('shows short-query hint before minimum length', (tester) async {
      await pumpAt(
        tester,
        panel(query: 'a', results: const [], hasSearched: false),
      );
      expect(find.byKey(const ValueKey('book_search_hint')), findsOneWidget);
      expect(find.byKey(const ValueKey('book_search_empty')), findsNothing);
    });

    testBothViewports(
      'groups hits under chapter titles with bold matches and sheet vs side panel',
      (tester, size) async {
        await pumpAt(tester, panel(), size: size);
        expect(tester.takeException(), isNull);

        // Two chapter headings for three hits (first two share one chapter).
        expect(
          find.byKey(const ValueKey('book_search_chapter_0')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('book_search_chapter_1')),
          findsOneWidget,
        );
        expect(find.text('The Old Sea-dog'), findsOneWidget);
        expect(find.text('Black Dog'), findsOneWidget);
        expect(find.text('3 matches'), findsOneWidget);

        for (var i = 0; i < sampleHits.length; i++) {
          expect(find.byKey(ValueKey('book_search_result_$i')), findsOneWidget);
        }

        // Verify matched term is rendered in bold in the first snippet.
        final richText = tester.widget<Text>(
          find.descendant(
            of: find.byKey(const ValueKey('book_search_result_0')),
            matching: find.byType(Text),
          ),
        );
        final spans = (richText.textSpan! as TextSpan).children!
            .whereType<TextSpan>()
            .toList();
        final boldSpans = spans
            .where((s) => s.style?.fontWeight == FontWeight.w700)
            .toList();
        expect(boldSpans.map((s) => s.text), ['treasure']);

        // Narrow viewport places the panel below the page; wide places it beside.
        final pageRect = tester.getRect(
          find.byKey(const ValueKey('book_page_placeholder')),
        );
        final panelRect = tester.getRect(
          find.byKey(const ValueKey('book_search_panel')),
        );
        if (size == narrowViewport) {
          expect(panelRect.top, greaterThanOrEqualTo(pageRect.bottom - 1));
        } else {
          expect(panelRect.left, greaterThanOrEqualTo(pageRect.right - 1));
        }
      },
    );

    testWidgets('count reads "200+ matches" while hasMore is true', (
      tester,
    ) async {
      final twoHundred = [
        for (var i = 0; i < 200; i++)
          BookSearchHit(
            locator: BookLocator(chapter: 0, block: i, offset: 0),
            length: 4,
            chapter: 'Chapter 1',
            snippet: 'gold coin number $i',
            matchStart: 0,
            matchEnd: 4,
          ),
      ];
      await pumpAt(tester, panel(results: twoHundred, hasMore: true));
      expect(find.text('200+ matches'), findsOneWidget);
    });

    testWidgets('tapping a result reports its index and close calls onClose', (
      tester,
    ) async {
      await pumpAt(tester, panel());
      await tester.tap(find.byKey(const ValueKey('book_search_result_1')));
      await tester.pump();
      expect(selected, [1]);

      await tester.tap(find.byKey(const ValueKey('book_search_close')));
      await tester.pump();
      expect(events, ['close']);
    });

    testWidgets(
      'typing, submitting, and clearing the search field fire callbacks',
      (tester) async {
        await pumpAt(tester, panel(query: 'gold'));
        await tester.enterText(
          find.byKey(const ValueKey('book_search_field')),
          'silver',
        );
        await tester.testTextInput.receiveAction(TextInputAction.search);
        await tester.pump();
        expect(queries, ['silver']);
        expect(submitted, ['silver']);

        await tester.tap(find.byKey(const ValueKey('book_search_clear')));
        await tester.pump();
        expect(queries.last, '');
      },
    );

    testWidgets('scrolling to the bottom calls onLoadMore and shows loader', (
      tester,
    ) async {
      var loadMoreCalls = 0;
      final manyHits = [
        for (var i = 0; i < 30; i++)
          BookSearchHit(
            locator: BookLocator(chapter: 0, block: i, offset: 0),
            length: 4,
            chapter: 'Chapter 1',
            snippet: 'gold coin number $i in the long chest',
            matchStart: 0,
            matchEnd: 4,
          ),
      ];
      await pumpAt(
        tester,
        panel(
          results: manyHits,
          hasMore: true,
          onLoadMore: () => loadMoreCalls++,
        ),
      );
      await tester.drag(find.byType(ListView), const Offset(0, -3000));
      await tester.pump();
      expect(loadMoreCalls, greaterThan(0));

      await pumpAt(
        tester,
        panel(results: sampleHits, hasMore: true, isLoadingMore: true),
      );
      expect(
        find.byKey(const ValueKey('book_search_loading_more')),
        findsOneWidget,
      );
    });

    testBothViewports('closed panel with active match shows stepper bar', (
      tester,
      size,
    ) async {
      await pumpAt(
        tester,
        panel(
          isOpen: false,
          activeIndex: 1,
          onPrevious: () => events.add('prev'),
          onNext: () => events.add('next'),
          onReopen: () => events.add('reopen'),
          onDismissSearch: () => events.add('dismiss'),
        ),
        size: size,
      );
      expect(tester.takeException(), isNull);
      expect(find.byKey(const ValueKey('book_search_panel')), findsNothing);
      expect(find.byKey(const ValueKey('book_search_stepper')), findsOneWidget);
      expect(find.text('2 of 3'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('book_search_previous')));
      await tester.tap(find.byKey(const ValueKey('book_search_next')));
      await tester.tap(find.byKey(const ValueKey('book_search_reopen')));
      await tester.tap(find.byKey(const ValueKey('book_search_dismiss')));
      await tester.pump();
      expect(events, ['prev', 'next', 'reopen', 'dismiss']);
    });

    testBothViewports(
      'survives long chapter titles and snippets without overflow',
      (tester, size) async {
        final longHits = [
          for (var i = 0; i < 40; i++)
            BookSearchHit(
              locator: BookLocator(chapter: i % 5, block: i, offset: 0),
              length: 8,
              chapter: 'Chapter With A Very Long Title Repeated ' * 4,
              snippet: 'A very long snippet with treasure buried inside ' * 6,
              matchStart: 25,
              matchEnd: 33,
            ),
        ];
        await pumpAt(
          tester,
          panel(query: 'treasure ' * 8, results: longHits, hasMore: true),
          size: size,
        );
        expect(tester.takeException(), isNull);
      },
    );
  });
}
