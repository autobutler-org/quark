import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

const _books = [
  BookItem(
    id: 'pride.epub',
    title: 'Pride and Prejudice',
    author: 'Jane Austen',
    progress: 0.4,
    hasCover: true,
  ),
  BookItem(id: 'farm.epub', title: 'Farmhouse Cookbook', finished: true),
  BookItem(id: 'tax.pdf', title: 'Tax guide', isPdf: true),
];

/// The grid of covers: its columns per width, its tiles, and asking for a
/// cover only for a book that has one.
void main() {
  test('two columns on a phone, more as it widens, never past the cap', () {
    expect(QuarkBookGrid.columnsFor(0), 2);
    expect(QuarkBookGrid.columnsFor(344), 2);
    expect(QuarkBookGrid.columnsFor(600), 4);
    expect(QuarkBookGrid.columnsFor(1264), QuarkBookGrid.maxColumns);
    expect(QuarkBookGrid.columnsFor(5000), QuarkBookGrid.maxColumns);
  });

  testBothViewports('shows each book and opens the one tapped', (
    tester,
    size,
  ) async {
    final opened = <String>[];
    final asked = <String>[];
    await pumpAt(
      tester,
      QuarkBookGrid(
        books: _books,
        coverBuilder: (context, book) {
          asked.add(book.id);
          return const SizedBox.shrink();
        },
        onOpen: (book) => opened.add(book.id),
      ),
      size: size,
    );

    expect(find.byKey(const ValueKey('book_tile_pride.epub')), findsOneWidget);
    expect(find.byKey(const ValueKey('book_tile_farm.epub')), findsOneWidget);
    expect(find.byKey(const ValueKey('book_tile_tax.pdf')), findsOneWidget);
    // Only the book with a cover asks for its image.
    expect(asked.toSet(), {'pride.epub'});
    expect(find.byKey(const ValueKey('book_cover_progress')), findsOneWidget);
    expect(find.byKey(const ValueKey('book_cover_finished')), findsOneWidget);
    expect(find.byKey(const ValueKey('book_cover_pdf')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('book_tile_farm.epub')));
    expect(opened, ['farm.epub']);
    expect(tester.takeException(), isNull);
  });

  testBothViewports('two books share a row on a phone', (tester, size) async {
    await pumpAt(
      tester,
      QuarkBookGrid(books: _books, onOpen: (_) {}),
      size: size,
    );

    final first = tester.getTopLeft(
      find.byKey(const ValueKey('book_tile_pride.epub')),
    );
    final second = tester.getTopLeft(
      find.byKey(const ValueKey('book_tile_farm.epub')),
    );
    final third = tester.getTopLeft(
      find.byKey(const ValueKey('book_tile_tax.pdf')),
    );
    expect(second.dy, first.dy);
    if (size == narrowViewport) {
      expect(third.dy, greaterThan(first.dy));
    } else {
      expect(third.dy, first.dy);
    }
  });

  testBothViewports('a long title does not overflow', (tester, size) async {
    await pumpAt(
      tester,
      QuarkBookGrid(
        books: [
          BookItem(
            id: 'long',
            title: 'A very long book title ' * 20,
            author: 'Someone with a long name ' * 10,
            progress: 0.5,
            isPdf: true,
          ),
        ],
        onOpen: (_) {},
      ),
      size: size,
    );

    expect(tester.takeException(), isNull);
  });

  testWidgets('a tile reads as the book and how far along it is', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await pumpAt(tester, QuarkBookGrid(books: _books, onOpen: (_) {}));

    expect(
      find.bySemanticsLabel('Pride and Prejudice, by Jane Austen, 40% read'),
      findsOneWidget,
    );
    expect(
      find.bySemanticsLabel('Farmhouse Cookbook, Finished'),
      findsOneWidget,
    );
    semantics.dispose();
  });
}
