// cspell:ignore loomings OEBPS

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

const _sentence =
    'It is a way I have of driving off the spleen and regulating the '
    'circulation. ';

/// A fake chapter: a heading and then [count] - 1 paragraphs.
List<QuarkDocumentBlock> _blocks(int chapter, {int count = 30}) => [
  QuarkDocumentHeading(
    level: 1,
    runs: [QuarkDocumentRun(text: 'Chapter ${chapter + 1}')],
    characters: 9,
  ),
  for (var n = 1; n < count; n++)
    QuarkDocumentParagraph(
      runs: [QuarkDocumentRun(text: 'C$chapter P$n. ${_sentence * 3}')],
      characters: 'C$chapter P$n. ${_sentence * 3}'.length,
    ),
];

BookChapter Function(int) _allLoaded({int count = 30}) =>
    (chapter) => BookChapterLoaded(_blocks(chapter, count: count));

Future<void> _pumpBook(
  WidgetTester tester,
  Size size, {
  BookChapter Function(int)? chapterBuilder,
  BookReadingMode mode = BookReadingMode.scrolling,
  int chapterCount = 3,
  BookReaderStyle style = BookReaderStyle.standard,
  QuarkBookViewController? controller,
  BookLocator? initialLocator,
  ValueChanged<BookLocator>? onLocatorChanged,
  VoidCallback? onReachedEnd,
  void Function(int first, int last)? onChaptersNeeded,
  ValueChanged<int>? onRetryChapter,
  ValueChanged<String>? onLinkTap,
  ValueChanged<QuarkDocumentLocator>? onLocatorTap,
  ValueChanged<QuarkDocumentLocator>? onNoteTap,
  ValueChanged<QuarkDocumentImage>? onImageTap,
  QuarkDocumentImageBuilder? imageBuilder,
  Widget? footer,
}) => pumpAt(
  tester,
  QuarkBookView(
    chapterCount: chapterCount,
    chapterBuilder: chapterBuilder ?? _allLoaded(),
    mode: mode,
    style: style,
    controller: controller,
    initialLocator: initialLocator,
    onLocatorChanged: onLocatorChanged,
    onReachedEnd: onReachedEnd,
    onChaptersNeeded: onChaptersNeeded,
    onRetryChapter: onRetryChapter,
    onLinkTap: onLinkTap,
    onLocatorTap: onLocatorTap,
    onNoteTap: onNoteTap,
    onImageTap: onImageTap,
    imageBuilder: imageBuilder,
    footer: footer,
  ),
  size: size,
);

/// The `(chapter, block)` of the block drawn across the top of the view.
(int, int)? _topBlock(WidgetTester tester) {
  final top = tester.getTopLeft(find.byType(QuarkBookView)).dy + 0.5;
  final frames = find.byWidgetPredicate(
    (widget) =>
        widget.key is ValueKey<String> &&
        (widget.key! as ValueKey<String>).value.startsWith('book_block_'),
  );
  for (final element in frames.evaluate()) {
    final key = element.widget.key! as ValueKey<String>;
    final rect = tester.getRect(find.byKey(key));
    if (rect.top <= top && top < rect.bottom) {
      final parts = key.value.split('_');
      return (int.parse(parts[2]), int.parse(parts[3]));
    }
  }
  return null;
}

double _viewTop(WidgetTester tester) =>
    tester.getTopLeft(find.byType(QuarkBookView)).dy;

/// Waits out the settle delay so the view reports and re-anchors.
Future<void> _settle(WidgetTester tester) async {
  await tester.pumpAndSettle();
  await tester.pump(QuarkBookView.settleDelay * 2);
  await tester.pump();
}

/// The scrolling book widget: lazy chapters, locators, jumps, and the reader's
/// style.
void main() {
  testBothViewports('draws the first chapter without overflow', (
    tester,
    size,
  ) async {
    await _pumpBook(tester, size);

    expect(find.text('Chapter 1'), findsOneWidget);
    expect(find.byKey(const ValueKey('book_block_0_0')), findsOneWidget);
    expect(_topBlock(tester), (0, 0));
    expect(tester.takeException(), isNull);
  });

  testLargeText('stays readable without overflow', (tester, size) async {
    final controller = QuarkBookViewController();
    await _pumpBook(tester, size, controller: controller);
    controller.jumpTo(const BookLocator(chapter: 1, block: 3));
    await tester.pump();
    await tester.pump();

    expect(_topBlock(tester), (1, 3));
    expect(tester.takeException(), isNull);
  });

  testLargeText('scales links and indents once with the text', (
    tester,
    size,
  ) async {
    final chapter = QuarkDocument.parse('''
{"type":"meta","version":1,"format":"epub"}
{"type":"paragraph","characters":12,"runs":[{"text":"Plain "},{"text":"linked","link":"https://example.com"}]}
{"type":"end","truncated":false,"words":2,"characters":12,"paragraphs":1,"warnings":[]}
''');
    await _pumpBook(
      tester,
      size,
      chapterCount: 1,
      chapterBuilder: (_) => BookChapterLoaded(chapter.blocks),
      style: const BookReaderStyle(paragraphIndent: 2),
      onLinkTap: (_) {},
    );

    // 20 px text at 200% on a 1.6 line height is a 64 px line; a link scaled
    // twice would be twice that.
    final link = tester.getSize(find.byKey(const ValueKey('book_link_0_0')));
    expect(link.height, lessThan(80));
    // The span scales the indent box by a transform, so measure on screen.
    final indent = tester.getRect(
      find
          .descendant(
            of: find.byKey(const ValueKey('book_block_0_0')),
            matching: find.byWidgetPredicate(
              (widget) => widget is SizedBox && (widget.width ?? 0) > 0,
            ),
          )
          .first,
    );
    expect(indent.width, moreOrLessEquals(80, epsilon: 1));
    expect(tester.takeException(), isNull);
  });

  testBothViewports('reports the block at the top after a scroll', (
    tester,
    size,
  ) async {
    final reported = <BookLocator>[];
    await _pumpBook(tester, size, onLocatorChanged: reported.add);

    await tester.drag(find.byType(QuarkBookView), const Offset(0, -1500));
    await tester.pumpAndSettle();
    final before = _topBlock(tester);
    await _settle(tester);

    // Settling re-anchors the view at that block without moving it.
    expect(_topBlock(tester), before);

    final top = _topBlock(tester)!;
    expect(reported, isNotEmpty);
    expect((reported.last.chapter, reported.last.block), top);
    expect(reported.last.block, greaterThan(0));
    expect(tester.takeException(), isNull);
  });

  testBothViewports('a jump lands its block at the top', (tester, size) async {
    final controller = QuarkBookViewController();
    final reported = <BookLocator>[];
    await _pumpBook(
      tester,
      size,
      controller: controller,
      onLocatorChanged: reported.add,
    );

    controller.jumpTo(const BookLocator(chapter: 2, block: 10));
    await tester.pump();
    await tester.pump();

    final block = find.byKey(const ValueKey('book_block_2_10'));
    expect(tester.getTopLeft(block).dy, moreOrLessEquals(_viewTop(tester)));
    expect(_topBlock(tester), (2, 10));

    // Blocks before the target are still there to scroll back to.
    await tester.drag(find.byType(QuarkBookView), const Offset(0, 300));
    await tester.pumpAndSettle();
    expect(_topBlock(tester)!.$2, lessThan(10));

    await _settle(tester);
    expect(reported.last.chapter, 2);
    expect(tester.takeException(), isNull);
  });

  testBothViewports('a jump with an offset lands partway into its block', (
    tester,
    size,
  ) async {
    final controller = QuarkBookViewController();
    await _pumpBook(tester, size, controller: controller);
    final characters = _blocks(1)[5].characters;

    controller.jumpTo(
      BookLocator(chapter: 1, block: 5, offset: characters ~/ 2),
    );
    await tester.pump();
    await tester.pump();

    final rect = tester.getRect(find.byKey(const ValueKey('book_block_1_5')));
    final top = _viewTop(tester);
    expect(rect.top, lessThan(top));
    expect((top - rect.top) / rect.height, closeTo(0.5, 0.05));
  });

  testBothViewports('a style change keeps the top paragraph in view', (
    tester,
    size,
  ) async {
    await _pumpBook(tester, size);
    await tester.drag(find.byType(QuarkBookView), const Offset(0, -2200));
    await _settle(tester);
    final before = _topBlock(tester)!;

    await _pumpBook(
      tester,
      size,
      style: BookReaderStyle.standard.copyWith(fontSize: 30, sideMargin: 8),
    );
    await tester.pump();

    expect(_topBlock(tester), before);

    await _pumpBook(
      tester,
      size,
      style: BookReaderStyle.standard.copyWith(fontSize: 14, lineHeight: 1.2),
    );
    await tester.pump();

    expect(_topBlock(tester), before);
    expect(tester.takeException(), isNull);
  });

  testBothViewports('a size change keeps the top paragraph in view', (
    tester,
    size,
  ) async {
    await _pumpBook(tester, size);
    await tester.drag(find.byType(QuarkBookView), const Offset(0, -1800));
    await _settle(tester);
    final before = _topBlock(tester)!;

    await _pumpBook(tester, Size(size.width * 0.7, size.height));
    await tester.pump();

    expect(_topBlock(tester), before);
  });

  testWidgets('opens at the initial locator', (tester) async {
    await _pumpBook(
      tester,
      wideViewport,
      initialLocator: const BookLocator(chapter: 1, block: 7),
    );
    await tester.pump();

    expect(_topBlock(tester), (1, 7));
  });

  testBothViewports('the footer follows the last chapter', (
    tester,
    size,
  ) async {
    await _pumpBook(
      tester,
      size,
      chapterCount: 2,
      chapterBuilder: _allLoaded(count: 3),
      initialLocator: const BookLocator(chapter: 1, block: 2),
      footer: const Text('What comes next', key: ValueKey('footer')),
    );
    await tester.pump();

    final footer = find.byKey(const ValueKey('footer'));
    expect(footer, findsOneWidget);
    expect(
      tester.getTopLeft(footer).dy,
      greaterThanOrEqualTo(
        tester.getBottomLeft(find.byKey(const ValueKey('book_block_1_2'))).dy,
      ),
    );
    expect(tester.takeException(), isNull);
  });

  testBothViewports(
    'reports reaching the end when scrolling to the last page',
    (tester, size) async {
      var reached = 0;
      await _pumpBook(
        tester,
        size,
        chapterCount: 2,
        chapterBuilder: _allLoaded(count: 15),
        onReachedEnd: () => reached++,
        footer: const SizedBox(height: 160, child: Text('End panel')),
      );

      // Scrolling partway through chapter 1 has not reached the end.
      await tester.drag(find.byType(QuarkBookView), const Offset(0, -400));
      await _settle(tester);
      expect(reached, 0);

      // Scrolling all the way to the footer reaches the end once.
      await tester.scrollUntilVisible(
        find.text('End panel'),
        600,
        scrollable: find.byType(Scrollable).first,
      );
      await _settle(tester);
      expect(reached, 1);

      // Settling again while still at the end does not double-fire.
      await tester.drag(find.byType(QuarkBookView), const Offset(0, -50));
      await _settle(tester);
      expect(reached, 1);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('asks for the chapters on and next to the screen', (
    tester,
  ) async {
    final controller = QuarkBookViewController();
    final needed = <(int, int)>[];
    await _pumpBook(
      tester,
      wideViewport,
      chapterCount: 6,
      controller: controller,
      onChaptersNeeded: (first, last) => needed.add((first, last)),
    );
    await tester.pump();
    expect(needed.last, (0, 1));

    controller.jumpTo(const BookLocator(chapter: 4, block: 2));
    await tester.pump();
    await tester.pump();
    expect(needed.last, (3, 5));
  });

  testWidgets('a released chapter keeps its room, so the text stays put', (
    tester,
  ) async {
    final controller = QuarkBookViewController();
    final released = <int>{};
    BookChapter chapter(int index) => released.contains(index)
        ? const BookChapterLoading()
        : BookChapterLoaded(_blocks(index, count: 6));
    Future<void> pump() => _pumpBook(
      tester,
      wideViewport,
      chapterCount: 4,
      chapterBuilder: chapter,
      controller: controller,
    );
    await pump();
    controller.jumpTo(const BookLocator(chapter: 3));
    await tester.pump();
    await tester.pump();

    // Hold a drag up into chapter 0, past chapters 1 and 2.
    final gesture = await tester.startGesture(
      tester.getCenter(find.byType(QuarkBookView)),
    );
    for (var i = 0; i < 40; i++) {
      await gesture.moveBy(const Offset(0, 100));
      await tester.pump();
      if (_topBlock(tester)?.$1 == 0) break;
    }
    final top = _topBlock(tester)!;
    expect(top.$1, 0);
    final key = ValueKey('book_block_${top.$1}_${top.$2}');
    final y = tester.getTopLeft(find.byKey(key)).dy;

    released.addAll([2, 3]);
    await pump();
    await tester.pump();

    expect(tester.getTopLeft(find.byKey(key)).dy, moreOrLessEquals(y));
    await gesture.up();
    await tester.pump(const Duration(seconds: 2));
  });

  testBothViewports('draws a loading and a failed chapter', (
    tester,
    size,
  ) async {
    final controller = QuarkBookViewController();
    final retried = <int>[];
    await _pumpBook(
      tester,
      size,
      controller: controller,
      chapterBuilder: (chapter) => switch (chapter) {
        0 => BookChapterLoaded(_blocks(0, count: 2)),
        1 => const BookChapterLoading(),
        _ => const BookChapterFailed("Couldn't load this chapter."),
      },
      onRetryChapter: retried.add,
    );
    expect(
      find.byKey(const ValueKey('book_chapter_placeholder_1')),
      findsOneWidget,
    );
    expect(find.byType(QuarkLoader), findsWidgets);

    controller.jumpTo(const BookLocator(chapter: 2));
    await tester.pump();
    await tester.pump();
    expect(find.text("Couldn't load this chapter."), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('book_chapter_retry_2')));
    expect(retried, [2]);
    expect(tester.takeException(), isNull);
  });

  testLargeText('a chapter that failed to load scrolls when it is tall', (
    tester,
    size,
  ) async {
    await _pumpBook(
      tester,
      size,
      chapterCount: 1,
      chapterBuilder: (_) => BookChapterFailed("Couldn't load this. " * 30),
      onRetryChapter: (_) {},
    );
    expect(tester.takeException(), isNull);
    final retry = find.byKey(const ValueKey('book_chapter_retry_0'));
    await tester.ensureVisible(retry);
    await tester.pumpAndSettle();
    expect(retry.hitTestable(), findsOneWidget);
  });

  testBothViewports('shows the book loading, failed, and empty', (
    tester,
    size,
  ) async {
    var retried = 0;
    await pumpAt(
      tester,
      QuarkBookView(
        chapterCount: 0,
        chapterBuilder: (_) => const BookChapterLoading(),
        isLoading: true,
      ),
      size: size,
    );
    expect(find.byType(QuarkLoader), findsOneWidget);

    await pumpAt(
      tester,
      QuarkBookView(
        chapterCount: 0,
        chapterBuilder: (_) => const BookChapterLoading(),
        error: "Couldn't open the book.",
        onRetry: () => retried++,
      ),
      size: size,
    );
    await tester.tap(find.byKey(const ValueKey('book_view_retry')));
    expect(retried, 1);

    await pumpAt(
      tester,
      QuarkBookView(
        chapterCount: 0,
        chapterBuilder: (_) => const BookChapterLoading(),
      ),
      size: size,
    );
    expect(find.text('This book has no pages to show'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('reports link, note, and picture taps', (tester) async {
    final links = <String>[];
    final locators = <QuarkDocumentLocator>[];
    final notes = <QuarkDocumentLocator>[];
    final images = <QuarkDocumentImage>[];
    final chapter = QuarkDocument.parse('''
{"type":"meta","version":1,"format":"epub"}
{"type":"paragraph","characters":40,"runs":[{"text":"See "},{"text":"the web","link":"https://example.com"},{"text":", "},{"text":"Loomings","locator":{"spine":1,"anchor":"loomings"}},{"text":" and a note"},{"text":"1","locator":{"spine":0,"anchor":"fn1"},"noteRef":true}]}
{"type":"image","part":"OEBPS/whale.png","alt":"A whale","width":600,"height":400}
{"type":"paragraph","quote":1,"characters":7,"runs":[{"text":"Quoted."}]}
{"type":"sceneBreak"}
{"type":"paragraph","note":"fn1","characters":8,"runs":[{"text":"The note","smallCaps":true}]}
{"type":"end","truncated":false,"words":10,"characters":55,"paragraphs":3,"warnings":[]}
''');
    await _pumpBook(
      tester,
      wideViewport,
      chapterCount: 1,
      chapterBuilder: (_) => BookChapterLoaded(chapter.blocks),
      onLinkTap: links.add,
      onLocatorTap: locators.add,
      onNoteTap: notes.add,
      onImageTap: images.add,
      imageBuilder: (context, image) => const ColoredBox(color: Colors.grey),
    );

    await tester.tap(find.byKey(const ValueKey('book_link_0_0')));
    await tester.tap(find.byKey(const ValueKey('book_link_0_1')));
    await tester.tap(find.byKey(const ValueKey('book_link_0_2')));
    await tester.tap(find.byKey(const ValueKey('book_block_0_1')));

    expect(links, ['https://example.com']);
    expect(locators, [
      const QuarkDocumentLocator(spine: 1, anchor: 'loomings'),
    ]);
    expect(notes, [const QuarkDocumentLocator(spine: 0, anchor: 'fn1')]);
    expect(images.single.part, 'OEBPS/whale.png');
    expect(find.text('*   *   *'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('colors come from the style, or the theme tokens', (
    tester,
  ) async {
    await _pumpBook(tester, wideViewport);
    final page = tester.widget<ColoredBox>(
      find
          .descendant(
            of: find.byType(QuarkBookView),
            matching: find.byType(ColoredBox),
          )
          .first,
    );
    expect(page.color, QuarkTokens.dark.background);

    const sepia = Color(0xFFF4ECD8);
    const ink = Color(0xFF3B2F2F);
    await _pumpBook(
      tester,
      wideViewport,
      style: const BookReaderStyle(pageColor: sepia, textColor: ink),
    );
    final styled = tester.widget<ColoredBox>(
      find
          .descendant(
            of: find.byType(QuarkBookView),
            matching: find.byType(ColoredBox),
          )
          .first,
    );
    expect(styled.color, sepia);
    final text = tester.widget<Text>(
      find
          .descendant(
            of: find.byKey(const ValueKey('book_block_0_1')),
            matching: find.byType(Text),
          )
          .first,
    );
    expect(text.textSpan?.style?.color, ink);
  });

  testWidgets('jumps without animating under reduced motion', (tester) async {
    final controller = QuarkBookViewController();
    await pumpAt(
      tester,
      MediaQuery(
        data: const MediaQueryData(disableAnimations: true),
        child: QuarkBookView(
          chapterCount: 3,
          chapterBuilder: _allLoaded(),
          mode: BookReadingMode.scrolling,
          controller: controller,
        ),
      ),
    );

    controller.jumpTo(const BookLocator(chapter: 1, block: 4));
    await tester.pump();
    await tester.pump();

    expect(_topBlock(tester), (1, 4));
    expect(tester.hasRunningAnimations, isFalse);
  });

  testWidgets(
    'caps the text column on a wide screen and fills a phone (#4856)',
    (tester) async {
      double paragraphWidth() => tester
          .getSize(
            find
                .descendant(
                  of: find.byKey(const ValueKey('book_block_0_1')),
                  matching: find.byType(Text),
                )
                .first,
          )
          .width;

      // 1280-wide desktop at default size: capped around 70 characters.
      await _pumpBook(tester, wideViewport);
      final wideDefault = paragraphWidth();
      expect(
        wideDefault,
        moreOrLessEquals(
          QuarkBookView.maxLineWidthFor(BookReaderStyle.standard),
          epsilon: 1,
        ),
      );
      expect(wideDefault, lessThan(wideViewport.width * 0.65));

      // Wider side margins tighten the column on desktop too.
      await _pumpBook(
        tester,
        wideViewport,
        style: BookReaderStyle.standard.copyWith(sideMargin: 48),
      );
      expect(paragraphWidth(), lessThan(wideDefault));

      // Larger font size scales the ~70-character cap up proportionally.
      await _pumpBook(
        tester,
        wideViewport,
        style: BookReaderStyle.standard.copyWith(fontSize: 32),
      );
      expect(paragraphWidth(), greaterThan(wideDefault));

      // 360-wide phone at default size: fills the width minus both side margins.
      await _pumpBook(tester, narrowViewport);
      expect(
        paragraphWidth(),
        moreOrLessEquals(
          narrowViewport.width - BookReaderStyle.standard.sideMargin * 2,
          epsilon: 1,
        ),
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('applies every layout property from BookReaderStyle (#4856)', (
    tester,
  ) async {
    const custom = BookReaderStyle(
      lineHeight: 2.0,
      sideMargin: 40,
      paragraphSpacing: 0,
      paragraphIndent: 1.5,
      textAlign: BookTextAlign.justify,
      letterSpacing: 1.2,
      wordSpacing: 3.5,
    );
    await _pumpBook(tester, narrowViewport, style: custom);

    final blockFinder = find.byKey(const ValueKey('book_block_0_1'));
    final text = tester.widget<Text>(
      find.descendant(of: blockFinder, matching: find.byType(Text)).first,
    );
    expect(text.textAlign, TextAlign.justify);
    expect(text.textSpan?.style?.height, 2.0);
    expect(text.textSpan?.style?.letterSpacing, 1.2);
    expect(text.textSpan?.style?.wordSpacing, 3.5);
    expect(
      tester
          .getSize(
            find.descendant(of: blockFinder, matching: find.byType(Text)).first,
          )
          .width,
      moreOrLessEquals(narrowViewport.width - 80, epsilon: 1),
    );

    // Indented mode adds a first-line indent box of 1.5 * fontSize = 30px.
    final indent = tester.getRect(
      find
          .descendant(
            of: blockFinder,
            matching: find.byWidgetPredicate(
              (widget) => widget is SizedBox && (widget.width ?? 0) > 0,
            ),
          )
          .first,
    );
    expect(indent.width, moreOrLessEquals(30, epsilon: 1));
    expect(tester.takeException(), isNull);
  });

  testBothViewports(
    'keeps the reader place across every layout change (#4856)',
    (tester, size) async {
      await _pumpBook(tester, size);
      await tester.drag(find.byType(QuarkBookView), const Offset(0, -2000));
      await _settle(tester);
      final before = _topBlock(tester)!;

      final styles = [
        BookReaderStyle.standard.copyWith(lineHeight: 2.0),
        BookReaderStyle.standard.copyWith(sideMargin: 48),
        BookReaderStyle.standard.copyWith(
          paragraphSpacing: 0,
          paragraphIndent: 1.5,
        ),
        BookReaderStyle.standard.copyWith(textAlign: BookTextAlign.justify),
        BookReaderStyle.standard.copyWith(letterSpacing: 2.4),
        BookReaderStyle.standard.copyWith(wordSpacing: 6.0),
        BookReaderStyle.standard,
      ];
      for (final style in styles) {
        await _pumpBook(tester, size, style: style);
        await tester.pump();
        expect(_topBlock(tester), before);
      }
      expect(tester.takeException(), isNull);
    },
  );
}
