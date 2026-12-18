// cspell:ignore Loomings Manhattoes

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

const _p1 =
    'Call me Ishmael. Some years ago, never mind how long precisely, having '
    'little or no money in my purse, I thought I would sail about a little.';
const _p2 =
    'Whenever I find myself growing grim about the mouth, I account it high '
    'time to get to sea as soon as I can.';
const _p3 =
    'There now is your insular city of the Manhattoes, belted round by '
    'wharves as Indian isles by coral reefs.';

List<QuarkDocumentBlock> _twoParagraphChapter() => const [
  QuarkDocumentHeading(
    level: 1,
    runs: [QuarkDocumentRun(text: 'Loomings')],
    characters: 8,
  ),
  QuarkDocumentParagraph(runs: [QuarkDocumentRun(text: _p1)], characters: 141),
  QuarkDocumentParagraph(runs: [QuarkDocumentRun(text: _p2)], characters: 108),
  QuarkDocumentParagraph(runs: [QuarkDocumentRun(text: _p3)], characters: 105),
];

List<QuarkDocumentBlock> _multiPageChapter() => [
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
              'across multiple pages in the reader. $_p1',
        ),
      ],
      characters: 102 + _p1.length,
    ),
];

/// Finds the screen center of [word] inside the `DocumentRunText` of [blockKey].
Offset _centerOfWordInBlock(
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

List<BookSelectionAction> _menuActions(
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

/// Text selection inside `QuarkBookView` (#4866): press-and-hold word
/// selection, handle drags across paragraphs and pages, mouse drag selection,
/// floating menu containment, and page-turn tap suppression.
void main() {
  testBothViewports(
    'press and hold selects a word, handle drag extends across two paragraphs, and menu stays inside screen without covering selection',
    (tester, size) async {
      final selections = <BookSelection?>[];
      final tapped = <String>[];

      await pumpAt(
        tester,
        QuarkBookView(
          chapterCount: 1,
          chapterBuilder: (_) => BookChapterLoaded(_twoParagraphChapter()),
          onSelectionChanged: selections.add,
          selectionActionsBuilder: (sel) => _menuActions(sel, tapped),
        ),
        size: size,
      );
      await tester.pumpAndSettle();

      // 1. Press and hold "Ishmael" in block 1 (paragraph 1).
      final ishmaelCenter = _centerOfWordInBlock(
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
      final endHandle = find.byKey(const ValueKey('book_selection_handle_end'));
      expect(endHandle, findsOneWidget);
      final growingCenter = _centerOfWordInBlock(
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
        chapterBuilder: (_) => BookChapterLoaded(_twoParagraphChapter()),
        onSelectionChanged: selections.add,
        selectionActionsBuilder: (sel) => _menuActions(sel, []),
      ),
      size: size,
    );
    await tester.pumpAndSettle();

    final startPoint = _centerOfWordInBlock(
      tester,
      const ValueKey('book_block_0_1'),
      'Ishmael',
    );
    final endPoint = _centerOfWordInBlock(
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
            chapterBuilder: (_) => BookChapterLoaded(_multiPageChapter()),
            onSelectionChanged: selections.add,
            onLocatorChanged: locators.add,
            selectionActionsBuilder: (sel) => _menuActions(sel, []),
          ),
        ),
        size: size,
      );
      await tester.pumpAndSettle();

      // Select a word on page 0.
      final wordPos = _centerOfWordInBlock(
        tester,
        const ValueKey('book_block_0_1'),
        'distinctive',
      );
      await tester.longPressAt(wordPos);
      await tester.pumpAndSettle();
      expect(selections.last?.text, 'distinctive');
      expect(find.byKey(const ValueKey('book_selection_menu')), findsOneWidget);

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
            chapterBuilder: (_) => BookChapterLoaded(_multiPageChapter()),
            onSelectionChanged: selections.add,
            onLocatorChanged: locators.add,
            selectionActionsBuilder: (sel) => _menuActions(sel, []),
          ),
        ),
        size: narrowViewport,
      );
      await tester.pumpAndSettle();

      // Select a word in block 1 on page 0.
      final wordPos = _centerOfWordInBlock(
        tester,
        const ValueKey('book_block_0_1'),
        'distinctive',
      );
      await tester.longPressAt(wordPos);
      await tester.pumpAndSettle();
      final initialStart = selections.last!.range.start;
      expect(initialStart.block, 1);

      // Drag the end handle to the right edge and hold past the edge-turn delay.
      final endHandle = find.byKey(const ValueKey('book_selection_handle_end'));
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
        chapterBuilder: (_) => BookChapterLoaded(_twoParagraphChapter()),
        controller: controller,
        onSelectionChanged: selections.add,
        selectionActionsBuilder: (sel) => _menuActions(sel, []),
      ),
      size: narrowViewport,
    );
    await tester.pumpAndSettle();

    final wordPos = _centerOfWordInBlock(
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

      final wordPos = _centerOfWordInBlock(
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
}
