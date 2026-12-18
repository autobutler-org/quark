import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// A book's table of contents (#4846): nested entries indented under their
/// parent, the entry the reader is in marked and scrolled into view, taps,
/// and a book without contents.
void main() {
  late List<BookContentsEntry> selected;
  late int closed;

  setUp(() {
    selected = [];
    closed = 0;
  });

  const nested = [
    BookContentsEntry(title: 'Cover', chapter: 0),
    BookContentsEntry(
      title: 'Part One',
      chapter: -1,
      children: [
        BookContentsEntry(title: 'The Old Sea-dog', chapter: 1),
        BookContentsEntry(
          title: 'Black Dog',
          chapter: 2,
          anchor: 'dog',
          children: [BookContentsEntry(title: 'A note', chapter: 2)],
        ),
      ],
    ),
    BookContentsEntry(title: 'Part Two', chapter: 4),
  ];

  Widget contents({
    List<BookContentsEntry> entries = nested,
    int currentChapter = 0,
    bool isOpen = true,
  }) => QuarkBookContents(
    isOpen: isOpen,
    page: const SizedBox.expand(key: ValueKey('page')),
    entries: entries,
    currentChapter: currentChapter,
    onSelect: selected.add,
    onClose: () => closed++,
  );

  Finder entry(int index) => find.byKey(ValueKey('book_contents_entry_$index'));

  test('flatten lists every entry in reading order with its depth', () {
    final flat = BookContentsEntry.flatten(nested);
    expect(
      [for (final item in flat) item.entry.title],
      [
        'Cover',
        'Part One',
        'The Old Sea-dog',
        'Black Dog',
        'A note',
        'Part Two',
      ],
    );
    expect([for (final item in flat) item.depth], [0, 0, 1, 1, 2, 0]);
  });

  test('the current entry is the latest at or before the chapter', () {
    final flat = BookContentsEntry.flatten(nested);
    expect(BookContentsEntry.currentIn(flat, 0), 0);
    expect(BookContentsEntry.currentIn(flat, 1), 2);
    // Black Dog and the note under it both point at chapter 2; the more
    // deeply nested is marked.
    expect(BookContentsEntry.currentIn(flat, 2), 4);
    // Chapter 3 is not in the contents; the reader is still there.
    expect(BookContentsEntry.currentIn(flat, 3), 4);
    expect(BookContentsEntry.currentIn(flat, 9), 5);
    expect(
      BookContentsEntry.currentIn(
        BookContentsEntry.flatten(const [
          BookContentsEntry(title: 'Later', chapter: 3),
        ]),
        1,
      ),
      isNull,
    );
  });

  testBothViewports('shows nested entries indented under their parent', (
    tester,
    size,
  ) async {
    await pumpAt(tester, contents(), size: size);
    final part = tester.getTopLeft(find.text('Part One')).dx;
    final chapter = tester.getTopLeft(find.text('The Old Sea-dog')).dx;
    final note = tester.getTopLeft(find.text('A note')).dx;
    expect(chapter, greaterThan(part));
    expect(note, greaterThan(chapter));
    expect(tester.takeException(), isNull);
  });

  testBothViewports('marks the entry the reader is in', (tester, size) async {
    await pumpAt(tester, contents(currentChapter: 1), size: size);
    expect(
      find.bySemanticsLabel('The Old Sea-dog, where you are now'),
      findsOneWidget,
    );
    expect(find.bySemanticsLabel(RegExp('where you are now')), findsOneWidget);
    // The Old Sea-dog and Black Dog sit at the same depth; only the
    // current one is bold.
    final current = tester.widget<Text>(find.text('The Old Sea-dog'));
    final other = tester.widget<Text>(find.text('Black Dog'));
    expect(current.style?.fontWeight, FontWeight.w600);
    expect(other.style?.fontWeight, FontWeight.w400);
  });

  testBothViewports('scrolls the current entry into view in a long book', (
    tester,
    size,
  ) async {
    final long = [
      for (var i = 0; i < 80; i++)
        BookContentsEntry(title: 'Chapter ${i + 1}', chapter: i),
    ];
    await pumpAt(
      tester,
      contents(entries: long, currentChapter: 60),
      size: size,
    );
    await tester.pump();
    final panel = tester.getRect(
      find.byKey(const ValueKey('book_contents_panel')),
    );
    final current = tester.getRect(find.text('Chapter 61'));
    expect(panel.contains(current.center), isTrue);
    expect(panel.contains(tester.getCenter(find.text('Chapter 1'))), isFalse);
  });

  testBothViewports('never covers the page', (tester, size) async {
    final long = [
      for (var i = 0; i < 40; i++)
        BookContentsEntry(title: 'Chapter ${i + 1}', chapter: i),
    ];
    await pumpAt(tester, contents(entries: long), size: size);
    final page = tester.getRect(find.byKey(const ValueKey('page')));
    final panel = tester.getRect(
      find.byKey(const ValueKey('book_contents_panel')),
    );
    expect(page.overlaps(panel), isFalse);
    if (size == narrowViewport) {
      expect(
        panel.height,
        lessThanOrEqualTo(size.height * QuarkBookContents.maxHeightFactor),
      );
    } else {
      expect(panel.width, QuarkReaderPanel.sideWidth);
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('tapping an entry selects it; a heading does nothing', (
    tester,
  ) async {
    await pumpAt(tester, contents(), size: narrowViewport);
    await tester.tap(entry(3));
    await tester.tap(entry(1));
    expect(selected, [nested[1].children[1]]);
  });

  testWidgets('close calls back, and a closed panel shows only the page', (
    tester,
  ) async {
    await pumpAt(tester, contents(), size: narrowViewport);
    await tester.tap(find.byKey(const ValueKey('book_contents_close')));
    expect(closed, 1);

    await pumpAt(tester, contents(isOpen: false), size: narrowViewport);
    expect(find.byKey(const ValueKey('book_contents_panel')), findsNothing);
  });

  testWidgets('a book without contents says so', (tester) async {
    await pumpAt(tester, contents(entries: const []), size: narrowViewport);
    expect(find.byKey(const ValueKey('book_contents_empty')), findsOneWidget);
  });

  testWidgets(
    'with a pages view and an outline, opens outline first and switches to pages',
    (tester) async {
      await pumpAt(
        tester,
        QuarkBookContents(
          isOpen: true,
          page: const SizedBox.expand(key: ValueKey('page')),
          entries: nested,
          currentChapter: 0,
          onSelect: selected.add,
          onClose: () => closed++,
          pages: const Center(
            key: ValueKey('custom_pages_view'),
            child: Text('Thumbnails'),
          ),
        ),
        size: narrowViewport,
      );
      expect(find.text('The Old Sea-dog'), findsOneWidget);
      expect(find.byKey(const ValueKey('custom_pages_view')), findsNothing);

      await tester.tap(find.byKey(const ValueKey('book_contents_tab_pages')));
      await tester.pump();
      expect(find.byKey(const ValueKey('custom_pages_view')), findsOneWidget);
      expect(find.text('The Old Sea-dog'), findsNothing);

      await tester.tap(find.byKey(const ValueKey('book_contents_tab_outline')));
      await tester.pump();
      expect(find.text('The Old Sea-dog'), findsOneWidget);
    },
  );

  testWidgets(
    'with a pages view and no outline, opens straight to pages with no switcher',
    (tester) async {
      await pumpAt(
        tester,
        QuarkBookContents(
          isOpen: true,
          page: const SizedBox.expand(key: ValueKey('page')),
          entries: const [],
          currentChapter: 0,
          onSelect: selected.add,
          onClose: () => closed++,
          pages: const Center(
            key: ValueKey('custom_pages_view'),
            child: Text('Thumbnails'),
          ),
        ),
        size: narrowViewport,
      );
      expect(find.byKey(const ValueKey('custom_pages_view')), findsOneWidget);
      expect(find.byKey(const ValueKey('book_contents_empty')), findsNothing);
      expect(
        find.byKey(const ValueKey('book_contents_tab_outline')),
        findsNothing,
      );
    },
  );

  testBothViewports('meets the tap target guidelines', (tester, size) async {
    await pumpAt(tester, contents(), size: size);
    await expectTapTargetGuidelines(tester);
  });
}
