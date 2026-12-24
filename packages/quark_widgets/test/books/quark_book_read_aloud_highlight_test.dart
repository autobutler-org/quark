import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// Live word and sentence highlights and auto-follow in [QuarkBookView]
/// (#4912): repaint-only highlight updates, sentence-only fallback when word
/// range is null, and auto-follow in paged and scrolling modes honoring
/// reduced motion.
void main() {
  List<QuarkDocumentBlock> makeLongChapter(int paragraphCount) => [
    for (var i = 0; i < paragraphCount; i++)
      QuarkDocumentParagraph(
        runs: [
          QuarkDocumentRun(
            text:
                'Paragraph $i tells of a long voyage across a calm grey sea '
                'with steady wind filling every sail from morning until night.',
          ),
        ],
      ),
  ];

  testWidgets(
    'paints sentence and word highlights and supports sentence-only fallback',
    (tester) async {
      final highlight = ValueNotifier<BookReadAloudHighlight?>(null);
      addTearDown(highlight.dispose);

      final blocks = makeLongChapter(2);
      var buildCount = 0;

      await pumpAt(
        tester,
        Builder(
          builder: (context) {
            buildCount++;
            return QuarkBookView(
              chapterCount: 1,
              chapterBuilder: (_) => BookChapterLoaded(blocks),
              readAloudHighlight: highlight,
            );
          },
        ),
        size: narrowViewport,
      );
      await tester.pumpAndSettle();
      final buildsAfterMount = buildCount;

      // Sentence + word highlight updates through the repaint listenable without
      // rebuilding QuarkBookView.
      final sentenceRange = BookLocatorRange(
        start: const BookLocator(chapter: 0, block: 0, offset: 0),
        end: const BookLocator(chapter: 0, block: 0, offset: 40),
      );
      final wordRange = BookLocatorRange(
        start: const BookLocator(chapter: 0, block: 0, offset: 12),
        end: const BookLocator(chapter: 0, block: 0, offset: 17),
      );
      highlight.value = BookReadAloudHighlight(
        sentenceRange: sentenceRange,
        wordRange: wordRange,
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(buildCount, buildsAfterMount);

      // Sentence-only fallback (wordRange == null) also repaints cleanly.
      highlight.value = BookReadAloudHighlight(sentenceRange: sentenceRange);
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(buildCount, buildsAfterMount);
    },
  );

  testWidgets(
    'ensureLocatorVisible turns pages in paged mode under reduced motion',
    (tester) async {
      final controller = QuarkBookViewController();
      final blocks = makeLongChapter(30);
      BookLocator? reported;

      await pumpAt(
        tester,
        MediaQuery(
          data: const MediaQueryData(
            size: narrowViewport,
            disableAnimations: true,
          ),
          child: QuarkBookView(
            chapterCount: 1,
            chapterBuilder: (_) => BookChapterLoaded(blocks),
            mode: BookReadingMode.paged,
            controller: controller,
            onLocatorChanged: (loc) => reported = loc,
          ),
        ),
        size: narrowViewport,
      );
      await tester.pumpAndSettle();

      const farLocator = BookLocator(chapter: 0, block: 20, offset: 0);
      controller.ensureLocatorVisible(farLocator, reducedMotion: true);
      await tester.pumpAndSettle();
      expect(reported, isNotNull);
      expect(reported!.block, greaterThan(0));
    },
  );

  testWidgets('ensureLocatorVisible scrolls cleanly in scrolling mode', (
    tester,
  ) async {
    final controller = QuarkBookViewController();
    final blocks = makeLongChapter(30);

    await pumpAt(
      tester,
      QuarkBookView(
        chapterCount: 1,
        chapterBuilder: (_) => BookChapterLoaded(blocks),
        mode: BookReadingMode.scrolling,
        controller: controller,
      ),
      size: narrowViewport,
    );
    await tester.pumpAndSettle();

    controller.ensureLocatorVisible(
      const BookLocator(chapter: 0, block: 18, offset: 0),
      reducedMotion: true,
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.textContaining('Paragraph 18'), findsOneWidget);
  });
}
