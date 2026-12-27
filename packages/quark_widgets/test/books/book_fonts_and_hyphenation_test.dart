// cspell:ignore derstanding Dclo

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:quark_widgets/src/books/book_document_text_style.dart';
import 'package:quark_widgets/src/books/quark_book_view/book_chapter_paginator.dart';
import 'package:quark_widgets/src/books/quark_book_view/book_hyphenation_runs.dart';
import 'package:quark_widgets/src/books/quark_book_view/book_page.dart';
import 'package:quark_widgets/src/books/quark_book_view/book_selection_text.dart';

import '../support/pump.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  /// The bundled book fonts (#4854) load on first use, and an italic run uses
  /// the italic cut rather than the upright letters slanted.
  ///
  /// A slanted upright keeps the upright's letter widths; a real italic cut
  /// has its own. So a line set in italic measures differently from the same
  /// line upright only when the italic cut is drawn.
  group('BookFonts', () {
    const line = 'The quick brown fox jumps over the lazy dog';

    double width(String family, {FontWeight? weight, bool italic = false}) {
      final painter = TextPainter(
        text: TextSpan(
          text: line,
          style: TextStyle(
            fontFamily: family,
            fontSize: 20,
            fontWeight: weight,
            fontStyle: italic ? FontStyle.italic : FontStyle.normal,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      addTearDown(painter.dispose);
      return painter.width;
    }

    test('an upright face alone draws italics as the same letters', () async {
      // The control: what every book's italics looked like before (#4854).
      await (FontLoader('UprightOnly')..addFont(
            rootBundle.load(
              'packages/quark_widgets/fonts/Newsreader-Regular.ttf',
            ),
          ))
          .load();
      expect(width('UprightOnly', italic: true), width('UprightOnly'));
    });

    for (final font in BookFont.values) {
      test('${font.label} draws italics with its italic cut', () async {
        await BookFonts.load(font);
        expect(
          width(font.fontFamily, italic: true),
          isNot(width(font.fontFamily)),
        );
        expect(
          width(font.fontFamily, weight: FontWeight.w700, italic: true),
          isNot(width(font.fontFamily, weight: FontWeight.w700)),
        );
      });
    }

    test('a font loaded for its name gains its other faces later', () async {
      final font = BookFont.literata;
      final family = font.fontFamily;
      await BookFonts.load(font, regularOnly: true);
      await BookFonts.load(font);
      expect(width(family, italic: true), isNot(width(family)));
      expect(width(family, weight: FontWeight.w700), isNot(width(family)));
    });

    test('each font has a license beside its files', () async {
      for (final font in BookFont.values) {
        final name = font.files.first.split('-').first;
        final license = await rootBundle.loadString(
          'packages/quark_widgets/fonts/OFL-$name.txt',
        );
        expect(license, contains('SIL Open Font License'), reason: font.label);
      }
    });
  });

  /// Tests `QuarkReaderHyphenationControl` (#4858): plain-language copy across
  /// alignment, language, and platform states, callback wiring, narrow/wide
  /// viewports, large system text, tap targets, and theme tokens.
  group('BookHyphenationControl', () {
    testBothViewports(
      'renders active justified switch and calls back cleanly',
      (tester, size) async {
        final values = <bool>[];
        await pumpAt(
          tester,
          SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: QuarkReaderHyphenationControl(
              enabled: true,
              textAlign: BookTextAlign.justify,
              onChanged: values.add,
            ),
          ),
          size: size,
        );

        expect(find.text('Hyphenate words'), findsOneWidget);
        expect(
          find.text('Split long words at the end of a line'),
          findsOneWidget,
        );

        await tester.tap(find.byKey(const ValueKey('reader_hyphenate_switch')));
        await tester.pump();

        expect(values, [false]);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('disables switch with honest caption when alignment is Left', (
      tester,
    ) async {
      final values = <bool>[];
      await pumpAt(
        tester,
        QuarkReaderHyphenationControl(
          enabled: true,
          textAlign: BookTextAlign.left,
          onChanged: values.add,
        ),
      );

      expect(find.text('Used when alignment is Justified'), findsOneWidget);
      final tile = tester.widget<SwitchListTile>(
        find.byKey(const ValueKey('reader_hyphenate_switch')),
      );
      expect(tile.onChanged, isNull);

      await tester.tap(find.byKey(const ValueKey('reader_hyphenate_switch')));
      await tester.pump();
      expect(values, isEmpty);
    });

    testWidgets(
      'keeps switch interactive with quiet caption for unsupported book language',
      (tester) async {
        final values = <bool>[];
        await pumpAt(
          tester,
          QuarkReaderHyphenationControl(
            enabled: true,
            textAlign: BookTextAlign.justify,
            availability: BookHyphenationAvailability.unsupportedLanguage,
            onChanged: values.add,
          ),
        );

        expect(
          find.text("Not available for this book's language"),
          findsOneWidget,
        );
        await tester.tap(find.byKey(const ValueKey('reader_hyphenate_switch')));
        await tester.pump();
        expect(values, [false]);
      },
    );

    testWidgets(
      'disables switch with browser caption on unsupported platform',
      (tester) async {
        final values = <bool>[];
        await pumpAt(
          tester,
          QuarkReaderHyphenationControl(
            enabled: true,
            textAlign: BookTextAlign.justify,
            availability: BookHyphenationAvailability.unsupportedPlatform,
            onChanged: values.add,
          ),
        );

        expect(find.text('Not available in the browser yet'), findsOneWidget);
        final tile = tester.widget<SwitchListTile>(
          find.byKey(const ValueKey('reader_hyphenate_switch')),
        );
        expect(tile.onChanged, isNull);
      },
    );

    testBothViewports('meets tap target guidelines inside layout section', (
      tester,
      size,
    ) async {
      final toggled = <bool>[];
      await pumpAt(
        tester,
        SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: QuarkReaderLayoutSection(
            lineSpacingStep: 2,
            lineSpacingCount: 5,
            onLineSpacingChanged: (_) {},
            marginStep: 2,
            marginCount: 5,
            onMarginChanged: (_) {},
            paragraphStyle: BookParagraphStyle.gap,
            onParagraphStyleChanged: (_) {},
            textAlign: BookTextAlign.justify,
            onTextAlignChanged: (_) {},
            hyphenate: true,
            onHyphenateChanged: toggled.add,
            letterSpacings: const [0, 0.5, 1.2, 2.4],
            letterSpacingStep: 0,
            onLetterSpacingChanged: (_) {},
            wordSpacings: const [0, 1.5, 3.5, 6.0],
            wordSpacingStep: 0,
            onWordSpacingChanged: (_) {},
          ),
        ),
        size: size,
      );

      final sw = find.byKey(const ValueKey('reader_hyphenate_switch'));
      await tester.ensureVisible(sw);
      await tester.pumpAndSettle();
      await expectTapTargetGuidelines(tester);

      await tester.tap(sw);
      await tester.pump();
      expect(toggled, [false]);
    });

    testTextScales('holds together at large system text', (tester, size) async {
      await pumpAt(
        tester,
        SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: QuarkReaderHyphenationControl(
            enabled: true,
            textAlign: BookTextAlign.justify,
            onChanged: (_) {},
          ),
        ),
        size: size,
      );
      await expectHoldsTogether(tester, size);
    });
  });

  group('BookHyphenationLayout', () {
    /// Deterministic test hyphenator breaking specific long English words at known
    /// syllable boundaries so layout, pagination, and selection tests stay exact.
    BookHyphenator fakeHyphenator() {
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

    final hyphenator = fakeHyphenator();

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
      test(
        'bookWordRangeAt selects full word across publisher soft hyphens',
        () {
          const text = 'An en\u00ADcy\u00ADclo\u00ADpe\u00ADdia entry.';
          final range = bookWordRangeAt(text, 6);
          expect(range, isNotNull);
          expect(
            text.substring(range!.$1, range.$2),
            'en\u00ADcy\u00ADclo\u00ADpe\u00ADdia',
          );
        },
      );

      test(
        'extractBookSelectionText strips publisher soft hyphens on copy',
        () {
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
        },
      );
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

        testWidgets('does not hyphenate when alignment is Left', (
          tester,
        ) async {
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
  });
}
