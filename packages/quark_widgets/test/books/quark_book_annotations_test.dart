import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:quark_widgets/src/books/quark_book_view/book_selectable_slice.dart';

import '../support/pump.dart';

void main() {
  /// Bookmarks, highlights, notes, and the highlight edit menu inside
  /// `QuarkBookView` (#4870): paged and scrolling modes, page-break highlights,
  /// bookmark ribbons, margin note markers, and 360dp menu containment.
  group('QuarkBookAnnotations', () {
    const longParagraph =
        'Call me Ishmael. Some years ago, never mind how long precisely, having '
        'little or no money in my purse, and nothing particular to interest me on '
        'shore, I thought I would sail about a little and see the watery part of '
        'the world. Whenever I find myself growing grim about the mouth, whenever '
        'it is a damp, drizzly November in my soul, I account it high time to get '
        'to sea as soon as I can.';

    List<QuarkDocumentBlock> multiPageBlocks() => [
      const QuarkDocumentHeading(
        level: 1,
        runs: [QuarkDocumentRun(text: 'Chapter 1')],
        characters: 9,
      ),
      for (var i = 1; i <= 14; i++)
        QuarkDocumentParagraph(
          runs: [QuarkDocumentRun(text: 'Paragraph $i. $longParagraph')],
          characters: 13 + longParagraph.length,
        ),
    ];

    /// Returns the non-empty highlight rects painted for [highlightId] inside every
    /// `BookSliceHighlightPainter` matching [ancestor].
    List<Rect> paintedRectsForHighlight(
      WidgetTester tester,
      Finder ancestor,
      String highlightId,
    ) {
      final rects = <Rect>[];
      final paints = tester.widgetList<CustomPaint>(
        find.descendant(of: ancestor, matching: find.byType(CustomPaint)),
      );
      for (final cp in paints) {
        final painter = cp.painter;
        if (painter is! BookSliceHighlightPainter) continue;
        for (final h in painter.highlights) {
          if (h.id == highlightId) {
            rects.addAll(painter.rectsForRange(h.range));
          }
        }
      }
      return rects;
    }

    /// Returns the center of [word] inside the first `RichText` matching [finder].
    Offset wordCenterIn(WidgetTester tester, Finder finder, String word) {
      final paragraph = tester
          .renderObjectList<RenderParagraph>(
            find.descendant(of: finder, matching: find.byType(RichText)),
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

    testWidgets(
      'a highlight spanning a page break is drawn on both pages in paged mode',
      (tester) async {
        final blocks = multiPageBlocks();
        final controller = QuarkBookViewController();
        final visibleRanges = <BookLocatorRange>[];

        // First render page 0 to discover the exact locator where page 1 starts.
        await pumpAt(
          tester,
          MediaQuery(
            data: const MediaQueryData(disableAnimations: true),
            child: QuarkBookView(
              chapterCount: 1,
              chapterBuilder: (_) => BookChapterLoaded(blocks),
              controller: controller,
              onVisibleRangeChanged: visibleRanges.add,
            ),
          ),
          size: narrowViewport,
        );
        await tester.pumpAndSettle();
        expect(visibleRanges, isNotEmpty);
        final page0Range = visibleRanges.last;

        // Build a highlight that starts on page 0 and runs past page 0's end onto
        // page 1 (across the page break).
        final spanStart = BookLocator(
          chapter: 0,
          block: page0Range.end.block > 0 ? page0Range.end.block - 1 : 1,
          offset: 0,
        );
        final spanEnd = BookLocator(
          chapter: 0,
          block: page0Range.end.block + 1,
          offset: 40,
        );
        final highlight = BookHighlight(
          id: 'hl-break',
          range: BookLocatorRange(start: spanStart, end: spanEnd),
          color: BookHighlightColor.yellow,
          text: 'Cross-page passage',
        );

        await pumpAt(
          tester,
          MediaQuery(
            data: const MediaQueryData(disableAnimations: true),
            child: QuarkBookView(
              chapterCount: 1,
              chapterBuilder: (_) => BookChapterLoaded(blocks),
              controller: controller,
              highlights: [highlight],
            ),
          ),
          size: narrowViewport,
        );
        await tester.pumpAndSettle();

        // Page 0 must paint highlight rects for the first half of the passage.
        final page0Rects = paintedRectsForHighlight(
          tester,
          find.byKey(const ValueKey('book_page_0')),
          'hl-break',
        );
        expect(
          page0Rects,
          isNotEmpty,
          reason: 'Highlight must be drawn on the page before the break',
        );

        // Turn to page 1: page 1 must paint highlight rects for the continuation.
        controller.nextPage();
        await tester.pumpAndSettle();
        final page1Rects = paintedRectsForHighlight(
          tester,
          find.byKey(const ValueKey('book_page_0')),
          'hl-break',
        );
        expect(
          page1Rects,
          isNotEmpty,
          reason: 'Highlight must also be drawn on the page after the break',
        );
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'a highlight spanning a two-page spread is drawn on both book_page_0 and book_page_1 simultaneously',
      (tester) async {
        final blocks = multiPageBlocks();
        final highlight = BookHighlight(
          id: 'hl-spread',
          range: BookLocatorRange(
            start: const BookLocator(chapter: 0, block: 1, offset: 0),
            end: const BookLocator(chapter: 0, block: 12, offset: 30),
          ),
          color: BookHighlightColor.green,
          text: 'Spread passage',
        );

        await pumpAt(
          tester,
          QuarkBookView(
            chapterCount: 1,
            chapterBuilder: (_) => BookChapterLoaded(blocks),
            highlights: [highlight],
          ),
          size: wideViewport,
        );
        await tester.pumpAndSettle();

        final leftRects = paintedRectsForHighlight(
          tester,
          find.byKey(const ValueKey('book_page_0')),
          'hl-spread',
        );
        final rightRects = paintedRectsForHighlight(
          tester,
          find.byKey(const ValueKey('book_page_1')),
          'hl-spread',
        );
        expect(leftRects, isNotEmpty);
        expect(rightRects, isNotEmpty);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'bookmark ribbon shows only on the bookmarked page in paged mode',
      (tester) async {
        final blocks = multiPageBlocks();
        final controller = QuarkBookViewController();

        await pumpAt(
          tester,
          MediaQuery(
            data: const MediaQueryData(disableAnimations: true),
            child: QuarkBookView(
              chapterCount: 1,
              chapterBuilder: (_) => BookChapterLoaded(blocks),
              controller: controller,
              bookmarks: const [BookLocator(chapter: 0, block: 0, offset: 0)],
            ),
          ),
          size: narrowViewport,
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('book_bookmark_ribbon')),
          findsOneWidget,
        );
        expect(find.bySemanticsLabel('Bookmarked page'), findsOneWidget);

        // Turn to page 1: ribbon disappears on a page without a bookmark.
        controller.nextPage();
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('book_bookmark_ribbon')),
          findsNothing,
        );

        // Turn back to page 0: ribbon returns.
        controller.previousPage();
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('book_bookmark_ribbon')),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'scrolling mode draws highlights, bookmark ribbon, and note margin marker at any text size',
      (tester) async {
        final blocks = multiPageBlocks();
        final noteTaps = <BookHighlight>[];
        final highlight = BookHighlight(
          id: 'hl-scroll',
          range: BookLocatorRange(
            start: const BookLocator(chapter: 0, block: 1, offset: 14),
            end: const BookLocator(chapter: 0, block: 1, offset: 30),
          ),
          color: BookHighlightColor.blue,
          note: 'Remember this line',
          text: 'Call me Ishmael.',
        );

        for (final fontSize in [18.0, 32.0]) {
          await pumpAt(
            tester,
            QuarkBookView(
              mode: BookReadingMode.scrolling,
              chapterCount: 1,
              chapterBuilder: (_) => BookChapterLoaded(blocks),
              style: BookReaderStyle(fontSize: fontSize),
              highlights: [highlight],
              bookmarks: const [BookLocator(chapter: 0, block: 0, offset: 0)],
              onHighlightNoteTap: noteTaps.add,
            ),
            size: narrowViewport,
          );
          await tester.pumpAndSettle();

          expect(
            paintedRectsForHighlight(
              tester,
              find.byType(QuarkBookView),
              'hl-scroll',
            ),
            isNotEmpty,
            reason: 'Highlight must paint in scrolling mode at $fontSize pt',
          );
          expect(
            find.byKey(const ValueKey('book_bookmark_ribbon')),
            findsOneWidget,
          );
          final marker = find.byKey(
            const ValueKey('book_note_marker_hl-scroll'),
          );
          expect(marker, findsOneWidget);
          expect(tester.takeException(), isNull);
        }

        await tester.tap(
          find.byKey(const ValueKey('book_note_marker_hl-scroll')),
        );
        await tester.pump();
        expect(noteTaps, [highlight]);
      },
    );

    testWidgets(
      'tapping a highlight opens the edit menu inside a 360dp screen without turning pages',
      (tester) async {
        final blocks = multiPageBlocks();
        final locators = <BookLocator>[];
        final recolored = <BookHighlightColor>[];
        final events = <String>[];

        final highlight = BookHighlight(
          id: 'hl-tap',
          range: BookLocatorRange(
            start: const BookLocator(chapter: 0, block: 1, offset: 0),
            end: const BookLocator(chapter: 0, block: 1, offset: 32),
          ),
          color: BookHighlightColor.yellow,
          text: 'Paragraph 1. Call me Ishmael.',
        );

        await pumpAt(
          tester,
          MediaQuery(
            data: const MediaQueryData(disableAnimations: true),
            child: QuarkBookView(
              chapterCount: 1,
              chapterBuilder: (_) => BookChapterLoaded(blocks),
              highlights: [highlight],
              onLocatorChanged: locators.add,
              onHighlightColorChanged: (_, color) => recolored.add(color),
              onHighlightNoteTap: (_) => events.add('note'),
              onHighlightCopy: (_) => events.add('copy'),
              onHighlightRemove: (_) => events.add('remove'),
            ),
          ),
          size: narrowViewport,
        );
        await tester.pumpAndSettle();

        final target = wordCenterIn(
          tester,
          find.byKey(const ValueKey('book_block_0_1')),
          'Ishmael',
        );
        await tester.tapAt(target);
        await tester.pumpAndSettle();

        expect(
          locators,
          isEmpty,
          reason: 'Tapping a highlight must not turn the page',
        );
        final menuFinder = find.byKey(const ValueKey('book_highlight_menu'));
        expect(menuFinder, findsOneWidget);

        final menuRect = tester.getRect(menuFinder);
        expect(menuRect.left, greaterThanOrEqualTo(0));
        expect(menuRect.right, lessThanOrEqualTo(narrowViewport.width));
        expect(menuRect.top, greaterThanOrEqualTo(0));
        expect(menuRect.bottom, lessThanOrEqualTo(narrowViewport.height));
        expect(tester.takeException(), isNull);

        // Recolor keeps menu open; Remove closes it and fires callback.
        await tester.tap(
          find.byKey(const ValueKey('book_highlight_color_pink')),
        );
        await tester.pumpAndSettle();
        expect(recolored, [BookHighlightColor.pink]);
        expect(menuFinder, findsOneWidget);

        await tester.tap(
          find.byKey(const ValueKey('book_highlight_action_remove')),
        );
        await tester.pumpAndSettle();
        expect(events, ['remove']);
        expect(menuFinder, findsNothing);
      },
    );
  });

  /// Floating highlight edit menu (`QuarkBookHighlightMenu`, #4870): four color
  /// swatches plus Note, Copy, and Remove, staying inside the viewport at 360dp.
  group('QuarkBookHighlightMenu', () {
    testWidgets('emits every documented key and fires each callback once', (
      tester,
    ) async {
      final colors = <BookHighlightColor>[];
      final events = <String>[];
      await pumpAt(
        tester,
        Center(
          child: QuarkBookHighlightMenu(
            selectedColor: BookHighlightColor.yellow,
            onColorSelected: colors.add,
            onNote: () => events.add('note'),
            onCopy: () => events.add('copy'),
            onRemove: () => events.add('remove'),
          ),
        ),
      );

      expect(find.byKey(const ValueKey('book_highlight_menu')), findsOneWidget);
      expect(find.byIcon(QuarkIcons.check), findsOneWidget);

      for (final color in BookHighlightColor.values) {
        final key = ValueKey('book_highlight_color_${color.name}');
        expect(find.byKey(key), findsOneWidget);
        await tester.tap(find.byKey(key));
        await tester.pump();
      }
      expect(colors, BookHighlightColor.values);

      for (final id in ['note', 'copy', 'remove']) {
        final key = ValueKey('book_highlight_action_$id');
        expect(find.byKey(key), findsOneWidget);
        await tester.tap(find.byKey(key));
        await tester.pump();
      }
      expect(events, ['note', 'copy', 'remove']);
    });

    testBothViewports(
      'stays inside viewport for edge anchors without overflow',
      (tester, size) async {
        final anchors = [
          const Rect.fromLTWH(8, 8, 90, 22),
          Rect.fromLTWH(size.width - 98, 8, 90, 22),
          Rect.fromLTWH(8, size.height - 40, 90, 22),
          Rect.fromLTWH(size.width - 98, size.height - 40, 90, 22),
        ];
        for (final anchor in anchors) {
          await pumpAt(
            tester,
            Stack(
              fit: StackFit.expand,
              children: [
                QuarkBookHighlightMenu(
                  selectedColor: BookHighlightColor.blue,
                  anchorRect: anchor,
                  onColorSelected: (_) {},
                  onNote: () {},
                  onCopy: () {},
                  onRemove: () {},
                ),
              ],
            ),
            size: size,
          );

          expect(tester.takeException(), isNull);
          final rect = tester.getRect(
            find.byKey(const ValueKey('book_highlight_menu')),
          );
          expect(rect.left, greaterThanOrEqualTo(0));
          expect(rect.right, lessThanOrEqualTo(size.width));
          expect(rect.top, greaterThanOrEqualTo(0));
          expect(rect.bottom, lessThanOrEqualTo(size.height));
          expect(rect.overlaps(anchor), isFalse);
        }
      },
    );

    for (final (label, brightness, tokens) in [
      ('dark', Brightness.dark, QuarkTokens.dark),
      ('light', Brightness.light, QuarkTokens.light),
    ]) {
      testWidgets('$label: surface uses theme tokens', (tester) async {
        await pumpAt(
          tester,
          Center(
            child: QuarkBookHighlightMenu(
              selectedColor: BookHighlightColor.pink,
              onColorSelected: (_) {},
              onNote: () {},
              onCopy: () {},
              onRemove: () {},
            ),
          ),
          brightness: brightness,
        );
        expect(tester.takeException(), isNull);
        final material = tester.widget<Material>(
          find.byKey(const ValueKey('book_highlight_menu')),
        );
        expect(material.color, tokens.card);
      });
    }

    testWidgets('every color swatch carries a semantic label and tooltip', (
      tester,
    ) async {
      await pumpAt(
        tester,
        Center(
          child: QuarkBookHighlightMenu(
            selectedColor: BookHighlightColor.green,
            onColorSelected: (_) {},
            onNote: () {},
            onCopy: () {},
            onRemove: () {},
          ),
        ),
      );
      for (final color in BookHighlightColor.values) {
        expect(find.byTooltip(color.label), findsOneWidget);
        expect(
          find.bySemanticsLabel('${color.label} highlight'),
          findsOneWidget,
        );
      }
    });
  });
}
