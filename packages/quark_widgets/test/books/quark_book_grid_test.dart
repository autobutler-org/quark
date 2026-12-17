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

  testWidgets('a menu offers only what fits each book', (tester) async {
    final finished = <String>[];
    final unread = <String>[];
    await pumpAt(
      tester,
      QuarkBookGrid(
        books: _books,
        onOpen: (_) {},
        onMarkFinished: (b) => finished.add(b.id),
        onMarkUnread: (b) => unread.add(b.id),
        header: const Text('Header'),
      ),
    );
    expect(find.text('Header'), findsOneWidget);

    // A finished book can only be marked unread.
    await tester.tap(find.byKey(const ValueKey('book_menu_farm.epub')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('book_mark_finished_farm.epub')),
      findsNothing,
    );
    await tester.tap(find.byKey(const ValueKey('book_mark_unread_farm.epub')));
    await tester.pumpAndSettle();
    expect(unread, ['farm.epub']);

    // An unread book can only be marked finished, from a long press.
    await tester.longPress(find.byKey(const ValueKey('book_tile_tax.pdf')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('book_mark_unread_tax.pdf')),
      findsNothing,
    );
    await tester.tap(find.byKey(const ValueKey('book_mark_finished_tax.pdf')));
    await tester.pumpAndSettle();
    expect(finished, ['tax.pdf']);
  });

  testWidgets('without menu callbacks there is no menu', (tester) async {
    await pumpAt(tester, QuarkBookGrid(books: _books, onOpen: (_) {}));

    expect(find.byKey(const ValueKey('book_menu_pride.epub')), findsNothing);
  });

  testWidgets('the menu adds to a collection, removes, and selects', (
    tester,
  ) async {
    final calls = <String>[];
    await pumpAt(
      tester,
      QuarkBookGrid(
        books: _books,
        onOpen: (_) {},
        onAddToCollection: (b) => calls.add('add ${b.id}'),
        onRemoveFromCollection: (b) => calls.add('remove ${b.id}'),
        onSelect: (b) => calls.add('select ${b.id}'),
      ),
    );

    for (final (key, call) in [
      ('book_add_to_collection', 'add'),
      ('book_remove_from_collection', 'remove'),
      ('book_select', 'select'),
    ]) {
      await tester.tap(find.byKey(const ValueKey('book_menu_pride.epub')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(ValueKey('${key}_pride.epub')));
      await tester.pumpAndSettle();
      expect(calls.last, '$call pride.epub');
    }
  });

  testBothViewports('while selecting, covers wear checks and menus hide', (
    tester,
    size,
  ) async {
    final opened = <String>[];
    final semantics = tester.ensureSemantics();
    await pumpAt(
      tester,
      QuarkBookGrid(
        books: _books,
        onOpen: (b) => opened.add(b.id),
        onSelect: (_) {},
        selectedIds: const {'farm.epub'},
      ),
      size: size,
    );

    expect(find.byKey(const ValueKey('book_check_pride.epub')), findsOneWidget);
    expect(find.byKey(const ValueKey('book_check_farm.epub')), findsOneWidget);
    expect(find.byKey(const ValueKey('book_menu_pride.epub')), findsNothing);
    expect(
      tester.getSemantics(find.byKey(const ValueKey('book_tile_farm.epub'))),
      isSemantics(isSelected: true),
    );
    // A tap still reaches the caller, which toggles the book.
    await tester.tap(find.byKey(const ValueKey('book_tile_pride.epub')));
    expect(opened, ['pride.epub']);
    expect(tester.takeException(), isNull);
    semantics.dispose();
  });
}
