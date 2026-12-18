import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// In-book search results panel (#4876): chapter-grouped snippets with bold
/// matches, loading, error, no-matches, pagination count ("200+ matches"),
/// scroll-triggered loading, compact match-stepping bar, both viewports, and
/// both themes.
void main() {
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

  testWidgets('renders the error sentence and Retry callback', (tester) async {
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

  testBothViewports('shows the no-matches state cleanly', (tester, size) async {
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

  for (final (label, brightness, tokens) in [
    ('dark', Brightness.dark, QuarkTokens.dark),
    ('light', Brightness.light, QuarkTokens.light),
  ]) {
    testWidgets('$label: colors come from the theme tokens', (tester) async {
      await pumpAt(
        tester,
        panel(
          isOpen: false,
          activeIndex: 0,
          onPrevious: () {},
          onNext: () {},
          onReopen: () {},
          onDismissSearch: () {},
        ),
        brightness: brightness,
      );
      expect(tester.takeException(), isNull);
      final material = tester.widget<Material>(
        find.byKey(const ValueKey('book_search_stepper')),
      );
      expect(material.color, tokens.card);
    });
  }

  testWidgets('every icon-only button carries a tooltip', (tester) async {
    await pumpAt(tester, panel());
    for (final button in tester.widgetList<IconButton>(
      find.byType(IconButton),
    )) {
      expect(button.tooltip, isNotNull);
    }

    await pumpAt(
      tester,
      panel(
        isOpen: false,
        activeIndex: 0,
        onPrevious: () {},
        onNext: () {},
        onReopen: () {},
        onDismissSearch: () {},
      ),
    );
    for (final button in tester.widgetList<IconButton>(
      find.byType(IconButton),
    )) {
      expect(button.tooltip, isNotNull);
    }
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
}
