// cspell:ignore OEBPS xhtml moby

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' show DisplayFeature, DisplayFeatureState, DisplayFeatureType;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:quark_widgets/src/books/book_document_text_style.dart';
import 'package:quark_widgets/src/books/quark_book_view/book_chapter_paginator.dart';

import '../support/pump.dart';

const _sentence =
    'Call me Ishmael. Some years ago, never mind how long precisely, having '
    'little or no money in my purse, and nothing particular to interest me on '
    'shore, I thought I would sail about a little and see the watery part of '
    'the world. ';

/// A fake chapter: a heading and [count] - 1 multi-line paragraphs.
List<QuarkDocumentBlock> _chapterBlocks(int chapter, {int count = 24}) => [
  QuarkDocumentHeading(
    level: 1,
    runs: [QuarkDocumentRun(text: 'Chapter ${chapter + 1}')],
    characters: 9,
  ),
  for (var n = 1; n < count; n++)
    QuarkDocumentParagraph(
      runs: [QuarkDocumentRun(text: 'C$chapter P$n. ${_sentence * 2}')],
      characters: 'C$chapter P$n. ${_sentence * 2}'.length,
    ),
];

/// Collects the rendered plain text from all `Text` widgets inside [finder] in
/// tree order.
String _renderedTextIn(WidgetTester tester, Finder finder) {
  final buffer = StringBuffer();
  for (final text in tester.widgetList<Text>(
    find.descendant(of: finder, matching: find.byType(Text)),
  )) {
    final span = text.textSpan;
    if (span != null) {
      buffer.write(span.toPlainText(includePlaceholders: false));
    } else if (text.data != null) {
      buffer.write(text.data);
    }
  }
  return buffer.toString();
}

/// Extracts one entry from a ZIP archive using only `dart:io`'s raw deflate.
Uint8List _readZipEntry(File archiveFile, String entryName) {
  final bytes = archiveFile.readAsBytesSync();
  final data = ByteData.sublistView(bytes);
  var eocd = -1;
  for (var i = bytes.length - 22; i >= 0 && i >= bytes.length - 65557; i--) {
    if (data.getUint32(i, Endian.little) == 0x06054b50) {
      eocd = i;
      break;
    }
  }
  if (eocd < 0) throw StateError('Invalid ZIP archive: ${archiveFile.path}');
  final totalEntries = data.getUint16(eocd + 10, Endian.little);
  var offset = data.getUint32(eocd + 16, Endian.little);
  for (var i = 0; i < totalEntries; i++) {
    if (data.getUint32(offset, Endian.little) != 0x02014b50) break;
    final method = data.getUint16(offset + 10, Endian.little);
    final compressedSize = data.getUint32(offset + 20, Endian.little);
    final nameLen = data.getUint16(offset + 28, Endian.little);
    final extraLen = data.getUint16(offset + 30, Endian.little);
    final commentLen = data.getUint16(offset + 32, Endian.little);
    final localHeaderOffset = data.getUint32(offset + 42, Endian.little);
    final name = utf8.decode(bytes.sublist(offset + 46, offset + 46 + nameLen));
    offset += 46 + nameLen + extraLen + commentLen;
    if (name != entryName) continue;
    final localNameLen = data.getUint16(localHeaderOffset + 26, Endian.little);
    final localExtraLen = data.getUint16(localHeaderOffset + 28, Endian.little);
    final dataStart = localHeaderOffset + 30 + localNameLen + localExtraLen;
    final compressed = bytes.sublist(dataStart, dataStart + compressedSize);
    if (method == 0) return compressed;
    if (method == 8) {
      return Uint8List.fromList(ZLibCodec(raw: true).decode(compressed));
    }
    throw UnsupportedError('Unsupported ZIP compression method: $method');
  }
  throw StateError('Entry "$entryName" not found in ${archiveFile.path}');
}

/// Loads the longest spine item from the repo's Moby-Dick EPUB fixture as
/// document blocks.
List<QuarkDocumentBlock> _loadMobyDickLongestChapter() {
  final epub = File('../../datalinks/example/data/files/books/moby-dick.epub');
  expect(
    epub.existsSync(),
    isTrue,
    reason: 'Expected Moby-Dick fixture at ${epub.path}',
  );
  final raw = utf8.decode(
    _readZipEntry(epub, 'OEBPS/2911959719467954004_2701-h-2.htm.xhtml'),
  );
  final tagStrip = RegExp(r'<[^>]+>');
  final wsCollapse = RegExp(r'\s+');
  final blockPattern = RegExp(
    r'<(h[1-6]|p)\b[^>]*>(.*?)</\1>',
    dotAll: true,
    caseSensitive: false,
  );
  final blocks = <QuarkDocumentBlock>[];
  for (final match in blockPattern.allMatches(raw)) {
    final tag = match.group(1)!.toLowerCase();
    final text = match
        .group(2)!
        .replaceAll(tagStrip, ' ')
        .replaceAll('&nbsp;', ' ')
        .replaceAll('&amp;', '&')
        .replaceAll('&quot;', '"')
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll(wsCollapse, ' ')
        .trim();
    if (text.isEmpty) continue;
    if (tag.startsWith('h')) {
      blocks.add(
        QuarkDocumentHeading(
          level: int.parse(tag.substring(1)),
          runs: [QuarkDocumentRun(text: text)],
          characters: text.length,
        ),
      );
    } else {
      blocks.add(
        QuarkDocumentParagraph(
          runs: [QuarkDocumentRun(text: text)],
          characters: text.length,
        ),
      );
    }
  }
  return blocks;
}

/// Paged mode for `QuarkBookView` (#4844): line-metric pagination, split
/// paragraphs, widow/orphan avoidance, heading keep-with-next, two-page wide
/// spreads, tap/swipe/keyboard/button turning, reduced motion, locator
/// preservation across style/size changes, and Moby-Dick latency.
void main() {
  testBothViewports('defaults to paged mode with two pages only on wide', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      QuarkBookView(
        chapterCount: 2,
        chapterBuilder: (c) => BookChapterLoaded(_chapterBlocks(c)),
      ),
      size: size,
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('book_page_0')), findsOneWidget);
    if (size.width >= QuarkBookView.twoPageBreakpoint) {
      expect(find.byKey(const ValueKey('book_page_1')), findsOneWidget);
    } else {
      expect(find.byKey(const ValueKey('book_page_1')), findsNothing);
    }
    expect(tester.takeException(), isNull);
  });

  testLargeText('paged mode stays readable without overflow', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      QuarkBookView(
        chapterCount: 2,
        chapterBuilder: (c) => BookChapterLoaded(_chapterBlocks(c)),
        showPageControls: true,
      ),
      size: size,
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expectNoClippedText(tester);
  });

  testBothViewports(
    'a paragraph split across pages loses and repeats no text',
    (tester, size) async {
      // Build one very long paragraph guaranteed to span multiple pages at both
      // viewports.
      final words = [for (var i = 1; i <= 260; i++) 'word$i'];
      final fullText = '${words.join(' ')}.';
      final blocks = [
        QuarkDocumentParagraph(
          runs: [QuarkDocumentRun(text: fullText)],
          characters: fullText.length,
        ),
      ];
      final controller = QuarkBookViewController();
      await pumpAt(
        tester,
        MediaQuery(
          data: const MediaQueryData(disableAnimations: true),
          child: QuarkBookView(
            chapterCount: 1,
            chapterBuilder: (_) => BookChapterLoaded(blocks),
            controller: controller,
          ),
        ),
        size: size,
      );
      await tester.pumpAndSettle();

      final collected = StringBuffer();
      var spreads = 0;
      while (spreads < 30) {
        spreads++;
        final left = find.byKey(const ValueKey('book_page_0'));
        final right = find.byKey(const ValueKey('book_page_1'));
        if (left.evaluate().isNotEmpty) {
          collected.write(_renderedTextIn(tester, left));
        }
        if (right.evaluate().isNotEmpty) {
          collected.write(_renderedTextIn(tester, right));
        }
        final before = collected.toString();
        controller.nextPage();
        await tester.pump();
        // Detect reaching the end of the single chapter (page didn't change).
        final afterLeft = left.evaluate().isNotEmpty
            ? _renderedTextIn(tester, left)
            : '';
        final afterRight = right.evaluate().isNotEmpty
            ? _renderedTextIn(tester, right)
            : '';
        final afterSpread = '$afterLeft$afterRight';
        if (before.endsWith(afterSpread) && afterSpread.isNotEmpty) break;
      }

      expect(
        spreads,
        greaterThan(1),
        reason: 'paragraph must split across pages',
      );
      expect(collected.toString(), fullText);
      expect(tester.takeException(), isNull);
    },
  );

  testBothViewports('headings are never last on a page', (tester, size) async {
    // Interleave headings and short/medium paragraphs so headings naturally
    // approach page bottoms across many pages at both viewports.
    final blocks = <QuarkDocumentBlock>[];
    for (var section = 1; section <= 18; section++) {
      blocks.add(
        QuarkDocumentHeading(
          level: 2,
          runs: [QuarkDocumentRun(text: 'Section $section')],
          characters: 'Section $section'.length,
        ),
      );
      for (var p = 1; p <= 3; p++) {
        final text = 'Section $section paragraph $p. $_sentence';
        blocks.add(
          QuarkDocumentParagraph(
            runs: [QuarkDocumentRun(text: text)],
            characters: text.length,
          ),
        );
      }
    }

    // Use the exact layout metrics for narrow & wide viewports to verify every
    // cut page directly through BookChapterPaginator as well as rendering.
    late BookChapterPaginator paginator;
    await pumpAt(
      tester,
      Builder(
        builder: (context) {
          final tokens = QuarkTokens.of(context);
          final textTheme = Theme.of(context).textTheme;
          final twoPages = size.width >= QuarkBookView.twoPageBreakpoint;
          final slotWidth = twoPages
              ? (size.width - tokens.spacingXl) / 2
              : size.width;
          final contentWidth =
              (slotWidth - BookReaderStyle.standard.sideMargin * 2).clamp(
                1.0,
                QuarkBookView.maxLineWidthFor(
                  BookReaderStyle.standard,
                  MediaQuery.textScalerOf(context),
                ),
              );
          final pageHeight = size.height - tokens.spacingLg * 2;
          paginator = BookChapterPaginator(
            chapter: 0,
            blocks: blocks,
            text: bookDocumentTextStyle(
              style: BookReaderStyle.standard,
              tokens: tokens,
              textTheme: textTheme,
              linkKeyPrefix: 'book_link_0_',
            ),
            contentWidth: contentWidth,
            pageHeight: pageHeight,
            paragraphSpacing: BookReaderStyle.standard.paragraphSpacing,
            spacingSm: tokens.spacingSm,
            spacingMd: tokens.spacingMd,
            spacingLg: tokens.spacingLg,
            textScaler: MediaQuery.textScalerOf(context),
            textDirection: Directionality.of(context),
            hasImageBuilder: false,
          )..paginateAll();
          return QuarkBookView(
            chapterCount: 1,
            chapterBuilder: (_) => BookChapterLoaded(blocks),
          );
        },
      ),
      size: size,
    );
    await tester.pumpAndSettle();

    expect(paginator.pages.length, greaterThan(2));
    for (final page in paginator.pages) {
      expect(page.slices, isNotEmpty);
      expect(
        page.slices.last.block,
        isNot(isA<QuarkDocumentHeading>()),
        reason: 'Page ${page.pageIndex} must not end with a heading',
      );
    }
    expect(tester.takeException(), isNull);
  });

  testBothViewports('avoids single-line widows and orphans when splitting', (
    tester,
    size,
  ) async {
    final blocks = [
      for (var i = 1; i <= 14; i++)
        QuarkDocumentParagraph(
          runs: [QuarkDocumentRun(text: 'P$i. ${_sentence * 2}')],
          characters: 'P$i. ${_sentence * 2}'.length,
        ),
    ];

    late BookChapterPaginator paginator;
    late double contentWidth;
    late TextStyle bodyStyle;
    late TextScaler textScaler;
    await pumpAt(
      tester,
      Builder(
        builder: (context) {
          final tokens = QuarkTokens.of(context);
          final textTheme = Theme.of(context).textTheme;
          final twoPages = size.width >= QuarkBookView.twoPageBreakpoint;
          final slotWidth = twoPages
              ? (size.width - tokens.spacingXl) / 2
              : size.width;
          contentWidth = (slotWidth - BookReaderStyle.standard.sideMargin * 2)
              .clamp(
                1.0,
                QuarkBookView.maxLineWidthFor(
                  BookReaderStyle.standard,
                  MediaQuery.textScalerOf(context),
                ),
              );
          final pageHeight = size.height - tokens.spacingLg * 2;
          final docStyle = bookDocumentTextStyle(
            style: BookReaderStyle.standard,
            tokens: tokens,
            textTheme: textTheme,
            linkKeyPrefix: 'book_link_0_',
          );
          bodyStyle = docStyle.body;
          textScaler = MediaQuery.textScalerOf(context);
          paginator = BookChapterPaginator(
            chapter: 0,
            blocks: blocks,
            text: docStyle,
            contentWidth: contentWidth,
            pageHeight: pageHeight,
            paragraphSpacing: BookReaderStyle.standard.paragraphSpacing,
            spacingSm: tokens.spacingSm,
            spacingMd: tokens.spacingMd,
            spacingLg: tokens.spacingLg,
            textScaler: textScaler,
            textDirection: Directionality.of(context),
            hasImageBuilder: false,
          )..paginateAll();
          return const SizedBox.shrink();
        },
      ),
      size: size,
    );

    int lineCountFor(String text) {
      final p = TextPainter(
        text: TextSpan(text: text, style: bodyStyle),
        textDirection: TextDirection.ltr,
        textScaler: textScaler,
      )..layout(maxWidth: contentWidth);
      final count = p.computeLineMetrics().length;
      p.dispose();
      return count;
    }

    var splitCount = 0;
    for (final page in paginator.pages) {
      for (final slice in page.slices) {
        if (slice.runs == null) continue;
        splitCount++;
        final sliceText = slice.runs!.map((r) => r.text).join();
        expect(
          lineCountFor(sliceText),
          greaterThanOrEqualTo(2),
          reason:
              'Split slice on page ${page.pageIndex} (block ${slice.blockIndex}) '
              'should not leave a single orphan or widow line',
        );
      }
    }
    expect(splitCount, greaterThan(0));
  });

  testBothViewports(
    'the locator is unchanged and the same text stays visible on a text-size change',
    (tester, size) async {
      final blocks = _chapterBlocks(0, count: 24);
      final reported = <BookLocator>[];
      final controller = QuarkBookViewController();

      Future<void> pumpWithStyle(BookReaderStyle style) => pumpAt(
        tester,
        MediaQuery(
          data: const MediaQueryData(disableAnimations: true),
          child: QuarkBookView(
            chapterCount: 1,
            chapterBuilder: (_) => BookChapterLoaded(blocks),
            style: style,
            controller: controller,
            onLocatorChanged: reported.add,
          ),
        ),
        size: size,
      );

      await pumpWithStyle(BookReaderStyle.standard);
      await tester.pumpAndSettle();

      // Advance forward twice so we are mid-chapter on a non-zero locator.
      controller.nextPage();
      await tester.pump();
      controller.nextPage();
      await tester.pump();

      expect(reported, isNotEmpty);
      final locatorBefore = reported.last;
      expect(locatorBefore.block, greaterThan(0));

      // Identify a short snippet right at `locatorBefore` inside its block.
      final targetBlock = blocks[locatorBefore.block] as QuarkDocumentParagraph;
      final fullBlockText = targetBlock.runs.map((r) => r.text).join();
      final snippetStart = locatorBefore.offset.clamp(
        0,
        fullBlockText.length - 1,
      );
      final snippetEnd = (snippetStart + 18).clamp(
        snippetStart,
        fullBlockText.length,
      );
      final expectedSnippet = fullBlockText.substring(snippetStart, snippetEnd);

      // Grow text size significantly.
      await pumpWithStyle(BookReaderStyle.standard.copyWith(fontSize: 30));
      await tester.pumpAndSettle();

      expect(reported.last, locatorBefore);
      expect(
        _renderedTextIn(tester, find.byType(QuarkBookView)),
        contains(expectedSnippet),
      );

      // Shrink text size and change margins.
      await pumpWithStyle(
        BookReaderStyle.standard.copyWith(fontSize: 14, sideMargin: 40),
      );
      await tester.pumpAndSettle();

      expect(reported.last, locatorBefore);
      expect(
        _renderedTextIn(tester, find.byType(QuarkBookView)),
        contains(expectedSnippet),
      );
      expect(tester.takeException(), isNull);
    },
  );

  testBothViewports('images scale to fit the page without overflow', (
    tester,
    size,
  ) async {
    final tapped = <QuarkDocumentImage>[];
    const blocks = [
      QuarkDocumentHeading(
        level: 1,
        runs: [QuarkDocumentRun(text: 'Plates')],
        characters: 6,
      ),
      QuarkDocumentImage(
        part: 'OEBPS/giant-whale.png',
        alt: 'A giant whale',
        width: 1200,
        height: 2400,
      ),
    ];

    await pumpAt(
      tester,
      QuarkBookView(
        chapterCount: 1,
        chapterBuilder: (_) => const BookChapterLoaded(blocks),
        onImageTap: tapped.add,
        imageBuilder: (context, image) => const ColoredBox(color: Colors.teal),
      ),
      size: size,
    );
    await tester.pumpAndSettle();

    final imageFinder = find.byKey(const ValueKey('book_block_0_1'));
    expect(imageFinder, findsOneWidget);
    final viewRect = tester.getRect(find.byType(QuarkBookView));
    final imageRect = tester.getRect(imageFinder);
    expect(imageRect.height, lessThanOrEqualTo(viewRect.height));
    expect(imageRect.width, lessThanOrEqualTo(viewRect.width));
    expect(tester.takeException(), isNull);

    await tester.tap(imageFinder);
    await tester.pump();
    expect(tapped.single.part, 'OEBPS/giant-whale.png');
  });

  testBothViewports(
    'a wide table scrolls sideways inside the page without turning pages',
    (tester, size) async {
      final reported = <BookLocator>[];
      final blocks = [
        QuarkDocumentTable(
          rows: [
            QuarkDocumentTableRow(
              cells: [
                for (var c = 1; c <= 12; c++)
                  QuarkDocumentTableCell(
                    colSpan: 1,
                    rowSpan: 1,
                    blocks: [
                      QuarkDocumentParagraph(
                        runs: [QuarkDocumentRun(text: 'Col $c value')],
                        characters: 12,
                      ),
                    ],
                  ),
              ],
            ),
          ],
        ),
        for (var i = 1; i <= 12; i++)
          QuarkDocumentParagraph(
            runs: [QuarkDocumentRun(text: 'After table $i. $_sentence')],
            characters: 'After table $i. $_sentence'.length,
          ),
      ];

      await pumpAt(
        tester,
        QuarkBookView(
          chapterCount: 1,
          chapterBuilder: (_) => BookChapterLoaded(blocks),
          onLocatorChanged: reported.add,
        ),
        size: size,
      );
      await tester.pumpAndSettle();

      final horizontalScroll = find.byWidgetPredicate(
        (w) =>
            w is SingleChildScrollView && w.scrollDirection == Axis.horizontal,
      );
      expect(horizontalScroll, findsOneWidget);

      final scrollState = tester.state<ScrollableState>(
        find.descendant(
          of: horizontalScroll,
          matching: find.byType(Scrollable),
        ),
      );
      expect(scrollState.position.maxScrollExtent, greaterThan(0));

      await tester.drag(horizontalScroll, const Offset(-180, 0));
      await tester.pumpAndSettle();

      expect(scrollState.position.pixels, greaterThan(0));
      expect(
        reported,
        isEmpty,
        reason: 'Dragging a wide table sideways must not turn the page',
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('tap right/left thirds turn pages; middle third does not', (
    tester,
  ) async {
    final reported = <BookLocator>[];
    var centerTaps = 0;
    await pumpAt(
      tester,
      QuarkBookTapRegion(
        onCenterTap: () => centerTaps++,
        child: QuarkBookView(
          chapterCount: 2,
          chapterBuilder: (c) => BookChapterLoaded(_chapterBlocks(c)),
          onLocatorChanged: reported.add,
        ),
      ),
      size: narrowViewport,
    );
    await tester.pumpAndSettle();

    final rect = tester.getRect(find.byType(QuarkBookView));
    // Tap right third -> forward.
    await tester.tapAt(Offset(rect.right - 20, rect.center.dy));
    await tester.pumpAndSettle();
    expect(reported, hasLength(1));
    expect(reported.last.block, greaterThan(0));
    expect(centerTaps, 0);

    // Tap middle third -> toggles bars via QuarkBookTapRegion, does not turn.
    await tester.tapAt(rect.center);
    await tester.pumpAndSettle();
    expect(reported, hasLength(1));
    expect(centerTaps, 1);

    // Tap left third -> back to page 0.
    await tester.tapAt(Offset(rect.left + 20, rect.center.dy));
    await tester.pumpAndSettle();
    expect(reported, hasLength(2));
    expect(reported.last, const BookLocator(chapter: 0, block: 0, offset: 0));
  });

  group('tap layouts (#4864)', () {
    // Which way each side goes, per layout: -1 back, 1 forward.
    const expected = {
      ReaderTapLayout.standard: (left: -1, right: 1),
      ReaderTapLayout.forwardAnywhere: (left: 1, right: 1),
      ReaderTapLayout.leftHanded: (left: 1, right: -1),
    };
    int compare(BookLocator a, BookLocator b) => a.chapter != b.chapter
        ? a.chapter.compareTo(b.chapter)
        : a.block != b.block
        ? a.block.compareTo(b.block)
        : a.offset.compareTo(b.offset);

    for (final MapEntry(key: layout, value: sides) in expected.entries) {
      testWidgets('${layout.name}: sides turn as laid out and the middle '
          'always shows the bars', (tester) async {
        final controller = QuarkBookViewController();
        final reported = <BookLocator>[];
        var centerTaps = 0;
        await pumpAt(
          tester,
          QuarkBookTapRegion(
            onCenterTap: () => centerTaps++,
            child: QuarkBookView(
              chapterCount: 2,
              chapterBuilder: (c) => BookChapterLoaded(_chapterBlocks(c)),
              controller: controller,
              tapLayout: layout,
              onLocatorChanged: reported.add,
            ),
          ),
          size: narrowViewport,
        );
        await tester.pumpAndSettle();
        // Two pages in, so a step back has somewhere to go.
        controller.nextPage();
        await tester.pumpAndSettle();
        controller.nextPage();
        await tester.pumpAndSettle();
        final rect = tester.getRect(find.byType(QuarkBookView));

        Future<int> tapAndMeasure(Offset at) async {
          final before = reported.last;
          final count = reported.length;
          await tester.tapAt(at);
          await tester.pumpAndSettle();
          if (reported.length == count) return 0;
          return compare(reported.last, before).sign;
        }

        expect(await tapAndMeasure(rect.center), 0);
        expect(centerTaps, 1);
        expect(
          await tapAndMeasure(Offset(rect.left + 20, rect.center.dy)),
          sides.left,
        );
        expect(
          await tapAndMeasure(Offset(rect.right - 20, rect.center.dy)),
          sides.right,
        );
        expect(await tapAndMeasure(rect.center), 0);
        expect(centerTaps, 2, reason: 'the middle never turns a page');
      });
    }

    testWidgets('forward anywhere still goes back on a swipe', (tester) async {
      final controller = QuarkBookViewController();
      final reported = <BookLocator>[];
      await pumpAt(
        tester,
        QuarkBookView(
          chapterCount: 2,
          chapterBuilder: (c) => BookChapterLoaded(_chapterBlocks(c)),
          controller: controller,
          tapLayout: ReaderTapLayout.forwardAnywhere,
          onLocatorChanged: reported.add,
        ),
        size: narrowViewport,
      );
      await tester.pumpAndSettle();
      controller.nextPage();
      await tester.pumpAndSettle();

      await tester.fling(find.byType(QuarkBookView), const Offset(200, 0), 800);
      await tester.pumpAndSettle();
      expect(reported.last, const BookLocator(chapter: 0, block: 0, offset: 0));
    });

    testWidgets('a narrower edge widens the middle on the page and the region '
        'alike', (tester) async {
      final reported = <BookLocator>[];
      var centerTaps = 0;
      await pumpAt(
        tester,
        QuarkBookTapRegion(
          edgeFraction: 0.2,
          onCenterTap: () => centerTaps++,
          child: QuarkBookView(
            chapterCount: 2,
            chapterBuilder: (c) => BookChapterLoaded(_chapterBlocks(c)),
            tapEdgeFraction: 0.2,
            onLocatorChanged: reported.add,
          ),
        ),
        size: narrowViewport,
      );
      await tester.pumpAndSettle();
      final rect = tester.getRect(find.byType(QuarkBookView));

      // 70% across: the right third by default, the middle at 0.2.
      await tester.tapAt(Offset(rect.left + rect.width * 0.7, rect.center.dy));
      await tester.pumpAndSettle();
      expect(reported, isEmpty);
      expect(centerTaps, 1);

      await tester.tapAt(Offset(rect.left + rect.width * 0.9, rect.center.dy));
      await tester.pumpAndSettle();
      expect(reported, hasLength(1));
      expect(centerTaps, 1);
    });
  });

  group('page animation (#4864)', () {
    Future<QuarkBookViewController> pumpWith(
      WidgetTester tester,
      BookPageAnimation animation,
    ) async {
      final controller = QuarkBookViewController();
      await pumpAt(
        tester,
        QuarkBookView(
          chapterCount: 2,
          chapterBuilder: (c) => BookChapterLoaded(_chapterBlocks(c)),
          controller: controller,
          pageAnimation: animation,
        ),
        size: narrowViewport,
      );
      await tester.pumpAndSettle();
      return controller;
    }

    testWidgets('fade cross-fades the pages without moving them', (
      tester,
    ) async {
      final controller = await pumpWith(tester, BookPageAnimation.fade);
      controller.nextPage();
      await tester.pump(const Duration(milliseconds: 50));
      expect(tester.hasRunningAnimations, isTrue);
      final fading = find.descendant(
        of: find.byType(QuarkBookView),
        matching: find.byType(Opacity),
      );
      expect(fading, findsAtLeast(2));
      expect(
        find.descendant(
          of: find.byType(QuarkBookView),
          matching: find.byType(FractionalTranslation),
        ),
        findsNothing,
      );
      await tester.pumpAndSettle();
      expect(tester.hasRunningAnimations, isFalse);
    });

    testWidgets('none changes the page at once', (tester) async {
      final controller = await pumpWith(tester, BookPageAnimation.none);
      controller.nextPage();
      await tester.pump();
      expect(tester.hasRunningAnimations, isFalse);
    });

    testWidgets('reduced motion overrides a fade', (tester) async {
      reduceMotion(tester);
      final controller = await pumpWith(tester, BookPageAnimation.fade);
      controller.nextPage();
      await tester.pump();
      expect(tester.hasRunningAnimations, isFalse);
    });
  });

  testWidgets(
    'tapping a link in the right third follows the link without turning',
    (tester) async {
      final links = <String>[];
      final reported = <BookLocator>[];
      final chapter = QuarkDocument.parse('''
{"type":"meta","version":1,"format":"epub"}
{"type":"paragraph","align":"right","characters":12,"runs":[{"text":"Open link","link":"https://example.com"}]}
{"type":"paragraph","characters":300,"runs":[{"text":"${_sentence * 3}"}]}
{"type":"paragraph","characters":300,"runs":[{"text":"${_sentence * 3}"}]}
{"type":"paragraph","characters":300,"runs":[{"text":"${_sentence * 3}"}]}
{"type":"end","truncated":false,"words":100,"characters":912,"paragraphs":4,"warnings":[]}
''');

      await pumpAt(
        tester,
        QuarkBookView(
          chapterCount: 1,
          chapterBuilder: (_) => BookChapterLoaded(chapter.blocks),
          onLinkTap: links.add,
          onLocatorChanged: reported.add,
        ),
        size: narrowViewport,
      );
      await tester.pumpAndSettle();

      final link = find.byKey(const ValueKey('book_link_0_0'));
      expect(
        tester.getCenter(link).dx,
        greaterThan(narrowViewport.width * 2 / 3),
        reason: 'Link should sit in the right third',
      );
      await tester.tap(link);
      await tester.pumpAndSettle();

      expect(links, ['https://example.com']);
      expect(reported, isEmpty, reason: 'Link tap must not turn the page');
    },
  );

  testWidgets('swiping left goes forward and swiping right goes back', (
    tester,
  ) async {
    final reported = <BookLocator>[];
    await pumpAt(
      tester,
      QuarkBookView(
        chapterCount: 2,
        chapterBuilder: (c) => BookChapterLoaded(_chapterBlocks(c)),
        onLocatorChanged: reported.add,
      ),
      size: narrowViewport,
    );
    await tester.pumpAndSettle();

    await tester.fling(find.byType(QuarkBookView), const Offset(-200, 0), 800);
    await tester.pumpAndSettle();
    expect(reported, hasLength(1));
    expect(reported.last.block, greaterThan(0));

    await tester.fling(find.byType(QuarkBookView), const Offset(200, 0), 800);
    await tester.pumpAndSettle();
    expect(reported, hasLength(2));
    expect(reported.last, const BookLocator(chapter: 0, block: 0, offset: 0));
  });

  testWidgets('keyboard keys turn forward and back', (tester) async {
    final reported = <BookLocator>[];
    await pumpAt(
      tester,
      MediaQuery(
        data: const MediaQueryData(disableAnimations: true),
        child: QuarkBookView(
          chapterCount: 2,
          chapterBuilder: (c) => BookChapterLoaded(_chapterBlocks(c)),
          onLocatorChanged: reported.add,
        ),
      ),
      size: narrowViewport,
    );
    await tester.pumpAndSettle();

    // Right -> forward
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    final page1 = reported.last;
    expect(page1.block, greaterThan(0));

    // Space -> forward
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pump();
    final page2 = reported.last;
    expect(page2.block, greaterThanOrEqualTo(page1.block));
    expect(page2, isNot(page1));

    // Page Down -> forward
    await tester.sendKeyEvent(LogicalKeyboardKey.pageDown);
    await tester.pump();
    final page3 = reported.last;
    expect(page3, isNot(page2));

    // Page Up -> back to page 2
    await tester.sendKeyEvent(LogicalKeyboardKey.pageUp);
    await tester.pump();
    expect(reported.last, page2);

    // Shift+Space -> back to page 1
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pump();
    expect(reported.last, page1);

    // Left -> back to page 0
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pump();
    expect(reported.last, const BookLocator(chapter: 0, block: 0, offset: 0));
  });

  testBothViewports(
    'visible next and previous buttons appear when showPageControls is true',
    (tester, size) async {
      final reported = <BookLocator>[];
      await pumpAt(
        tester,
        QuarkBookView(
          chapterCount: 2,
          chapterBuilder: (c) => BookChapterLoaded(_chapterBlocks(c)),
          showPageControls: true,
          onLocatorChanged: reported.add,
        ),
        size: size,
      );
      await tester.pumpAndSettle();

      final prev = find.byKey(const ValueKey('book_page_previous'));
      final next = find.byKey(const ValueKey('book_page_next'));
      expect(prev, findsOneWidget);
      expect(next, findsOneWidget);

      // Previous is disabled at the start of the book.
      expect(tester.widget<QuarkBarIconButton>(prev).onPressed, isNull);
      expect(tester.widget<QuarkBarIconButton>(next).onPressed, isNotNull);

      await expectTapTargetGuidelines(tester);

      await tester.tap(next);
      await tester.pumpAndSettle();
      expect(reported, hasLength(1));
      expect(tester.widget<QuarkBarIconButton>(prev).onPressed, isNotNull);

      await tester.tap(prev);
      await tester.pumpAndSettle();
      expect(reported.last, const BookLocator(chapter: 0, block: 0, offset: 0));
    },
  );

  testWidgets(
    'slide animates normally and skips motion under MediaQuery disableAnimations',
    (tester) async {
      final controller = QuarkBookViewController();
      await pumpAt(
        tester,
        QuarkBookView(
          chapterCount: 2,
          chapterBuilder: (c) => BookChapterLoaded(_chapterBlocks(c)),
          controller: controller,
        ),
        size: narrowViewport,
      );
      await tester.pumpAndSettle();

      controller.nextPage();
      await tester.pump(const Duration(milliseconds: 50));
      expect(tester.hasRunningAnimations, isTrue);
      await tester.pumpAndSettle();
      expect(tester.hasRunningAnimations, isFalse);

      // Now under MediaQuery.disableAnimations = true.
      final reducedController = QuarkBookViewController();
      await pumpAt(
        tester,
        MediaQuery(
          data: const MediaQueryData(disableAnimations: true),
          child: QuarkBookView(
            chapterCount: 2,
            chapterBuilder: (c) => BookChapterLoaded(_chapterBlocks(c)),
            controller: reducedController,
          ),
        ),
        size: narrowViewport,
      );
      await tester.pumpAndSettle();

      reducedController.nextPage();
      await tester.pump();
      expect(tester.hasRunningAnimations, isFalse);
    },
  );

  testWidgets(
    'skips motion under platform reduceMotion accessibility feature',
    (tester) async {
      reduceMotion(tester);
      final controller = QuarkBookViewController();
      final reported = <BookLocator>[];
      await pumpAt(
        tester,
        QuarkBookView(
          chapterCount: 2,
          chapterBuilder: (c) => BookChapterLoaded(_chapterBlocks(c)),
          controller: controller,
          onLocatorChanged: reported.add,
        ),
        size: narrowViewport,
      );
      await tester.pumpAndSettle();

      controller.nextPage();
      await tester.pump();
      expect(reported, hasLength(1));
      expect(tester.hasRunningAnimations, isFalse);
    },
  );

  testWidgets('crosses chapter boundaries forward and back cleanly', (
    tester,
  ) async {
    final reported = <BookLocator>[];
    final controller = QuarkBookViewController();
    await pumpAt(
      tester,
      MediaQuery(
        data: const MediaQueryData(disableAnimations: true),
        child: QuarkBookView(
          chapterCount: 2,
          chapterBuilder: (c) => BookChapterLoaded(_chapterBlocks(c, count: 3)),
          controller: controller,
          onLocatorChanged: reported.add,
        ),
      ),
      size: narrowViewport,
    );
    await tester.pumpAndSettle();

    expect(find.text('Chapter 1'), findsOneWidget);
    // Turn forward until chapter 2 appears.
    for (var i = 0; i < 6 && find.text('Chapter 2').evaluate().isEmpty; i++) {
      controller.nextPage();
      await tester.pump();
    }
    expect(find.text('Chapter 2'), findsOneWidget);
    expect(reported.last.chapter, 1);

    // Turn back into chapter 1.
    controller.previousPage();
    await tester.pump();
    expect(reported.last.chapter, 0);
  });

  testWidgets('explicit pageBreak starts a new page', (tester) async {
    const blocks = [
      QuarkDocumentParagraph(
        runs: [QuarkDocumentRun(text: 'Before the break.')],
        characters: 17,
      ),
      QuarkDocumentPageBreak(),
      QuarkDocumentParagraph(
        runs: [QuarkDocumentRun(text: 'After the break.')],
        characters: 16,
      ),
    ];
    final controller = QuarkBookViewController();
    await pumpAt(
      tester,
      MediaQuery(
        data: const MediaQueryData(disableAnimations: true),
        child: QuarkBookView(
          chapterCount: 1,
          chapterBuilder: (_) => const BookChapterLoaded(blocks),
          controller: controller,
        ),
      ),
      size: narrowViewport,
    );
    await tester.pumpAndSettle();

    expect(find.text('Before the break.'), findsOneWidget);
    expect(find.text('After the break.'), findsNothing);

    controller.nextPage();
    await tester.pump();
    expect(find.text('Before the break.'), findsNothing);
    expect(find.text('After the break.'), findsOneWidget);
  });

  testWidgets(
    'Moby-Dick longest chapter: turning forward never waits on layout or shows a loader after the first page',
    (tester) async {
      final blocks = _loadMobyDickLongestChapter();
      expect(
        blocks.length,
        greaterThan(200),
        reason: 'Longest Moby-Dick chapter should contain 200+ blocks',
      );

      final controller = QuarkBookViewController();
      final reported = <BookLocator>[];
      await pumpAt(
        tester,
        MediaQuery(
          data: const MediaQueryData(disableAnimations: true),
          child: QuarkBookView(
            chapterCount: 1,
            chapterBuilder: (_) => BookChapterLoaded(blocks),
            controller: controller,
            onLocatorChanged: reported.add,
          ),
        ),
        size: narrowViewport,
      );
      // First page renders immediately with no loader.
      expect(find.byType(QuarkLoader), findsNothing);
      expect(find.byKey(const ValueKey('book_page_0')), findsOneWidget);

      // Pump a few frames as the reader reads the first page so background
      // chunked pagination gets ahead of the reader, then turn forward through
      // the entire chapter.
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }

      var turns = 0;
      BookLocator? previous;
      while (turns < 1000) {
        final beforeCount = reported.length;
        controller.nextPage();
        await tester.pump(const Duration(milliseconds: 16));

        expect(
          find.byType(QuarkLoader),
          findsNothing,
          reason: 'Turn $turns must never show a loader',
        );
        expect(tester.takeException(), isNull);

        if (reported.length == beforeCount) break;
        final current = reported.last;
        if (previous != null) {
          expect(
            current.block > previous.block ||
                (current.block == previous.block &&
                    current.offset > previous.offset),
            isTrue,
            reason: 'Locator must advance monotonically on turn $turns',
          );
        }
        previous = current;
        turns++;
      }

      expect(
        turns,
        greaterThan(40),
        reason: 'Longest Moby-Dick chapter should span dozens of phone pages',
      );
      expect(
        reported.last.block,
        greaterThan(blocks.length - 10),
        reason: 'Forward turns should reach the end of the chapter',
      );
    },
  );

  testWidgets(
    'rotating between portrait, landscape, and two-page keeps the same text and locator',
    (tester) async {
      final blocks = _chapterBlocks(0, count: 24);
      final reported = <BookLocator>[];
      final controller = QuarkBookViewController();

      Future<void> pumpAtSize(Size size) => pumpAt(
        tester,
        MediaQuery(
          data: const MediaQueryData(disableAnimations: true),
          child: QuarkBookView(
            chapterCount: 1,
            chapterBuilder: (_) => BookChapterLoaded(blocks),
            controller: controller,
            onLocatorChanged: reported.add,
          ),
        ),
        size: size,
      );

      await pumpAtSize(narrowViewport);
      await tester.pumpAndSettle();
      controller.nextPage();
      await tester.pump();
      controller.nextPage();
      await tester.pump();

      final anchor = reported.last;
      final paragraph = blocks[anchor.block] as QuarkDocumentParagraph;
      final text = paragraph.runs.map((r) => r.text).join();
      final snippet = text.substring(
        anchor.offset,
        (anchor.offset + 18).clamp(anchor.offset, text.length),
      );

      // Rotate phone to landscape (640x360), then widen to two-page (1280x800),
      // then return to portrait (360x640).
      for (final nextSize in [
        const Size(640, 360),
        wideViewport,
        narrowViewport,
      ]) {
        await pumpAtSize(nextSize);
        await tester.pumpAndSettle();
        expect(reported.last, anchor);
        expect(
          _renderedTextIn(tester, find.byType(QuarkBookView)),
          contains(snippet),
        );
        expect(tester.takeException(), isNull);
      }
    },
  );

  testWidgets('switching between paged and scrolling preserves the locator', (
    tester,
  ) async {
    final blocks = _chapterBlocks(0, count: 24);
    final controller = QuarkBookViewController();
    final reported = <BookLocator>[];

    Future<void> pumpMode(BookReadingMode mode) => pumpAt(
      tester,
      MediaQuery(
        data: const MediaQueryData(disableAnimations: true),
        child: QuarkBookView(
          chapterCount: 1,
          chapterBuilder: (_) => BookChapterLoaded(blocks),
          mode: mode,
          controller: controller,
          onLocatorChanged: reported.add,
        ),
      ),
      size: narrowViewport,
    );

    await pumpMode(BookReadingMode.paged);
    await tester.pumpAndSettle();
    controller.nextPage();
    await tester.pump();
    final target = reported.last;
    expect(target.block, greaterThan(0));

    await pumpMode(BookReadingMode.scrolling);
    await tester.pump();
    await tester.pump();
    expect(
      find.byKey(ValueKey('book_block_0_${target.block}')),
      findsOneWidget,
    );

    await pumpMode(BookReadingMode.paged);
    await tester.pumpAndSettle();
    final pagedKey = target.offset > 0
        ? ValueKey('book_block_0_${target.block}_${target.offset}')
        : ValueKey('book_block_0_${target.block}');
    expect(find.byKey(pagedKey), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'turning back into a loading chapter lands on its last page once loaded',
    (tester) async {
      final blocks0 = _chapterBlocks(0, count: 16);
      final blocks1 = _chapterBlocks(1, count: 6);
      var chapter0Loaded = false;
      final controller = QuarkBookViewController();

      Future<void> pump() => pumpAt(
        tester,
        MediaQuery(
          data: const MediaQueryData(disableAnimations: true),
          child: QuarkBookView(
            chapterCount: 2,
            initialLocator: const BookLocator(chapter: 1),
            chapterBuilder: (c) => c == 0
                ? (chapter0Loaded
                      ? BookChapterLoaded(blocks0)
                      : const BookChapterLoading())
                : BookChapterLoaded(blocks1),
            controller: controller,
          ),
        ),
        size: narrowViewport,
      );

      await pump();
      await tester.pump();
      expect(find.text('Chapter 2'), findsOneWidget);

      // Step backward into chapter 0 while it is still loading.
      controller.previousPage();
      await tester.pump();
      expect(
        find.byKey(const ValueKey('book_chapter_placeholder_0')),
        findsOneWidget,
      );

      // Chapter 0 finishes loading: should land on its last page, not page 0.
      chapter0Loaded = true;
      await pump();
      await tester.pumpAndSettle();
      expect(find.text('Chapter 1'), findsNothing);
      final lastBlockKeyPrefix = 'book_block_0_${blocks0.length - 1}';
      expect(
        find.byWidgetPredicate(
          (w) =>
              w.key is ValueKey<String> &&
              ((w.key! as ValueKey<String>).value == lastBlockKeyPrefix ||
                  (w.key! as ValueKey<String>).value.startsWith(
                    '${lastBlockKeyPrefix}_',
                  )),
        ),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testBothViewports(
    'footer appears only on the final page of the last chapter',
    (tester, size) async {
      final controller = QuarkBookViewController();
      await pumpAt(
        tester,
        MediaQuery(
          data: const MediaQueryData(disableAnimations: true),
          child: QuarkBookView(
            chapterCount: 2,
            chapterBuilder: (c) => BookChapterLoaded([
              QuarkDocumentHeading(
                level: 1,
                runs: [QuarkDocumentRun(text: 'Chapter ${c + 1}')],
                characters: 9,
              ),
              QuarkDocumentParagraph(
                runs: [
                  QuarkDocumentRun(text: 'Short text of chapter ${c + 1}.'),
                ],
                characters: 26,
              ),
            ]),
            controller: controller,
            footer: const Padding(
              padding: EdgeInsets.only(top: 16),
              child: Text('Next in series', key: ValueKey('paged_footer')),
            ),
          ),
        ),
        size: size,
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('paged_footer')), findsNothing);

      controller.nextPage();
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('paged_footer')), findsOneWidget);
      expect(tester.takeException(), isNull);

      controller.previousPage();
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('paged_footer')), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('reports real page metrics as pages turn and text size changes', (
    tester,
  ) async {
    final controller = QuarkBookViewController();
    final reported = <BookPageMetrics>[];
    final longChapter = [
      for (var i = 0; i < 40; i++)
        QuarkDocumentParagraph(
          runs: [
            QuarkDocumentRun(
              text:
                  'Paragraph $i carries enough words across several lines '
                  'so that a single chapter spans multiple screen pages on a '
                  'phone viewport.',
            ),
          ],
          characters: 130,
        ),
    ];

    Future<void> pumpStyle(BookReaderStyle style) => pumpAt(
      tester,
      MediaQuery(
        data: const MediaQueryData(disableAnimations: true),
        child: QuarkBookView(
          chapterCount: 2,
          chapterBuilder: (c) => BookChapterLoaded(longChapter),
          controller: controller,
          style: style,
          onPageMetricsChanged: reported.add,
        ),
      ),
      size: narrowViewport,
    );

    await pumpStyle(const BookReaderStyle(fontSize: 16));
    await tester.pumpAndSettle();

    expect(reported, isNotEmpty);
    final initial = reported.last;
    expect(initial.chapter, 0);
    expect(initial.pageInChapter, 0);
    expect(initial.chapterComplete, isTrue);
    expect(initial.chapterPageCount, greaterThan(1));
    expect(initial.knownChapterPages[0], initial.chapterPageCount);

    controller.nextPage();
    await tester.pumpAndSettle();
    expect(reported.last.pageInChapter, 1);

    // Increasing font size re-paginates into more real pages and replaces the
    // old layout's chapter counts.
    await pumpStyle(const BookReaderStyle(fontSize: 32));
    await tester.pumpAndSettle();
    expect(reported.last.chapterComplete, isTrue);
    expect(
      reported.last.chapterPageCount,
      greaterThan(initial.chapterPageCount),
    );
    expect(reported.last.knownChapterPages[0], reported.last.chapterPageCount);
    expect(reported.last.currentPageWords, greaterThan(0));
  });

  testWidgets('reports exact word count on the visible page and honors '
      'tapToTurn', (tester) async {
    final controller = QuarkBookViewController();
    final reported = <BookPageMetrics>[];
    final twoParagraphs = [
      const QuarkDocumentParagraph(
        runs: [
          QuarkDocumentRun(text: 'One two '),
          QuarkDocumentRun(text: 'un', italic: true),
          QuarkDocumentRun(text: 'broken four.'),
        ],
        characters: 23,
      ),
    ];

    await pumpAt(
      tester,
      MediaQuery(
        data: const MediaQueryData(disableAnimations: true),
        child: QuarkBookView(
          chapterCount: 2,
          chapterBuilder: (c) => BookChapterLoaded(twoParagraphs),
          controller: controller,
          tapToTurn: false,
          onPageMetricsChanged: reported.add,
        ),
      ),
      size: narrowViewport,
    );
    await tester.pumpAndSettle();

    // "One", "two", "unbroken" (styled split of one word), "four." = 4 words.
    expect(reported.last.currentPageWords, 4);
    expect(reported.last.isLastPageInChapter, isTrue);

    // Tapping the right third does not turn the page while tapToTurn is false.
    await tester.tapAt(const Offset(340, 300));
    await tester.pumpAndSettle();
    expect(reported.last.chapter, 0);
  });

  testWidgets('scrolling mode scrollBy advances and reports book end', (
    tester,
  ) async {
    final controller = QuarkBookViewController();
    final blocks = [
      for (var i = 0; i < 12; i++)
        QuarkDocumentParagraph(
          runs: [
            QuarkDocumentRun(
              text:
                  'Scrolling paragraph $i has enough text to make the chapter '
                  'taller than the viewport so scrollBy can move forward.',
            ),
          ],
          characters: 115,
        ),
    ];

    await pumpAt(
      tester,
      QuarkBookView(
        chapterCount: 1,
        mode: BookReadingMode.scrolling,
        chapterBuilder: (_) => BookChapterLoaded(blocks),
        controller: controller,
      ),
      size: narrowViewport,
    );
    await tester.pumpAndSettle();

    final firstStep = controller.scrollBy(40);
    await tester.pump();
    expect(firstStep, BookScrollStepStatus.scrolled);

    final toEnd = controller.scrollBy(10000);
    await tester.pump();
    expect(toEnd, BookScrollStepStatus.reachedBookEnd);
  });

  testWidgets('book posture aligns the two-page spread across a vertical hinge '
      '(#6047)', (tester) async {
    const size = Size(951, 669);
    const hinge = Rect.fromLTRB(467, 0, 484, 669);
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      MaterialApp(
        theme: QuarkTheme.dark(themeColor: QuarkThemeColor.classic),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            displayFeatures: const [
              DisplayFeature(
                bounds: hinge,
                type: DisplayFeatureType.hinge,
                state: DisplayFeatureState.postureHalfOpened,
              ),
            ],
          ),
          child: child!,
        ),
        home: Scaffold(
          body: QuarkBookView(
            chapterCount: 1,
            showPageControls: true,
            chapterBuilder: (c) => BookChapterLoaded(_chapterBlocks(c)),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final leftPage = tester.getRect(find.byKey(const ValueKey('book_page_0')));
    final rightPage = tester.getRect(find.byKey(const ValueKey('book_page_1')));
    final prevBtn = tester.getRect(
      find.byKey(const ValueKey('book_page_previous')),
    );
    final nextBtn = tester.getRect(
      find.byKey(const ValueKey('book_page_next')),
    );
    expect(leftPage.right, lessThanOrEqualTo(hinge.left));
    expect(rightPage.left, greaterThanOrEqualTo(hinge.right));
    expect(prevBtn.overlaps(hinge), isFalse);
    expect(nextBtn.overlaps(hinge), isFalse);
    expect(tester.takeException(), isNull);
  });
}
