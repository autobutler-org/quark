// cspell:ignore Loomings Manhattoes Queequeg

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

void main() {
  /// Text selection inside `QuarkBookView` (#4866): press-and-hold word
  /// selection, handle drags across paragraphs and pages, mouse drag selection,
  /// floating menu containment, and page-turn tap suppression.
  group('QuarkBookSelection', () {
    const p1 =
        'Call me Ishmael. Some years ago, never mind how long precisely, having '
        'little or no money in my purse, I thought I would sail about a little.';
    const p2 =
        'Whenever I find myself growing grim about the mouth, I account it high '
        'time to get to sea as soon as I can.';
    const p3 =
        'There now is your insular city of the Manhattoes, belted round by '
        'wharves as Indian isles by coral reefs.';

    List<QuarkDocumentBlock> twoParagraphChapter() => const [
      QuarkDocumentHeading(
        level: 1,
        runs: [QuarkDocumentRun(text: 'Loomings')],
        characters: 8,
      ),
      QuarkDocumentParagraph(
        runs: [QuarkDocumentRun(text: p1)],
        characters: 141,
      ),
      QuarkDocumentParagraph(
        runs: [QuarkDocumentRun(text: p2)],
        characters: 108,
      ),
      QuarkDocumentParagraph(
        runs: [QuarkDocumentRun(text: p3)],
        characters: 105,
      ),
    ];

    List<QuarkDocumentBlock> multiPageChapter() => [
      const QuarkDocumentHeading(
        level: 1,
        runs: [QuarkDocumentRun(text: 'Chapter 1')],
        characters: 9,
      ),
      for (var i = 1; i <= 18; i++)
        QuarkDocumentParagraph(
          runs: [
            QuarkDocumentRun(
              text:
                  'Paragraph $i begins with distinctive words for selection testing '
                  'across multiple pages in the reader. $p1',
            ),
          ],
          characters: 102 + p1.length,
        ),
    ];

    /// Finds the screen center of [word] inside the `DocumentRunText` of [blockKey].
    Offset centerOfWordInBlock(
      WidgetTester tester,
      ValueKey<String> blockKey,
      String word,
    ) {
      final blockFinder = find.byKey(blockKey);
      expect(blockFinder, findsOneWidget);
      final paragraph = tester
          .renderObjectList<RenderParagraph>(
            find.descendant(of: blockFinder, matching: find.byType(RichText)),
          )
          .first;
      final plain = paragraph.text.toPlainText();
      final index = plain.indexOf(word);
      expect(
        index,
        greaterThanOrEqualTo(0),
        reason: 'Expected "$word" inside "$plain"',
      );
      final boxes = paragraph.getBoxesForSelection(
        TextSelection(baseOffset: index, extentOffset: index + word.length),
      );
      expect(boxes, isNotEmpty);
      final box = boxes.first;
      return paragraph.localToGlobal(
        Offset((box.left + box.right) / 2, (box.top + box.bottom) / 2),
      );
    }

    List<BookSelectionAction> menuActions(
      BookSelection selection,
      List<String> tapped,
    ) => [
      BookSelectionAction(
        id: 'copy',
        label: 'Copy',
        icon: QuarkIcons.content_copy,
        onPressed: () => tapped.add('copy:${selection.text}'),
      ),
      BookSelectionAction(
        id: 'search_web',
        label: 'Search the web',
        icon: QuarkIcons.search,
        onPressed: () => tapped.add('search_web:${selection.text}'),
      ),
      BookSelectionAction(
        id: 'share',
        label: 'Share',
        icon: QuarkIcons.share_outlined,
        onPressed: () => tapped.add('share:${selection.text}'),
      ),
    ];

    testBothViewports(
      'press and hold selects a word, handle drag extends across two paragraphs, and menu stays inside screen without covering selection',
      (tester, size) async {
        final selections = <BookSelection?>[];
        final tapped = <String>[];

        await pumpAt(
          tester,
          QuarkBookView(
            chapterCount: 1,
            chapterBuilder: (_) => BookChapterLoaded(twoParagraphChapter()),
            onSelectionChanged: selections.add,
            selectionActionsBuilder: (sel) => menuActions(sel, tapped),
          ),
          size: size,
        );
        await tester.pumpAndSettle();

        // 1. Press and hold "Ishmael" in block 1 (paragraph 1).
        final ishmaelCenter = centerOfWordInBlock(
          tester,
          const ValueKey('book_block_0_1'),
          'Ishmael',
        );
        await tester.longPressAt(ishmaelCenter);
        await tester.pumpAndSettle();

        expect(selections, isNotEmpty);
        final wordSelection = selections.last;
        expect(wordSelection, isNotNull);
        expect(wordSelection!.text, 'Ishmael');
        expect(
          wordSelection.range,
          BookLocatorRange(
            start: const BookLocator(chapter: 0, block: 1, offset: 8),
            end: const BookLocator(chapter: 0, block: 1, offset: 15),
          ),
        );

        // Menu appears inside viewport and never covers the selected word.
        final menuFinder = find.byKey(const ValueKey('book_selection_menu'));
        expect(menuFinder, findsOneWidget);
        final menuRect = tester.getRect(menuFinder);
        expect(menuRect.left, greaterThanOrEqualTo(0));
        expect(menuRect.right, lessThanOrEqualTo(size.width));
        expect(menuRect.top, greaterThanOrEqualTo(0));
        expect(menuRect.bottom, lessThanOrEqualTo(size.height));
        expect(menuRect.contains(ishmaelCenter), isFalse);

        // 2. Drag the end handle into paragraph 2 ("growing").
        final endHandle = find.byKey(
          const ValueKey('book_selection_handle_end'),
        );
        expect(endHandle, findsOneWidget);
        final growingCenter = centerOfWordInBlock(
          tester,
          const ValueKey('book_block_0_2'),
          'growing',
        );
        final handleCenter = tester.getCenter(endHandle);
        final gesture = await tester.startGesture(handleCenter);
        await tester.pump();
        await gesture.moveTo(growingCenter + const Offset(0, 10));
        await tester.pump();
        await gesture.up();
        await tester.pumpAndSettle();

        final extended = selections.last;
        expect(extended, isNotNull);
        expect(
          extended!.range.start,
          const BookLocator(chapter: 0, block: 1, offset: 8),
        );
        expect(extended.range.end.chapter, 0);
        expect(extended.range.end.block, 2);
        expect(extended.range.end.offset, greaterThan(0));
        expect(extended.text, startsWith('Ishmael.'));
        expect(extended.text, contains('\n\n'));
        expect(extended.text, contains('Whenever I find myself'));

        // Menu reappears inside the screen after handle release.
        expect(menuFinder, findsOneWidget);
        final menuAfterExtend = tester.getRect(menuFinder);
        expect(menuAfterExtend.left, greaterThanOrEqualTo(0));
        expect(menuAfterExtend.right, lessThanOrEqualTo(size.width));
        expect(menuAfterExtend.top, greaterThanOrEqualTo(0));
        expect(menuAfterExtend.bottom, lessThanOrEqualTo(size.height));
        expect(tester.takeException(), isNull);
      },
    );

    testBothViewports('mouse drag selects text across two paragraphs', (
      tester,
      size,
    ) async {
      final selections = <BookSelection?>[];
      await pumpAt(
        tester,
        QuarkBookView(
          chapterCount: 1,
          chapterBuilder: (_) => BookChapterLoaded(twoParagraphChapter()),
          onSelectionChanged: selections.add,
          selectionActionsBuilder: (sel) => menuActions(sel, []),
        ),
        size: size,
      );
      await tester.pumpAndSettle();

      final startPoint = centerOfWordInBlock(
        tester,
        const ValueKey('book_block_0_1'),
        'Ishmael',
      );
      final endPoint = centerOfWordInBlock(
        tester,
        const ValueKey('book_block_0_2'),
        'mouth',
      );

      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: startPoint);
      await mouse.down(startPoint);
      await tester.pump();
      await mouse.moveTo(endPoint);
      await tester.pump();
      await mouse.up();
      await tester.pumpAndSettle();

      expect(selections, isNotEmpty);
      final sel = selections.last;
      expect(sel, isNotNull);
      expect(sel!.range.start.block, 1);
      expect(sel.range.end.block, 2);
      expect(sel.text, contains('\n\n'));
      expect(sel.text, contains('Whenever I find myself growing grim'));
      expect(find.byKey(const ValueKey('book_selection_menu')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testBothViewports(
      'tapping a page-turn area with a selection active clears it instead of turning',
      (tester, size) async {
        final selections = <BookSelection?>[];
        final locators = <BookLocator>[];

        await pumpAt(
          tester,
          MediaQuery(
            data: const MediaQueryData(disableAnimations: true),
            child: QuarkBookView(
              chapterCount: 1,
              chapterBuilder: (_) => BookChapterLoaded(multiPageChapter()),
              onSelectionChanged: selections.add,
              onLocatorChanged: locators.add,
              selectionActionsBuilder: (sel) => menuActions(sel, []),
            ),
          ),
          size: size,
        );
        await tester.pumpAndSettle();

        // Select a word on page 0.
        final wordPos = centerOfWordInBlock(
          tester,
          const ValueKey('book_block_0_1'),
          'distinctive',
        );
        await tester.longPressAt(wordPos);
        await tester.pumpAndSettle();
        expect(selections.last?.text, 'distinctive');
        expect(
          find.byKey(const ValueKey('book_selection_menu')),
          findsOneWidget,
        );

        // Tap right third (page-turn forward area): must clear selection and NOT
        // turn the page.
        final viewRect = tester.getRect(find.byType(QuarkBookView));
        await tester.tapAt(Offset(viewRect.right - 16, viewRect.bottom - 40));
        await tester.pumpAndSettle();

        expect(selections.last, isNull);
        expect(find.byKey(const ValueKey('book_selection_menu')), findsNothing);
        expect(
          locators,
          isEmpty,
          reason: 'First tap outside must clear selection instead of turning',
        );

        // A second tap on the right third (no selection active) turns the page.
        await tester.tapAt(Offset(viewRect.right - 16, viewRect.bottom - 40));
        await tester.pumpAndSettle();
        expect(locators, hasLength(1));
        expect(locators.last.block, greaterThan(0));
      },
    );

    testWidgets(
      'dragging the end handle to the right edge in paged mode turns and extends selection onto the next page',
      (tester) async {
        final selections = <BookSelection?>[];
        final locators = <BookLocator>[];

        await pumpAt(
          tester,
          MediaQuery(
            data: const MediaQueryData(disableAnimations: true),
            child: QuarkBookView(
              chapterCount: 1,
              chapterBuilder: (_) => BookChapterLoaded(multiPageChapter()),
              onSelectionChanged: selections.add,
              onLocatorChanged: locators.add,
              selectionActionsBuilder: (sel) => menuActions(sel, []),
            ),
          ),
          size: narrowViewport,
        );
        await tester.pumpAndSettle();

        // Select a word in block 1 on page 0.
        final wordPos = centerOfWordInBlock(
          tester,
          const ValueKey('book_block_0_1'),
          'distinctive',
        );
        await tester.longPressAt(wordPos);
        await tester.pumpAndSettle();
        final initialStart = selections.last!.range.start;
        expect(initialStart.block, 1);

        // Drag the end handle to the right edge and hold past the edge-turn delay.
        final endHandle = find.byKey(
          const ValueKey('book_selection_handle_end'),
        );
        final gesture = await tester.startGesture(tester.getCenter(endHandle));
        await tester.pump();
        await gesture.moveTo(Offset(narrowViewport.width - 8, 220));
        await tester.pump(const Duration(milliseconds: 450));
        await tester.pump();
        await gesture.up();
        await tester.pumpAndSettle();

        expect(
          locators,
          isNotEmpty,
          reason: 'Holding handle at right edge must turn to the next page',
        );
        final extended = selections.last;
        expect(extended, isNotNull);
        expect(
          extended!.range.start,
          initialStart,
          reason: 'Start locator from page 0 must be preserved across the turn',
        );
        expect(
          extended.range.end.compareTo(locators.last),
          greaterThan(0),
          reason: 'End locator must extend onto the newly shown page',
        );
        expect(extended.text, startsWith('distinctive'));
        expect(extended.text.length, greaterThan(200));
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('selection works in scrolling mode and controller clears it', (
      tester,
    ) async {
      final selections = <BookSelection?>[];
      final controller = QuarkBookViewController();

      await pumpAt(
        tester,
        QuarkBookView(
          mode: BookReadingMode.scrolling,
          chapterCount: 1,
          chapterBuilder: (_) => BookChapterLoaded(twoParagraphChapter()),
          controller: controller,
          onSelectionChanged: selections.add,
          selectionActionsBuilder: (sel) => menuActions(sel, []),
        ),
        size: narrowViewport,
      );
      await tester.pumpAndSettle();

      final wordPos = centerOfWordInBlock(
        tester,
        const ValueKey('book_block_0_1'),
        'Ishmael',
      );
      await tester.longPressAt(wordPos);
      await tester.pumpAndSettle();

      expect(controller.selection?.text, 'Ishmael');
      expect(find.byKey(const ValueKey('book_selection_menu')), findsOneWidget);

      controller.clearSelection();
      await tester.pumpAndSettle();
      expect(controller.selection, isNull);
      expect(selections.last, isNull);
      expect(find.byKey(const ValueKey('book_selection_menu')), findsNothing);
    });

    testWidgets(
      'locator offsets stay exact with first-line indent and inline links',
      (tester) async {
        final selections = <BookSelection?>[];
        final chapter = QuarkDocument.parse('''
{"type":"meta","version":1,"format":"epub"}
{"type":"paragraph","characters":34,"runs":[{"text":"Read "},{"text":"chapter two","link":"https://example.com"},{"text":" carefully now."}]}
{"type":"end","truncated":false,"words":5,"characters":34,"paragraphs":1,"warnings":[]}
''');

        await pumpAt(
          tester,
          QuarkBookView(
            chapterCount: 1,
            chapterBuilder: (_) => BookChapterLoaded(chapter.blocks),
            style: const BookReaderStyle(paragraphIndent: 2),
            onSelectionChanged: selections.add,
          ),
          size: narrowViewport,
        );
        await tester.pumpAndSettle();

        final wordPos = centerOfWordInBlock(
          tester,
          const ValueKey('book_block_0_0'),
          'carefully',
        );
        await tester.longPressAt(wordPos);
        await tester.pumpAndSettle();

        expect(selections.last, isNotNull);
        expect(selections.last!.text, 'carefully');
        // "Read " (5) + "chapter two" (11) + " " (1) = 17; "carefully" is 9 chars.
        expect(
          selections.last!.range,
          BookLocatorRange(
            start: const BookLocator(chapter: 0, block: 0, offset: 17),
            end: const BookLocator(chapter: 0, block: 0, offset: 26),
          ),
        );
      },
    );
  });

  /// Floating selection menu (#4866): action list, viewport containment, never
  /// covering the selection, reader palette tokens, and tap targets.
  group('QuarkBookSelectionMenu', () {
    List<BookSelectionAction> standardActions(List<String> tapped) => [
      BookSelectionAction(
        id: 'copy',
        label: 'Copy',
        icon: QuarkIcons.content_copy,
        onPressed: () => tapped.add('copy'),
      ),
      BookSelectionAction(
        id: 'search_web',
        label: 'Search the web',
        icon: QuarkIcons.search,
        onPressed: () => tapped.add('search_web'),
      ),
      BookSelectionAction(
        id: 'share',
        label: 'Share',
        icon: QuarkIcons.share_outlined,
        onPressed: () => tapped.add('share'),
      ),
    ];

    testBothViewports('renders actions and fires each callback', (
      tester,
      size,
    ) async {
      final tapped = <String>[];
      await pumpAt(
        tester,
        Center(child: QuarkBookSelectionMenu(actions: standardActions(tapped))),
        size: size,
      );

      expect(find.byKey(const ValueKey('book_selection_menu')), findsOneWidget);
      await expectTapTargetGuidelines(tester);

      for (final id in ['copy', 'search_web', 'share']) {
        await tester.tap(find.byKey(ValueKey('book_selection_action_$id')));
        await tester.pump();
      }
      expect(tapped, ['copy', 'search_web', 'share']);
      expect(tester.takeException(), isNull);
    });

    testWidgets('empty actions list draws nothing', (tester) async {
      await pumpAt(tester, const QuarkBookSelectionMenu(actions: []));
      expect(find.byKey(const ValueKey('book_selection_menu')), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testBothViewports(
      'stays inside the screen and never covers the selection near every edge',
      (tester, size) async {
        final cases = <Rect>[
          // Mid-screen selection: menu goes above.
          Rect.fromLTWH(size.width * 0.3, size.height * 0.45, 110, 28),
          // Top-left selection: menu flips below and clamps inside left edge.
          const Rect.fromLTWH(4, 6, 90, 28),
          // Top-right selection: menu flips below and clamps inside right edge.
          Rect.fromLTWH(size.width - 84, 8, 80, 28),
          // Bottom-right selection: menu goes above and clamps inside right edge.
          Rect.fromLTWH(size.width - 96, size.height - 44, 92, 28),
        ];

        for (final selectionRect in cases) {
          await pumpAt(
            tester,
            SizedBox.expand(
              child: QuarkBookSelectionMenu(
                selectionRect: selectionRect,
                actions: standardActions([]),
              ),
            ),
            size: size,
          );

          final menuRect = tester.getRect(
            find.byKey(const ValueKey('book_selection_menu')),
          );
          expect(
            menuRect.left,
            greaterThanOrEqualTo(0),
            reason: 'menu must stay inside left edge for $selectionRect',
          );
          expect(
            menuRect.right,
            lessThanOrEqualTo(size.width),
            reason: 'menu must stay inside right edge for $selectionRect',
          );
          expect(
            menuRect.top,
            greaterThanOrEqualTo(0),
            reason: 'menu must stay inside top edge for $selectionRect',
          );
          expect(
            menuRect.bottom,
            lessThanOrEqualTo(size.height),
            reason: 'menu must stay inside bottom edge for $selectionRect',
          );
          expect(
            menuRect.overlaps(selectionRect),
            isFalse,
            reason: 'menu $menuRect must never cover selection $selectionRect',
          );
          expect(tester.takeException(), isNull);
        }
      },
    );

    testWidgets('wraps a long list of actions inside a 360px viewport', (
      tester,
    ) async {
      final many = [
        for (final (id, label) in const [
          ('copy', 'Copy'),
          ('highlight', 'Highlight'),
          ('note', 'Note'),
          ('lookup', 'Look up'),
          ('search_book', 'Search in book'),
          ('search_web', 'Search the web'),
          ('share', 'Share'),
        ])
          BookSelectionAction(
            id: id,
            label: label,
            icon: QuarkIcons.search,
            onPressed: () {},
          ),
      ];

      const selectionRect = Rect.fromLTWH(20, 280, 140, 28);
      await pumpAt(
        tester,
        SizedBox.expand(
          child: QuarkBookSelectionMenu(
            selectionRect: selectionRect,
            actions: many,
          ),
        ),
        size: narrowViewport,
      );

      final menuRect = tester.getRect(
        find.byKey(const ValueKey('book_selection_menu')),
      );
      expect(menuRect.left, greaterThanOrEqualTo(0));
      expect(menuRect.right, lessThanOrEqualTo(narrowViewport.width));
      expect(menuRect.top, greaterThanOrEqualTo(0));
      expect(menuRect.bottom, lessThanOrEqualTo(narrowViewport.height));
      expect(menuRect.overlaps(selectionRect), isFalse);
      expect(tester.takeException(), isNull);
    });

    testLargeText('holds together at 200% text scale', (tester, size) async {
      await pumpAt(
        tester,
        Center(child: QuarkBookSelectionMenu(actions: standardActions([]))),
        size: size,
      );
      await expectHoldsTogether(tester, size);
    });

    testWidgets('uses reader palette tokens when themed or passed a palette', (
      tester,
    ) async {
      final sepia = QuarkReaderPalettes.standard.sepia;
      final expectedCard = sepia.tokensOver(QuarkTokens.light).card;

      await pumpAt(
        tester,
        Center(
          child: QuarkBookSelectionMenu(
            palette: sepia,
            actions: standardActions([]),
          ),
        ),
        brightness: Brightness.light,
      );

      final material = tester.widget<Material>(
        find.byKey(const ValueKey('book_selection_menu')),
      );
      expect(material.color, expectedCard);
    });
  });

  /// Tests for [QuarkBookLookupSheet]: compact and expanded senses, inflected
  /// form subtitle, language switching, missing-pack admin vs. member states,
  /// not-found and error states, reader themes, and viewport/text-scale bounds.
  group('QuarkBookLookupSheet', () {
    late List<String> events;

    setUp(() => events = []);

    const sampleEntries = [
      BookLookupEntryItem(
        pos: 'verb',
        senses: [
          BookLookupSenseItem(
            gloss: 'To move swiftly on foot, faster than a walk.',
            example: 'He ran across the deck before the squall struck.',
            synonyms: ['sprint', 'dash'],
          ),
          BookLookupSenseItem(
            gloss: 'To operate or function, as a machine or program.',
          ),
          BookLookupSenseItem(
            gloss: 'To manage or direct an organization or activity.',
          ),
          BookLookupSenseItem(
            gloss: 'To extend or continue in a given direction.',
          ),
        ],
      ),
      BookLookupEntryItem(
        pos: 'noun',
        senses: [BookLookupSenseItem(gloss: 'An act or instance of running.')],
      ),
    ];

    const sampleAttribution = BookLookupAttributionItem(
      source: 'Wiktionary',
      license: 'CC-BY-SA 4.0',
      licenseUrl: 'https://creativecommons.org/licenses/by-sa/4.0/',
    );

    Widget sheet({
      String query = 'running',
      String word = 'run',
      String? matchedFrom = 'running',
      String? ipa = '/ɹʌn/',
      List<BookLookupEntryItem> entries = sampleEntries,
      BookLookupAttributionItem? attribution = sampleAttribution,
      List<BookLookupLanguageOption> languages = const [],
      String? activeLanguageCode = 'en',
      String languageName = 'English',
      bool isLoading = false,
      bool packMissing = false,
      String missingPackInstructions = '',
      bool notFound = false,
      String? error,
      bool expanded = false,
      BookReaderStyle style = BookReaderStyle.standard,
      bool showOpenSettings = false,
      bool showRetry = false,
    }) => Align(
      alignment: Alignment.bottomCenter,
      child: QuarkBookLookupSheet(
        query: query,
        word: word,
        matchedFrom: matchedFrom,
        ipa: ipa,
        entries: entries,
        attribution: attribution,
        languages: languages,
        activeLanguageCode: activeLanguageCode,
        languageName: languageName,
        isLoading: isLoading,
        packMissing: packMissing,
        missingPackInstructions: missingPackInstructions,
        notFound: notFound,
        error: error,
        expanded: expanded,
        style: style,
        onClose: () => events.add('close'),
        onToggleExpanded: () => events.add('toggleExpanded'),
        onSelectLanguage: (code) => events.add('lang:$code'),
        onSearchInBook: () => events.add('searchBook'),
        onSearchWeb: () => events.add('searchWeb'),
        onOpenSettings: showOpenSettings
            ? () => events.add('openSettings')
            : null,
        onRetry: showRetry ? () => events.add('retry') : null,
      ),
    );

    final sheetFinder = find.byKey(const ValueKey('book_lookup_sheet'));

    testBothViewports(
      'shows compact definition with headword, IPA, inflection subtitle, and 3 senses',
      (tester, size) async {
        await pumpAt(tester, sheet(), size: size);

        expect(sheetFinder, findsOneWidget);
        expect(find.text('run'), findsOneWidget);
        expect(find.text('/ɹʌn/'), findsOneWidget);
        expect(find.text('Form of run (from "running")'), findsOneWidget);
        expect(find.text('verb'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('book_lookup_sense_0_0')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('book_lookup_sense_0_2')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('book_lookup_sense_0_3')),
          findsNothing,
        );
        expect(find.text('More (5 senses)'), findsOneWidget);
        expect(find.text('Wiktionary · CC-BY-SA 4.0'), findsNothing);

        final rect = tester.getRect(sheetFinder);
        expect(
          rect.height,
          lessThanOrEqualTo(
            size.height * QuarkBookLookupSheet.defaultMaxHeightFactor + 0.5,
          ),
        );
        if (size == wideViewport) {
          expect(rect.width, lessThanOrEqualTo(QuarkBookLookupSheet.maxWidth));
        }
        expect(tester.takeException(), isNull);
      },
    );

    testBothViewports(
      'expanded state shows remaining senses, examples, synonyms, and attribution',
      (tester, size) async {
        await pumpAt(tester, sheet(expanded: true), size: size);

        expect(
          find.byKey(const ValueKey('book_lookup_sense_0_3')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('book_lookup_sense_1_0')),
          findsOneWidget,
        );
        expect(find.textContaining('squall struck'), findsOneWidget);
        expect(find.text('Synonyms: sprint, dash'), findsOneWidget);
        expect(find.text('Wiktionary · CC-BY-SA 4.0'), findsOneWidget);
        expect(find.text('Less'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testBothViewports(
      'shows plain missing-dictionary state with admin Open Settings button',
      (tester, size) async {
        await pumpAt(
          tester,
          sheet(
            word: '',
            matchedFrom: null,
            entries: const [],
            packMissing: true,
            missingPackInstructions:
                'Install English in Settings > Maintenance > Keep it running.',
            showOpenSettings: true,
          ),
          size: size,
        );

        expect(
          find.text('No English dictionary installed yet.'),
          findsOneWidget,
        );
        expect(
          find.textContaining('Settings > Maintenance > Keep it running'),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('book_lookup_open_settings')),
          findsOneWidget,
        );
        await tester.tap(
          find.byKey(const ValueKey('book_lookup_open_settings')),
        );
        expect(events, contains('openSettings'));
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('hides Open Settings for non-admin missing-dictionary state', (
      tester,
    ) async {
      await pumpAt(
        tester,
        sheet(
          word: '',
          matchedFrom: null,
          entries: const [],
          packMissing: true,
          missingPackInstructions:
              'Ask your Quark admin to add English in Settings > Maintenance.',
          showOpenSettings: false,
        ),
      );

      expect(find.text('No English dictionary installed yet.'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('book_lookup_open_settings')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('book_lookup_search_web')),
        findsOneWidget,
      );
    });

    testBothViewports('shows not-found state cleanly', (tester, size) async {
      await pumpAt(
        tester,
        sheet(
          query: 'Queequeg',
          word: '',
          matchedFrom: null,
          entries: const [],
          notFound: true,
        ),
        size: size,
      );

      expect(find.text('No entry for "Queequeg" in English.'), findsOneWidget);
      expect(find.byKey(const ValueKey('book_lookup_more')), findsNothing);
      expect(
        find.byKey(const ValueKey('book_lookup_search_book')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('book_lookup_search_web')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      'wires close, language switch, more, search, and retry callbacks',
      (tester) async {
        await pumpAt(
          tester,
          sheet(
            languages: const [
              BookLookupLanguageOption(code: 'en', label: 'EN'),
              BookLookupLanguageOption(code: 'es', label: 'ES'),
            ],
          ),
        );

        await tester.tap(find.byKey(const ValueKey('book_lookup_lang_es')));
        await tester.tap(find.byKey(const ValueKey('book_lookup_more')));
        await tester.tap(find.byKey(const ValueKey('book_lookup_search_book')));
        await tester.tap(find.byKey(const ValueKey('book_lookup_search_web')));
        await tester.tap(find.byKey(const ValueKey('book_lookup_close')));

        expect(events, [
          'lang:es',
          'toggleExpanded',
          'searchBook',
          'searchWeb',
          'close',
        ]);
      },
    );

    testWidgets('shows error message and Try again button', (tester) async {
      await pumpAt(
        tester,
        sheet(
          entries: const [],
          error:
              "You're offline. Connect to your Quark to look up \"running\".",
          showRetry: true,
        ),
      );

      expect(find.textContaining("You're offline"), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('book_lookup_retry')));
      expect(events, ['retry']);
    });

    testWidgets('honors sepia and dark reader styles', (tester) async {
      const sepia = Color(0xFFF4E6C9);
      const ink = Color(0xFF4A3520);
      await pumpAt(
        tester,
        sheet(
          style: BookReaderStyle.standard.copyWith(
            pageColor: sepia,
            textColor: ink,
          ),
        ),
      );

      final material = tester.widget<Material>(sheetFinder);
      expect(material.color, sepia);
    });

    testLargeText('leaves room for the definition while not expanded', (
      tester,
      size,
    ) async {
      await pumpAt(tester, sheet(), size: size);
      expect(tester.takeException(), isNull);
      expect(tester.getRect(sheetFinder).top, greaterThan(0));
    });

    testLargeText('survives 200% text scale without overflow', (
      tester,
      size,
    ) async {
      await pumpAt(tester, sheet(expanded: true), size: size);
      expect(tester.takeException(), isNull);
    });
  });
}
