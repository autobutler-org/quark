// cspell:ignore OEBPS

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// The popup footnote sheet over a book's page (#4877): reader typography and
/// colors, height bound on a phone so the page stays visible, "Go to note",
/// links inside notes, and accessibility guidelines.
void main() {
  late List<String> events;

  setUp(() => events = []);

  const shortNote = [
    QuarkDocumentParagraph(
      note: 'fn1',
      anchors: ['fn1'],
      characters: 30,
      runs: [
        QuarkDocumentRun(text: 'By the old '),
        QuarkDocumentRun(text: 'statutory', italic: true),
        QuarkDocumentRun(text: ' law.'),
      ],
    ),
  ];

  final longNote = [
    for (var i = 0; i < 20; i++)
      QuarkDocumentParagraph(
        note: 'fn_long',
        characters: 90,
        runs: [
          QuarkDocumentRun(
            text:
                'Paragraph ${i + 1} of a very long scholarly footnote that '
                'continues across many lines of text.',
          ),
        ],
      ),
  ];

  Widget sheet({
    List<QuarkDocumentBlock> blocks = shortNote,
    BookReaderStyle style = BookReaderStyle.standard,
    bool showGoToNote = true,
    ValueChanged<String>? onLinkTap,
    ValueChanged<QuarkDocumentLocator>? onLocatorTap,
    ValueChanged<QuarkDocumentLocator>? onNoteTap,
    ValueChanged<QuarkDocumentImage>? onImageTap,
    QuarkDocumentImageBuilder? imageBuilder,
  }) => Align(
    alignment: Alignment.bottomCenter,
    child: QuarkBookNoteSheet(
      blocks: blocks,
      style: style,
      onClose: () => events.add('close'),
      onGoToNote: showGoToNote ? () => events.add('goToNote') : null,
      onLinkTap: onLinkTap,
      onLocatorTap: onLocatorTap,
      onNoteTap: onNoteTap,
      onImageTap: onImageTap,
      imageBuilder: imageBuilder,
    ),
  );

  final sheetFinder = find.byKey(const ValueKey('book_note_sheet'));

  testBothViewports('shows the note text at both viewports without overflow', (
    tester,
    size,
  ) async {
    await pumpAt(tester, sheet(), size: size);

    expect(sheetFinder, findsOneWidget);
    expect(find.text('Note'), findsOneWidget);
    expect(find.textContaining('statutory'), findsOneWidget);
    expect(find.byKey(const ValueKey('book_note_go_to')), findsOneWidget);
    expect(find.byKey(const ValueKey('book_note_close')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testBothViewports('never covers the whole page, even for a long note', (
    tester,
    size,
  ) async {
    await pumpAt(tester, sheet(blocks: longNote), size: size);

    final rect = tester.getRect(sheetFinder);
    expect(
      rect.height,
      lessThanOrEqualTo(
        size.height * QuarkBookNoteSheet.defaultMaxHeightFactor + 0.5,
      ),
    );
    expect(rect.height, lessThan(size.height * 0.5));
    if (size == wideViewport) {
      expect(rect.width, lessThanOrEqualTo(QuarkBookNoteSheet.maxWidth));
    } else {
      expect(rect.width, lessThanOrEqualTo(size.width));
    }
    expect(tester.takeException(), isNull);
  });

  testLargeText('survives 200% text scale without overflow', (
    tester,
    size,
  ) async {
    await pumpAt(tester, sheet(blocks: longNote), size: size);

    final rect = tester.getRect(sheetFinder);
    expect(rect.height, lessThan(size.height * 0.5));
    expect(tester.takeException(), isNull);
  });

  testWidgets('uses the reader font and colors when supplied', (tester) async {
    const sepia = Color(0xFFF4E6C9);
    const ink = Color(0xFF4A3520);
    const link = Color(0xFF8A3A0E);
    await pumpAt(
      tester,
      sheet(
        style: const BookReaderStyle(
          fontFamily: 'Newsreader',
          fontSize: 24,
          fontWeight: FontWeight.w600,
          pageColor: sepia,
          textColor: ink,
          linkColor: link,
        ),
      ),
    );

    final card = tester.widget<Material>(sheetFinder);
    expect(card.color, sepia);

    final bodyText = tester.widget<Text>(
      find
          .descendant(
            of: find.byKey(const ValueKey('book_note_block_0')),
            matching: find.byType(Text),
          )
          .first,
    );
    expect(bodyText.textSpan?.style?.fontFamily, 'Newsreader');
    expect(bodyText.textSpan?.style?.fontSize, 24);
    expect(bodyText.textSpan?.style?.fontWeight, FontWeight.w600);
    expect(bodyText.textSpan?.style?.color, ink);
  });

  for (final (label, brightness, tokens) in [
    ('dark', Brightness.dark, QuarkTokens.dark),
    ('light', Brightness.light, QuarkTokens.light),
  ]) {
    testWidgets('$label: colors come from the theme tokens by default', (
      tester,
    ) async {
      await pumpAt(tester, sheet(), brightness: brightness);

      final card = tester.widget<Material>(sheetFinder);
      expect(card.color, tokens.card);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('Go to note and Close fire their callbacks once each', (
    tester,
  ) async {
    await pumpAt(tester, sheet(), size: narrowViewport);

    await tester.tap(find.byKey(const ValueKey('book_note_go_to')));
    await tester.tap(find.byKey(const ValueKey('book_note_close')));
    expect(events, ['goToNote', 'close']);
  });

  testWidgets('omits Go to note when onGoToNote is null', (tester) async {
    await pumpAt(tester, sheet(showGoToNote: false), size: narrowViewport);
    expect(find.byKey(const ValueKey('book_note_go_to')), findsNothing);
  });

  testWidgets('reports links, nested notes, and pictures inside a note', (
    tester,
  ) async {
    final links = <String>[];
    final locators = <QuarkDocumentLocator>[];
    final notes = <QuarkDocumentLocator>[];
    final images = <QuarkDocumentImage>[];
    const blocks = [
      QuarkDocumentParagraph(
        note: 'fn1',
        characters: 30,
        runs: [
          QuarkDocumentRun(
            text: 'Web',
            link: 'https://example.com',
            linkIndex: 0,
          ),
          QuarkDocumentRun(text: ' '),
          QuarkDocumentRun(
            text: 'Ch2',
            locator: QuarkDocumentLocator(spine: 1, anchor: 'p1'),
            linkIndex: 1,
          ),
          QuarkDocumentRun(text: ' '),
          QuarkDocumentRun(
            text: '2',
            locator: QuarkDocumentLocator(spine: 0, anchor: 'fn2'),
            noteRef: true,
            linkIndex: 2,
          ),
        ],
      ),
      QuarkDocumentImage(
        note: 'fn1',
        part: 'OEBPS/diagram.png',
        alt: 'Diagram',
        width: 200,
        height: 100,
      ),
    ];

    await pumpAt(
      tester,
      sheet(
        blocks: blocks,
        onLinkTap: links.add,
        onLocatorTap: locators.add,
        onNoteTap: notes.add,
        onImageTap: images.add,
        imageBuilder: (_, _) => const ColoredBox(color: Colors.grey),
      ),
      size: wideViewport,
    );

    await tester.tap(find.byKey(const ValueKey('book_note_link_0')));
    await tester.tap(find.byKey(const ValueKey('book_note_link_1')));
    await tester.tap(find.byKey(const ValueKey('book_note_link_2')));
    await tester.tap(find.byKey(const ValueKey('book_note_block_1')));

    expect(links, ['https://example.com']);
    expect(locators, [const QuarkDocumentLocator(spine: 1, anchor: 'p1')]);
    expect(notes, [const QuarkDocumentLocator(spine: 0, anchor: 'fn2')]);
    expect(images.single.part, 'OEBPS/diagram.png');
  });

  testWidgets('every icon-only button carries a tooltip', (tester) async {
    await pumpAt(tester, sheet(), size: narrowViewport);
    for (final button in tester.widgetList<IconButton>(
      find.byType(IconButton),
    )) {
      expect(button.tooltip, isNotNull);
    }
  });

  testBothViewports('meets the tap target guidelines', (tester, size) async {
    await pumpAt(
      tester,
      Padding(padding: const EdgeInsets.all(8), child: sheet()),
      size: size,
    );
    await expectTapTargetGuidelines(tester);
  });
}
