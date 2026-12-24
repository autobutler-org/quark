// cspell:ignore derstanding Dclo
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:quark_widgets/src/books/book_document_text_style.dart';
import 'package:quark_widgets/src/books/quark_book_view/book_chapter_paginator.dart';
import 'package:quark_widgets/src/books/quark_book_view/book_hyphenation_runs.dart';
import 'package:quark_widgets/src/books/quark_book_view/book_page.dart';
import 'package:quark_widgets/src/books/quark_book_view/book_selection_text.dart';

import '../support/pump.dart';

/// Deterministic test hyphenator breaking specific long English words at known
/// syllable boundaries so layout, pagination, and selection tests stay exact.
BookHyphenator _fakeHyphenator() {
  const dictionary = <String, List<int>>{
    'understanding': [2, 5, 10],
    'internationalization': [2, 5, 7, 11, 13, 16],
    'encyclopedia': [2, 4, 7, 9],
    'extraordinary': [2, 5, 7, 9],
    'circumstances': [3, 6, 10],
  };

  final wordPattern = RegExp(r'[A-Za-z]+');
  return BookHyphenator(
    languageId: 'en-us',
    breakOffsets: (text) {
      final offsets = <int>[];
      for (final match in wordPattern.allMatches(text)) {
        final breaks = dictionary[match.group(0)!.toLowerCase()];
        if (breaks == null) continue;
        for (final b in breaks) {
          offsets.add(match.start + b);
        }
      }
      return offsets;
    },
  );
}

void main() {
  final hyphenator = _fakeHyphenator();

  group('bookHyphenateBlockBreakOffsets & bookApplyHyphenBreaks', () {
    test(
      'applies only to justified non-heading prose and skips code/links',
      () {
        const runs = [
          QuarkDocumentRun(text: 'Read '),
          QuarkDocumentRun(text: 'understanding', code: true),
          QuarkDocumentRun(text: ' and '),
          QuarkDocumentRun(text: 'encyclopedia', link: 'https://example.com'),
          QuarkDocumentRun(text: ' for '),
          QuarkDocumentRun(text: 'extraordinary'),
        ];

        expect(
          bookHyphenateBlockBreakOffsets(
            runs: runs,
            hyphenator: hyphenator,
            textAlign: TextAlign.left,
          ),
          isEmpty,
        );
        expect(
          bookHyphenateBlockBreakOffsets(
            runs: runs,
            hyphenator: hyphenator,
            textAlign: TextAlign.center,
          ),
          isEmpty,
        );
        expect(
          bookHyphenateBlockBreakOffsets(
            runs: runs,
            hyphenator: hyphenator,
            textAlign: TextAlign.justify,
            isHeading: true,
          ),
          isEmpty,
        );

        final breaks = bookHyphenateBlockBreakOffsets(
          runs: runs,
          hyphenator: hyphenator,
          textAlign: TextAlign.justify,
        );
        final applied = bookApplyHyphenBreaks(runs, breaks);
        expect(applied[1].displayText, 'understanding'); // code untouched
        expect(applied[3].displayText, 'encyclopedia'); // link untouched
        expect(
          applied[5].displayText.replaceAll(bookHyphenationSoftHyphen, '-'),
          'ex-tra-or-di-nary',
        );
        // Canonical run objects remain untouched.
        expect(runs[5].text, 'extraordinary');
      },
    );

    test('hyphenates words split across adjacent styled runs', () {
      const runs = [
        QuarkDocumentRun(text: 'un', italic: true),
        QuarkDocumentRun(text: 'derstanding'),
      ];
      final breaks = bookHyphenateBlockBreakOffsets(
        runs: runs,
        hyphenator: hyphenator,
        textAlign: TextAlign.justify,
      );
      expect(breaks, [2, 5, 10]);

      final applied = bookApplyHyphenBreaks(runs, breaks);
      // Boundary break at offset 2 attaches to the end of run 0.
      expect(applied[0].displayText, 'un$bookHyphenationSoftHyphen');
      expect(applied[0].insertedOffsets, [2]);
      expect(
        applied[1].displayText.replaceAll(bookHyphenationSoftHyphen, '-'),
        'der-stand-ing',
      );
      expect(applied[1].insertedOffsets, [3, 8]);
    });
  });

  group('Publisher soft hyphens in selection and copy', () {
    test('bookWordRangeAt selects full word across publisher soft hyphens', () {
      const text = 'An en\u00ADcy\u00ADclo\u00ADpe\u00ADdia entry.';
      final range = bookWordRangeAt(text, 6);
      expect(range, isNotNull);
      expect(
        text.substring(range!.$1, range.$2),
        'en\u00ADcy\u00ADclo\u00ADpe\u00ADdia',
      );
    });

    test('extractBookSelectionText strips publisher soft hyphens on copy', () {
      const blocks = [
        QuarkDocumentParagraph(
          runs: [
            QuarkDocumentRun(
              text: 'An en\u00ADcy\u00ADclo\u00ADpe\u00ADdia entry.',
            ),
          ],
          characters: 25,
        ),
      ];
      final copied = extractBookSelectionText(
        BookLocatorRange(
          start: const BookLocator(chapter: 0, block: 0, offset: 3),
          end: const BookLocator(chapter: 0, block: 0, offset: 19),
        ),
        (_) => const BookChapterLoaded(blocks),
      );
      expect(copied, 'encyclopedia');
    });
  });

  group('BookChapterPaginator with layout-time hyphenation', () {
    BookChapterPaginator makePaginator({
      required List<QuarkDocumentBlock> blocks,
      required BookReaderStyle style,
      double contentWidth = 140,
      double pageHeight = 120,
    }) {
      final tokens = QuarkTokens.light;
      final theme = QuarkTheme.from(tokens, Brightness.light);
      final text = bookDocumentTextStyle(
        style: style,
        tokens: tokens,
        textTheme: theme.textTheme,
        linkKeyPrefix: 'book_link_0_',
      );
      return BookChapterPaginator(
        chapter: 0,
        blocks: blocks,
        text: text,
        contentWidth: contentWidth,
        pageHeight: pageHeight,
        paragraphSpacing: style.paragraphSpacing,
        spacingSm: tokens.spacingSm,
        spacingMd: tokens.spacingMd,
        spacingLg: tokens.spacingLg,
        textScaler: TextScaler.noScaling,
        textDirection: TextDirection.ltr,
        hasImageBuilder: false,
      );
    }

    test(
      'preserves exact canonical character coverage across mid-word page splits',
      () {
        const paraText =
            'Extraordinary circumstances require understanding '
            'internationalization and encyclopedia craftsmanship across '
            'extraordinary circumstances.';
        const blocks = [
          QuarkDocumentParagraph(
            runs: [QuarkDocumentRun(text: paraText)],
            characters: paraText.length,
          ),
        ];

        final paginator = makePaginator(
          blocks: blocks,
          style: BookReaderStyle(
            fontSize: 20,
            lineHeight: 1.5,
            textAlign: BookTextAlign.justify,
            hyphenator: hyphenator,
          ),
          contentWidth: 130,
          pageHeight: 90,
        )..paginateAll();

        expect(paginator.pages.length, greaterThan(1));

        // Concatenating canonical slices across all pages reproduces the exact
        // original string without losing, duplicating, or mutating any char.
        final rebuilt = StringBuffer();
        var expectedStart = 0;
        for (final page in paginator.pages) {
          for (final slice in page.slices) {
            expect(slice.startOffset, expectedStart);
            final end = slice.endOffset ?? paraText.length;
            expect(end, greaterThan(slice.startOffset));
            final sliceRuns = slice.runs ?? blocks.first.runs;
            final sliceText = sliceRuns.map((r) => r.text).join();
            expect(sliceText, paraText.substring(slice.startOffset, end));
            expect(sliceText.contains(bookHyphenationSoftHyphen), isFalse);
            rebuilt.write(sliceText);
            expectedStart = end;
          }
        }
        expect(rebuilt.toString(), paraText);
        // Original block was never mutated.
        expect(blocks.first.runs.first.text, paraText);
      },
    );

    test(
      'sets trailingHyphen when a page boundary breaks a word mid-syllable',
      () {
        // Narrow column forces "internationalization" to break mid-word across
        // lines, and a 2-line page height forces a page split on a hyphenated
        // line.
        const paraText =
            'A internationalization internationalization internationalization '
            'internationalization.';
        const blocks = [
          QuarkDocumentParagraph(
            runs: [QuarkDocumentRun(text: paraText)],
            characters: paraText.length,
          ),
        ];

        final paginator = makePaginator(
          blocks: blocks,
          style: BookReaderStyle(
            fontSize: 20,
            lineHeight: 1.4,
            textAlign: BookTextAlign.justify,
            hyphenator: hyphenator,
          ),
          contentWidth: 110,
          pageHeight: 65,
        )..paginateAll();

        final hasMidWordSplit = paginator.pages.any(
          (page) => page.slices.any((slice) => slice.trailingHyphen),
        );
        expect(hasMidWordSplit, isTrue);
      },
    );

    test('BookPageLayoutKey distinguishes hyphenation language changes', () {
      const base = BookPageLayoutKey(
        chapter: 0,
        blocksSignature: 42,
        fontFamily: 'Newsreader',
        fontSize: 20,
        fontWeight: 400,
        lineHeight: 1.6,
        paragraphSpacing: 14,
        paragraphIndent: 0,
        textAlign: BookTextAlign.justify,
        hyphenationKey: null,
        letterSpacing: 0,
        wordSpacing: 0,
        contentWidth: 600,
        pageHeight: 1000,
        textScale: 1000,
        hasImageBuilder: false,
      );
      const withEn = BookPageLayoutKey(
        chapter: 0,
        blocksSignature: 42,
        fontFamily: 'Newsreader',
        fontSize: 20,
        fontWeight: 400,
        lineHeight: 1.6,
        paragraphSpacing: 14,
        paragraphIndent: 0,
        textAlign: BookTextAlign.justify,
        hyphenationKey: 'en-us',
        letterSpacing: 0,
        wordSpacing: 0,
        contentWidth: 600,
        pageHeight: 1000,
        textScale: 1000,
        hasImageBuilder: false,
      );
      expect(base == withEn, isFalse);
      expect(base.sameLayoutAs(withEn), isFalse);
    });
  });

  group(
    'QuarkBookView hyphenation, selection, search highlight & locator stability',
    () {
      testWidgets(
        'keeps selection, search highlight, and locator accurate with hyphenation on',
        (tester) async {
          const blocks = [
            QuarkDocumentHeading(
              level: 1,
              runs: [QuarkDocumentRun(text: 'Internationalization')],
              characters: 20,
            ),
            QuarkDocumentParagraph(
              runs: [
                QuarkDocumentRun(text: 'Good '),
                QuarkDocumentRun(text: 'un', italic: true),
                QuarkDocumentRun(
                  text:
                      'derstanding of extraordinary internationalization '
                      'encyclopedia passages.',
                ),
              ],
              characters: 78,
            ),
          ];

          BookSelection? activeSelection;
          BookLocator? lastLocator;
          BookHyphenator? currentHyphenator = hyphenator;

          Widget buildView() => StatefulBuilder(
            builder: (context, setState) => QuarkBookView(
              chapterCount: 1,
              chapterBuilder: (_) => const BookChapterLoaded(blocks),
              mode: BookReadingMode.paged,
              style: BookReaderStyle(
                fontSize: 20,
                textAlign: BookTextAlign.justify,
                hyphenator: currentHyphenator,
              ),
              highlightedRange: BookLocatorRange(
                start: const BookLocator(chapter: 0, block: 1, offset: 5),
                end: const BookLocator(chapter: 0, block: 1, offset: 18),
              ),
              onLocatorChanged: (loc) => lastLocator = loc,
              onSelectionChanged: (sel) => activeSelection = sel,
            ),
          );

          await pumpAt(tester, buildView(), size: const Size(360, 640));
          await tester.pumpAndSettle();

          // Heading must NOT receive layout-time soft hyphens, while justified
          // body paragraph DOES receive them in rendered RenderParagraph text.
          final paragraphs = tester
              .renderObjectList<RenderParagraph>(find.byType(RichText))
              .map((rp) => rp.text.toPlainText())
              .toList();
          expect(
            paragraphs.any((t) => t == 'Internationalization'),
            isTrue,
            reason: 'heading must remain unhyphenated',
          );
          expect(
            paragraphs.any((t) => t.contains(bookHyphenationSoftHyphen)),
            isTrue,
            reason:
                'justified paragraph should contain layout-time soft hyphens',
          );

          // Long-pressing the hyphenated cross-run word "understanding" selects
          // canonical text with zero U+00AD characters.
          final blockFinder = find.byKey(const ValueKey('book_block_0_1'));
          expect(blockFinder, findsOneWidget);
          final rect = tester.getRect(blockFinder);
          await tester.longPressAt(Offset(rect.left + 80, rect.top + 14));
          await tester.pumpAndSettle();

          expect(activeSelection, isNotNull);
          expect(
            activeSelection!.text.contains(bookHyphenationSoftHyphen),
            isFalse,
          );
          expect(activeSelection!.text.trim(), isNotEmpty);

          // Toggling hyphenation off keeps the canonical locator stable and
          // removes soft hyphens from rendered text.
          final locatorBeforeToggle = lastLocator;
          currentHyphenator = null;
          await pumpAt(tester, buildView(), size: const Size(360, 640));
          await tester.pumpAndSettle();

          final afterParagraphs = tester
              .renderObjectList<RenderParagraph>(find.byType(RichText))
              .map((rp) => rp.text.toPlainText())
              .toList();
          expect(
            afterParagraphs.any((t) => t.contains(bookHyphenationSoftHyphen)),
            isFalse,
          );
          expect(lastLocator?.chapter, locatorBeforeToggle?.chapter);
          expect(lastLocator?.block, locatorBeforeToggle?.block);
        },
      );

      testWidgets('does not hyphenate when alignment is Left', (tester) async {
        const blocks = [
          QuarkDocumentParagraph(
            runs: [
              QuarkDocumentRun(
                text:
                    'Extraordinary internationalization and encyclopedia '
                    'understanding.',
              ),
            ],
            characters: 66,
          ),
        ];

        await pumpAt(
          tester,
          QuarkBookView(
            chapterCount: 1,
            chapterBuilder: (_) => const BookChapterLoaded(blocks),
            mode: BookReadingMode.scrolling,
            style: BookReaderStyle(
              fontSize: 20,
              textAlign: BookTextAlign.left,
              hyphenator: hyphenator,
            ),
          ),
          size: const Size(360, 640),
        );
        await tester.pumpAndSettle();

        final paragraphs = tester
            .renderObjectList<RenderParagraph>(find.byType(RichText))
            .map((rp) => rp.text.toPlainText())
            .toList();
        expect(
          paragraphs.any((t) => t.contains(bookHyphenationSoftHyphen)),
          isFalse,
        );
      });
    },
  );
}
