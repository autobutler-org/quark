import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

final _books = [
  for (var i = 0; i < 10; i++)
    BookItem(
      id: 'book$i.epub',
      title: i == 0
          ? 'The Remarkable and Somewhat Lengthy Adventures of a Reader'
          : 'Book $i',
      author: 'Author $i',
      progress: (i + 1) / 20,
    ),
];

/// The Continue reading shelf: its books and percents, its arrows on a wide
/// screen, reduced motion, and each book's menu.
void main() {
  Widget shelf({
    List<BookItem>? books,
    ValueChanged<BookItem>? onOpen,
    ValueChanged<BookItem>? onMarkFinished,
    ValueChanged<BookItem>? onMarkUnread,
  }) => Align(
    alignment: Alignment.topCenter,
    child: QuarkBookShelfRow(
      books: books ?? _books,
      onOpen: onOpen ?? (_) {},
      onMarkFinished: onMarkFinished,
      onMarkUnread: onMarkUnread,
    ),
  );

  testBothViewports('shows the heading, the books and how far along', (
    tester,
    size,
  ) async {
    final opened = <String>[];
    await pumpAt(tester, shelf(onOpen: (b) => opened.add(b.id)), size: size);

    expect(find.text('Continue reading'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('book_shelf_tile_book0.epub')),
      findsOneWidget,
    );
    expect(find.text('5% read'), findsOneWidget);
    // Arrows only where a mouse cannot swipe.
    final wide = size.width >= QuarkBookShelfRow.arrowsBreakpoint;
    expect(
      find.byKey(const ValueKey('book_shelf_forward')),
      wide ? findsOneWidget : findsNothing,
    );

    await tester.tap(find.byKey(const ValueKey('book_shelf_tile_book1.epub')));
    expect(opened, ['book1.epub']);
    expect(tester.takeException(), isNull);
  });

  testBothViewports('holds together at a large text size', (
    tester,
    size,
  ) async {
    tester.platformDispatcher.textScaleFactorTestValue = largeTextScale;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await pumpAt(tester, shelf(), size: size);

    expect(tester.takeException(), isNull);
  });

  testWidgets('draws nothing without books', (tester) async {
    await pumpAt(tester, shelf(books: const []));

    expect(find.byKey(const ValueKey('book_shelf')), findsNothing);
    expect(find.text('Continue reading'), findsNothing);
  });

  testWidgets('the arrows scroll the row and stop at its ends', (tester) async {
    await pumpAt(tester, shelf());
    IconButton arrow(String key) =>
        tester.widget<IconButton>(find.byKey(ValueKey(key)));
    double offset() => tester
        .state<ScrollableState>(
          find.descendant(
            of: find.byType(QuarkBookShelfRow),
            matching: find.byType(Scrollable),
          ),
        )
        .position
        .pixels;

    expect(arrow('book_shelf_back').onPressed, isNull);
    expect(arrow('book_shelf_forward').onPressed, isNotNull);

    await tester.tap(find.byKey(const ValueKey('book_shelf_forward')));
    await tester.pumpAndSettle();
    expect(offset(), greaterThan(0));
    expect(arrow('book_shelf_back').onPressed, isNotNull);

    // Ten books are less than two widths of a wide screen.
    await tester.tap(find.byKey(const ValueKey('book_shelf_forward')));
    await tester.pumpAndSettle();
    expect(arrow('book_shelf_forward').onPressed, isNull);
  });

  testWidgets('under reduced motion the arrows jump', (tester) async {
    reduceMotion(tester);
    await pumpAt(tester, shelf());

    await tester.tap(find.byKey(const ValueKey('book_shelf_forward')));
    // One frame, no settling: a jump is already there, where a glide
    // would not have started moving.
    await tester.pump();
    final scrollable = tester.state<ScrollableState>(
      find.descendant(
        of: find.byType(QuarkBookShelfRow),
        matching: find.byType(Scrollable),
      ),
    );
    expect(scrollable.position.pixels, greaterThan(0));
  });

  testWidgets('a book menu marks it finished or unread', (tester) async {
    final finished = <String>[];
    final unread = <String>[];
    await pumpAt(
      tester,
      shelf(
        onMarkFinished: (b) => finished.add(b.id),
        onMarkUnread: (b) => unread.add(b.id),
      ),
    );

    await tester.tap(find.byKey(const ValueKey('book_shelf_menu_book1.epub')));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('book_mark_finished_book1.epub')),
    );
    await tester.pumpAndSettle();
    expect(finished, ['book1.epub']);

    // A long press opens the same menu.
    await tester.longPress(
      find.byKey(const ValueKey('book_shelf_tile_book2.epub')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('book_mark_unread_book2.epub')));
    await tester.pumpAndSettle();
    expect(unread, ['book2.epub']);
  });

  testWidgets('a listening shelf uses its title, keyPrefix and listened copy', (
    tester,
  ) async {
    await pumpAt(
      tester,
      Align(
        alignment: Alignment.topCenter,
        child: QuarkBookShelfRow(
          title: 'Continue listening',
          keyPrefix: 'book_listening_shelf',
          books: const [
            BookItem(
              id: 'Audiobooks/Dune',
              title: 'Dune',
              author: 'Frank Herbert',
              isAudiobook: true,
              progress: 0.42,
            ),
          ],
          onOpen: (_) {},
        ),
      ),
    );
    expect(find.text('Continue listening'), findsOneWidget);
    expect(find.text('42% listened'), findsOneWidget);
    expect(find.byKey(const ValueKey('book_listening_shelf')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('book_listening_shelf_tile_Audiobooks/Dune')),
      findsOneWidget,
    );
  });
}
