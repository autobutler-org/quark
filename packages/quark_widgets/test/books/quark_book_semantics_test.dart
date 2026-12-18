// cspell:ignore loomings OEBPS

import 'dart:ui' show SemanticsAction;

import 'package:flutter/rendering.dart' show SemanticsNode;
import 'package:flutter/semantics.dart' show CustomSemanticsAction;
import 'package:flutter/services.dart' show SystemChannels;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

const _sentence =
    'Call me Ishmael. Some years ago, never mind how long precisely, having '
    'little or no money in my purse, and nothing particular to interest me on '
    'shore, I thought I would sail about a little and see the watery part of '
    'the world. ';

/// Collects every visible, unmerged leaf semantics node under [root] in
/// traversal order, matching the order a screen reader walks the page.
List<SemanticsNode> _leavesInOrder(SemanticsNode root) {
  final leaves = <SemanticsNode>[];
  void visit(SemanticsNode node) {
    if (node.isInvisible || node.isMergedIntoParent) return;
    final children = <SemanticsNode>[];
    node.visitChildren((child) {
      children.add(child);
      return true;
    });
    if (node.mergeAllDescendantsIntoThisNode || children.isEmpty) {
      final data = node.getSemanticsData();
      if (data.label.isNotEmpty ||
          data.value.isNotEmpty ||
          data.tooltip.isNotEmpty) {
        leaves.add(node);
      }
      return;
    }
    for (final child in children) {
      visit(child);
    }
  }

  visit(root);
  return leaves;
}

/// Finds the first semantics node in the tree under [root] matching [test].
SemanticsNode? _findNode(
  SemanticsNode root,
  bool Function(SemanticsNode node) test,
) {
  SemanticsNode? found;
  void visit(SemanticsNode node) {
    if (found != null) return;
    if (test(node)) {
      found = node;
      return;
    }
    node.visitChildren((child) {
      visit(child);
      return found == null;
    });
  }

  visit(root);
  return found;
}

List<QuarkDocumentBlock> _longChapter(int chapter, {int count = 18}) => [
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

/// Screen-reader semantics for `QuarkBookView` (#4914): paragraph reading
/// order, heading flags and levels, picture descriptions, link and note
/// semantics, and paged-mode page-turn actions and focus-past-end turns.
void main() {
  for (final mode in [BookReadingMode.scrolling, BookReadingMode.paged]) {
    group('${mode.name} mode', () {
      testWidgets(
        'paragraphs are one item each in reading order and headings carry header flags',
        (tester) async {
          final semantics = tester.ensureSemantics();

          final blocks = <QuarkDocumentBlock>[
            const QuarkDocumentHeading(
              level: 1,
              runs: [QuarkDocumentRun(text: 'Chapter 1: Loomings')],
              characters: 19,
            ),
            const QuarkDocumentParagraph(
              runs: [
                QuarkDocumentRun(text: 'Call me '),
                QuarkDocumentRun(text: 'Ishmael', italic: true),
                QuarkDocumentRun(text: '.'),
              ],
              characters: 16,
            ),
            const QuarkDocumentHeading(
              level: 2,
              runs: [QuarkDocumentRun(text: 'Section 1.1')],
              characters: 11,
            ),
            const QuarkDocumentParagraph(
              runs: [
                QuarkDocumentRun(text: 'Small caps ', smallCaps: true),
                QuarkDocumentRun(text: 'stay one paragraph.'),
              ],
              characters: 30,
            ),
            const QuarkDocumentListItem(
              ordered: true,
              level: 0,
              marker: '1.',
              runs: [QuarkDocumentRun(text: 'First list item.')],
              characters: 16,
            ),
            const QuarkDocumentSceneBreak(),
            const QuarkDocumentParagraph(
              runs: [QuarkDocumentRun(text: 'After the break.')],
              characters: 16,
            ),
          ];

          await pumpAt(
            tester,
            QuarkBookView(
              chapterCount: 1,
              chapterBuilder: (_) => BookChapterLoaded(blocks),
              mode: mode,
              style: const BookReaderStyle(paragraphIndent: 1.5),
            ),
            size: wideViewport,
          );
          await tester.pumpAndSettle();

          final root = tester.getSemantics(find.byType(QuarkBookView));
          final leaves = _leavesInOrder(root);
          final labels = [for (final n in leaves) n.getSemanticsData().label];

          expect(labels, [
            'Chapter 1: Loomings',
            'Call me Ishmael.',
            'Section 1.1',
            'SMALL CAPS stay one paragraph.',
            '1.\nFirst list item.',
            'Scene break',
            'After the break.',
          ]);

          final h1 = leaves[0].getSemanticsData();
          expect(h1.flagsCollection.isHeader, isTrue);
          expect(h1.headingLevel, 1);

          final p1 = leaves[1].getSemanticsData();
          expect(p1.flagsCollection.isHeader, isFalse);

          final h2 = leaves[2].getSemanticsData();
          expect(h2.flagsCollection.isHeader, isTrue);
          expect(h2.headingLevel, 2);

          expect(
            leaves[0],
            matchesSemantics(label: 'Chapter 1: Loomings', isHeader: true),
          );
          expect(
            leaves[2],
            matchesSemantics(label: 'Section 1.1', isHeader: true),
          );
          expect(tester.takeException(), isNull);
          semantics.dispose();
        },
      );

      testWidgets(
        'pictures announce their descriptions meaningfully with image semantics',
        (tester) async {
          final semantics = tester.ensureSemantics();

          final tapped = <QuarkDocumentImage>[];
          const blocks = <QuarkDocumentBlock>[
            QuarkDocumentImage(
              part: 'OEBPS/whale.png',
              alt: 'A white whale breaching at dawn',
              width: 300,
              height: 120,
            ),
            QuarkDocumentImage(
              part: 'OEBPS/ornament.png',
              alt: '',
              width: 200,
              height: 80,
            ),
            QuarkDocumentImage(external: true, alt: 'Publisher crest'),
          ];

          await pumpAt(
            tester,
            QuarkBookView(
              chapterCount: 1,
              chapterBuilder: (_) => const BookChapterLoaded(blocks),
              mode: mode,
              onImageTap: tapped.add,
              imageBuilder: (_, _) => const ColoredBox(color: Colors.grey),
            ),
            size: wideViewport,
          );
          await tester.pumpAndSettle();

          final whale = tester
              .getSemantics(find.byKey(const ValueKey('book_block_0_0')))
              .getSemanticsData();
          expect(whale.flagsCollection.isImage, isTrue);
          expect(whale.label, 'A white whale breaching at dawn');
          expect(whale.hasAction(SemanticsAction.tap), isTrue);

          final unnamed = tester
              .getSemantics(find.byKey(const ValueKey('book_block_0_1')))
              .getSemanticsData();
          expect(unnamed.flagsCollection.isImage, isTrue);
          expect(unnamed.label, 'Picture');
          expect(unnamed.hasAction(SemanticsAction.tap), isTrue);

          final externalImg = tester
              .getSemantics(find.byKey(const ValueKey('book_block_0_2')))
              .getSemanticsData();
          expect(externalImg.flagsCollection.isImage, isTrue);
          expect(
            externalImg.label,
            'Publisher crest (external image not shown)',
          );

          // Semantic tap activates onImageTap.
          final whaleNode = tester.getSemantics(
            find.byKey(const ValueKey('book_block_0_0')),
          );
          tester.binding.renderViews.first.owner!.semanticsOwner!.performAction(
            whaleNode.id,
            SemanticsAction.tap,
          );
          await tester.pump();
          expect(tapped.map((i) => i.part), ['OEBPS/whale.png']);
          semantics.dispose();
        },
      );

      testWidgets(
        'in-book links, footnotes, and external links are reachable and announce what they are',
        (tester) async {
          final semantics = tester.ensureSemantics();

          final webLinks = <String>[];
          final locators = <QuarkDocumentLocator>[];
          final notes = <QuarkDocumentLocator>[];
          final chapter = QuarkDocument.parse('''
{"type":"meta","version":1,"format":"epub"}
{"type":"paragraph","characters":60,"runs":[{"text":"See "},{"text":"the web","link":"https://example.com"},{"text":", "},{"text":"Loomings","locator":{"spine":1,"anchor":"loomings"}},{"text":" and a footnote"},{"text":"1","locator":{"spine":0,"anchor":"fn1"},"noteRef":true},{"text":"."}]}
{"type":"end","truncated":false,"words":10,"characters":60,"paragraphs":1,"warnings":[]}
''');

          await pumpAt(
            tester,
            QuarkBookView(
              chapterCount: 2,
              chapterBuilder: (c) => c == 0
                  ? BookChapterLoaded(chapter.blocks)
                  : const BookChapterLoaded([]),
              mode: mode,
              onLinkTap: webLinks.add,
              onLocatorTap: locators.add,
              onNoteTap: notes.add,
            ),
            size: wideViewport,
          );
          await tester.pumpAndSettle();

          final webNode = tester.getSemantics(
            find.byKey(const ValueKey('book_link_0_0')),
          );
          final webData = webNode.getSemanticsData();
          expect(webData.flagsCollection.isLink, isTrue);
          expect(webData.label, 'the web');
          expect(webData.hint, 'External link');
          expect(webData.linkUrl, Uri.parse('https://example.com'));
          expect(webData.hasAction(SemanticsAction.tap), isTrue);

          final inBookNode = tester.getSemantics(
            find.byKey(const ValueKey('book_link_0_1')),
          );
          final inBookData = inBookNode.getSemanticsData();
          expect(inBookData.flagsCollection.isLink, isTrue);
          expect(inBookData.label, 'Loomings');
          expect(inBookData.hint, 'In-book link');
          expect(inBookData.hasAction(SemanticsAction.tap), isTrue);

          final noteNode = tester.getSemantics(
            find.byKey(const ValueKey('book_link_0_2')),
          );
          final noteData = noteNode.getSemanticsData();
          expect(noteData.flagsCollection.isLink, isTrue);
          expect(noteData.label, 'Note 1');
          expect(noteData.hasAction(SemanticsAction.tap), isTrue);

          final owner = tester.binding.renderViews.first.owner!.semanticsOwner!;
          owner.performAction(webNode.id, SemanticsAction.tap);
          owner.performAction(inBookNode.id, SemanticsAction.tap);
          owner.performAction(noteNode.id, SemanticsAction.tap);
          await tester.pump();

          expect(webLinks, ['https://example.com']);
          expect(locators, [
            const QuarkDocumentLocator(spine: 1, anchor: 'loomings'),
          ]);
          expect(notes, [const QuarkDocumentLocator(spine: 0, anchor: 'fn1')]);
          semantics.dispose();
        },
      );
    });
  }

  group('paged mode turning', () {
    testWidgets(
      'exposes Next page and Previous page custom semantics actions and scroll actions',
      (tester) async {
        final semantics = tester.ensureSemantics();

        final accessibilityEvents = <Map<Object?, Object?>>[];
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockDecodedMessageHandler<dynamic>(
              SystemChannels.accessibility,
              (message) async {
                if (message is Map<Object?, Object?>) {
                  accessibilityEvents.add(message);
                }
                return null;
              },
            );
        addTearDown(
          () => TestDefaultBinaryMessengerBinding
              .instance
              .defaultBinaryMessenger
              .setMockDecodedMessageHandler<dynamic>(
                SystemChannels.accessibility,
                null,
              ),
        );

        final locators = <BookLocator>[];
        await pumpAt(
          tester,
          QuarkBookView(
            chapterCount: 2,
            chapterBuilder: (c) => BookChapterLoaded(_longChapter(c, count: 8)),
            onLocatorChanged: locators.add,
          ),
          size: narrowViewport,
        );
        await tester.pumpAndSettle();

        final nextActionId = CustomSemanticsAction.getIdentifier(
          const CustomSemanticsAction(label: 'Next page'),
        );
        final prevActionId = CustomSemanticsAction.getIdentifier(
          const CustomSemanticsAction(label: 'Previous page'),
        );

        SemanticsNode? findActionHost() => _findNode(
          tester.getSemantics(find.byType(QuarkBookView)),
          (n) =>
              n.getSemanticsData().customSemanticsActionIds?.isNotEmpty == true,
        );

        // First page: Next page only, scrollLeft only.
        final firstHost = findActionHost()!;
        expect(
          firstHost.getSemanticsData().customSemanticsActionIds,
          contains(nextActionId),
        );
        expect(
          firstHost.getSemanticsData().customSemanticsActionIds,
          isNot(contains(prevActionId)),
        );
        expect(
          firstHost.getSemanticsData().hasAction(SemanticsAction.scrollLeft),
          isTrue,
        );
        expect(
          firstHost.getSemanticsData().hasAction(SemanticsAction.scrollRight),
          isFalse,
        );

        // Perform "Next page" custom action -> advances page & focuses first slice.
        accessibilityEvents.clear();
        tester.binding.renderViews.first.owner!.semanticsOwner!.performAction(
          firstHost.id,
          SemanticsAction.customAction,
          nextActionId,
        );
        await tester.pumpAndSettle();

        expect(locators, isNotEmpty);
        expect(locators.last.block, greaterThan(0));
        expect(
          accessibilityEvents.any((e) => e['type'] == 'focus'),
          isTrue,
          reason: 'turning via semantics should focus the new page start',
        );

        // Middle page: both Next page and Previous page are offered.
        final middleHost = findActionHost()!;
        expect(
          middleHost.getSemanticsData().customSemanticsActionIds,
          containsAll([nextActionId, prevActionId]),
        );

        // Perform "Previous page" custom action -> returns to page 0.
        tester.binding.renderViews.first.owner!.semanticsOwner!.performAction(
          middleHost.id,
          SemanticsAction.customAction,
          prevActionId,
        );
        await tester.pumpAndSettle();
        expect(locators.last, const BookLocator(chapter: 0, block: 0));

        // 3-finger swipe left (scrollLeft) advances, scrollRight turns back.
        tester.binding.renderViews.first.owner!.semanticsOwner!.performAction(
          findActionHost()!.id,
          SemanticsAction.scrollLeft,
        );
        await tester.pumpAndSettle();
        expect(locators.last.block, greaterThan(0));

        tester.binding.renderViews.first.owner!.semanticsOwner!.performAction(
          findActionHost()!.id,
          SemanticsAction.scrollRight,
        );
        await tester.pumpAndSettle();
        expect(locators.last, const BookLocator(chapter: 0, block: 0));
        semantics.dispose();
      },
    );

    testWidgets(
      'moving semantics focus past the last item on a page turns the page and focuses the next',
      (tester) async {
        final semantics = tester.ensureSemantics();

        final accessibilityEvents = <Map<Object?, Object?>>[];
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockDecodedMessageHandler<dynamic>(
              SystemChannels.accessibility,
              (message) async {
                if (message is Map<Object?, Object?>) {
                  accessibilityEvents.add(message);
                }
                return null;
              },
            );
        addTearDown(
          () => TestDefaultBinaryMessengerBinding
              .instance
              .defaultBinaryMessenger
              .setMockDecodedMessageHandler<dynamic>(
                SystemChannels.accessibility,
                null,
              ),
        );

        final locators = <BookLocator>[];
        await pumpAt(
          tester,
          QuarkBookView(
            chapterCount: 2,
            chapterBuilder: (c) => BookChapterLoaded(_longChapter(c, count: 6)),
            showPageControls: true,
            onLocatorChanged: locators.add,
          ),
          size: narrowViewport,
        );
        await tester.pumpAndSettle();

        // Sentinel sits immediately after the last item on the page and before
        // the bottom Previous/Next page buttons.
        final root = tester
            .binding
            .renderViews
            .first
            .owner!
            .semanticsOwner!
            .rootSemanticsNode!;
        final leaves = _leavesInOrder(root);
        final sentinel = tester.getSemantics(
          find.byKey(const ValueKey('book_page_focus_next_0_0')),
        );
        final sentinelIndex = leaves.indexWhere((n) => n.id == sentinel.id);
        final prevButtonIndex = leaves.indexWhere(
          (n) => n.getSemanticsData().tooltip == 'Previous page',
        );
        final nextButtonIndex = leaves.indexWhere(
          (n) =>
              n.getSemanticsData().tooltip == 'Next page' &&
              n.getSemanticsData().flagsCollection.isButton,
        );
        expect(sentinelIndex, greaterThan(0));
        expect(prevButtonIndex, greaterThan(sentinelIndex));
        expect(nextButtonIndex, greaterThan(prevButtonIndex));

        // Focusing the sentinel turns to the next page and sends FocusSemanticEvent.
        accessibilityEvents.clear();
        tester.binding.renderViews.first.owner!.semanticsOwner!.performAction(
          sentinel.id,
          SemanticsAction.didGainAccessibilityFocus,
        );
        await tester.pumpAndSettle();

        expect(locators, isNotEmpty);
        expect(locators.last.block, greaterThan(0));
        expect(accessibilityEvents.any((e) => e['type'] == 'focus'), isTrue);

        // Moving backward from the bottom Previous page button onto the sentinel
        // does not spuriously advance another page.
        final countBefore = locators.length;
        final prevNode = _findNode(
          tester
              .binding
              .renderViews
              .first
              .owner!
              .semanticsOwner!
              .rootSemanticsNode!,
          (n) => n.getSemanticsData().tooltip == 'Previous page',
        )!;
        tester.binding.renderViews.first.owner!.semanticsOwner!.performAction(
          prevNode.id,
          SemanticsAction.didGainAccessibilityFocus,
        );
        await tester.pump();

        final nextSentinel = _findNode(
          tester.getSemantics(find.byType(QuarkBookView)),
          (n) =>
              n.getSemanticsData().label == 'Next page' &&
              !n.getSemanticsData().flagsCollection.isButton &&
              n.getSemanticsData().hasAction(
                SemanticsAction.didGainAccessibilityFocus,
              ),
        );
        expect(nextSentinel, isNotNull);
        tester.binding.renderViews.first.owner!.semanticsOwner!.performAction(
          nextSentinel!.id,
          SemanticsAction.didGainAccessibilityFocus,
        );
        await tester.pumpAndSettle();
        expect(locators.length, countBefore);
        semantics.dispose();
      },
    );

    testWidgets(
      'last page of the book exposes Previous page only and no focus-next sentinel',
      (tester) async {
        final semantics = tester.ensureSemantics();

        final controller = QuarkBookViewController();
        await pumpAt(
          tester,
          QuarkBookView(
            chapterCount: 2,
            chapterBuilder: (c) => BookChapterLoaded([
              QuarkDocumentHeading(
                level: 1,
                runs: [QuarkDocumentRun(text: 'Chapter ${c + 1}')],
                characters: 9,
              ),
              QuarkDocumentParagraph(
                runs: [QuarkDocumentRun(text: 'Short chapter ${c + 1}.')],
                characters: 16,
              ),
            ]),
            controller: controller,
          ),
          size: narrowViewport,
        );
        await tester.pumpAndSettle();

        controller.jumpTo(const BookLocator(chapter: 1));
        await tester.pumpAndSettle();

        final nextActionId = CustomSemanticsAction.getIdentifier(
          const CustomSemanticsAction(label: 'Next page'),
        );
        final prevActionId = CustomSemanticsAction.getIdentifier(
          const CustomSemanticsAction(label: 'Previous page'),
        );
        final host = _findNode(
          tester.getSemantics(find.byType(QuarkBookView)),
          (n) =>
              n.getSemanticsData().customSemanticsActionIds?.isNotEmpty == true,
        )!;
        expect(
          host.getSemanticsData().customSemanticsActionIds,
          contains(prevActionId),
        );
        expect(
          host.getSemanticsData().customSemanticsActionIds,
          isNot(contains(nextActionId)),
        );
        expect(
          find.byKey(const ValueKey('book_page_focus_next_1_0')),
          findsNothing,
        );
        semantics.dispose();
      },
    );

    testWidgets(
      'two-page wide spread keeps left-page items before right-page items in reading order',
      (tester) async {
        final semantics = tester.ensureSemantics();

        await pumpAt(
          tester,
          QuarkBookView(
            chapterCount: 2,
            chapterBuilder: (c) =>
                BookChapterLoaded(_longChapter(c, count: 16)),
          ),
          size: wideViewport,
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const ValueKey('book_page_0')), findsOneWidget);
        expect(find.byKey(const ValueKey('book_page_1')), findsOneWidget);

        final root = tester.getSemantics(find.byType(QuarkBookView));
        final leaves = _leavesInOrder(root);
        final labels = [
          for (final n in leaves)
            if (n.getSemanticsData().label != 'Next page')
              n.getSemanticsData().label,
        ];
        expect(labels.first, 'Chapter 1');

        final leftLabels = _leavesInOrder(
          tester.getSemantics(find.byKey(const ValueKey('book_page_0'))),
        ).map((n) => n.getSemanticsData().label).toList();
        final rightLabels = _leavesInOrder(
          tester.getSemantics(find.byKey(const ValueKey('book_page_1'))),
        ).map((n) => n.getSemanticsData().label).toList();
        expect(leftLabels, isNotEmpty);
        expect(rightLabels, isNotEmpty);
        expect(labels, [...leftLabels, ...rightLabels]);

        semantics.dispose();
      },
    );

    testBothViewports(
      'paged mode with page controls meets tap target guidelines',
      (tester, size) async {
        await pumpAt(
          tester,
          Padding(
            padding: const EdgeInsets.all(16),
            child: QuarkBookView(
              chapterCount: 2,
              chapterBuilder: (c) =>
                  BookChapterLoaded(_longChapter(c, count: 6)),
              showPageControls: true,
            ),
          ),
          size: size,
        );
        await tester.pumpAndSettle();
        await expectTapTargetGuidelines(tester);
      },
    );
  });
}
