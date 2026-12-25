import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// One book as a list row: its words, its small cover, its height, and the
/// callback.
void main() {
  Widget row(BookItem book, {ValueChanged<BookItem>? onOpen}) => Align(
    alignment: Alignment.topCenter,
    child: QuarkBookListRow(book: book, onOpen: onOpen ?? (_) {}),
  );

  testBothViewports('shows the title, author, drive and progress', (
    tester,
    size,
  ) async {
    final opened = <String>[];
    await pumpAt(
      tester,
      row(
        const BookItem(
          id: 'STICK_pride.epub',
          title: 'Pride and Prejudice',
          author: 'Jane Austen',
          drive: 'Holiday stick',
          progress: 0.456,
        ),
        onOpen: (b) => opened.add(b.id),
      ),
      size: size,
    );

    expect(find.text('Pride and Prejudice'), findsOneWidget);
    expect(find.text('Jane Austen · Holiday stick'), findsOneWidget);
    expect(find.text('45% read'), findsOneWidget);
    expect(find.byKey(const ValueKey('book_cover_progress')), findsOneWidget);
    expect(
      tester
          .getSize(find.byKey(const ValueKey('book_tile_STICK_pride.epub')))
          .height,
      greaterThanOrEqualTo(QuarkBookListRow.minHeight),
    );

    await tester.tap(find.byKey(const ValueKey('book_tile_STICK_pride.epub')));
    expect(opened, ['STICK_pride.epub']);
  });

  testBothViewports('a detail takes the place of the progress', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      Align(
        alignment: Alignment.topCenter,
        child: QuarkBookListRow(
          book: const BookItem(
            id: 'tax.pdf',
            title: 'Tax guide',
            isPdf: true,
            progress: 0.456,
          ),
          detail: '12 highlights · 3 notes',
          onOpen: (_) {},
        ),
      ),
      size: size,
    );

    expect(find.text('PDF · 12 highlights · 3 notes'), findsOneWidget);
    expect(find.textContaining('45% read'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testBothViewports('a finished PDF says so in words', (tester, size) async {
    await pumpAt(
      tester,
      row(
        const BookItem(
          id: 'tax.pdf',
          title: 'Tax guide',
          isPdf: true,
          finished: true,
        ),
      ),
      size: size,
    );

    expect(find.text('PDF · Finished'), findsOneWidget);
    // The small cover has no room for the check or the badge.
    expect(find.byKey(const ValueKey('book_cover_finished')), findsNothing);
    expect(find.byKey(const ValueKey('book_cover_pdf')), findsNothing);
  });

  testBothViewports('a book with no cover gets the placeholder', (
    tester,
    size,
  ) async {
    var asked = false;
    await pumpAt(
      tester,
      Align(
        alignment: Alignment.topCenter,
        child: QuarkBookListRow(
          book: const BookItem(id: 'a', title: 'No cover'),
          coverBuilder: (_, _) {
            asked = true;
            return const SizedBox.shrink();
          },
          onOpen: (_) {},
        ),
      ),
      size: size,
    );

    expect(asked, isFalse);
    expect(
      find.byKey(const ValueKey('book_cover_placeholder')),
      findsOneWidget,
    );
  });

  testBothViewports('a long title does not overflow', (tester, size) async {
    await pumpAt(
      tester,
      row(
        BookItem(
          id: 'long',
          title: 'A very long book title ' * 20,
          author: 'Someone with a long name ' * 10,
          drive: 'A drive with a long name ' * 5,
          progress: 0.2,
          isPdf: true,
        ),
      ),
      size: size,
    );

    expect(tester.takeException(), isNull);
  });

  test('a started book never reads as 0% or 100%', () {
    expect(
      const BookItem(id: 'a', title: 'a', progress: 0.001).progressLabel,
      '1% read',
    );
    expect(
      const BookItem(id: 'a', title: 'a', progress: 0.999).progressLabel,
      '99% read',
    );
    expect(const BookItem(id: 'a', title: 'a').progressLabel, '');
  });

  testBothViewports('a started book\'s menu offers both marks', (
    tester,
    size,
  ) async {
    final finished = <String>[];
    final unread = <String>[];
    await pumpAt(
      tester,
      Align(
        alignment: Alignment.topCenter,
        child: QuarkBookListRow(
          book: const BookItem(id: 'p.epub', title: 'Pride', progress: 0.3),
          onOpen: (_) {},
          onMarkFinished: (b) => finished.add(b.id),
          onMarkUnread: (b) => unread.add(b.id),
        ),
      ),
      size: size,
    );

    await tester.tap(find.byKey(const ValueKey('book_menu_p.epub')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('book_mark_unread_p.epub')),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const ValueKey('book_mark_finished_p.epub')));
    await tester.pumpAndSettle();
    expect(finished, ['p.epub']);

    await tester.longPress(find.byKey(const ValueKey('book_tile_p.epub')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('book_mark_unread_p.epub')));
    await tester.pumpAndSettle();
    expect(unread, ['p.epub']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the menu offers About this book for any book', (tester) async {
    final about = <String>[];
    await pumpAt(
      tester,
      Align(
        alignment: Alignment.topCenter,
        child: QuarkBookListRow(
          book: const BookItem(id: 'p.epub', title: 'Pride', finished: true),
          onOpen: (_) {},
          onAbout: (b) => about.add(b.id),
        ),
      ),
    );

    await tester.tap(find.byKey(const ValueKey('book_menu_p.epub')));
    await tester.pumpAndSettle();
    expect(find.text('About this book'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('book_about_p.epub')));
    await tester.pumpAndSettle();
    expect(about, ['p.epub']);
  });

  testBothViewports('while selecting, a check starts the row', (
    tester,
    size,
  ) async {
    final opened = <String>[];
    await pumpAt(
      tester,
      Column(
        children: [
          QuarkBookListRow(
            book: const BookItem(id: 'a.epub', title: 'A'),
            selected: true,
            onOpen: (b) => opened.add(b.id),
            onSelect: (_) {},
          ),
          QuarkBookListRow(
            book: const BookItem(id: 'b.epub', title: 'B'),
            selected: false,
            onOpen: (b) => opened.add(b.id),
            onSelect: (_) {},
          ),
        ],
      ),
      size: size,
    );

    expect(find.byKey(const ValueKey('book_check_a.epub')), findsOneWidget);
    expect(find.byKey(const ValueKey('book_check_b.epub')), findsOneWidget);
    expect(find.byKey(const ValueKey('book_menu_a.epub')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('book_tile_b.epub')));
    expect(opened, ['b.epub']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the menu offers adding to and removing from a collection', (
    tester,
  ) async {
    final calls = <String>[];
    await pumpAt(
      tester,
      QuarkBookListRow(
        book: const BookItem(id: 'a.epub', title: 'A'),
        onOpen: (_) {},
        onAddToCollection: (b) => calls.add('add ${b.id}'),
        onRemoveFromCollection: (b) => calls.add('remove ${b.id}'),
      ),
    );

    await tester.longPress(find.byKey(const ValueKey('book_tile_a.epub')));
    await tester.pumpAndSettle();
    expect(find.text('Add to collection…'), findsOneWidget);
    await tester.tap(
      find.byKey(const ValueKey('book_remove_from_collection_a.epub')),
    );
    await tester.pumpAndSettle();
    expect(calls, ['remove a.epub']);
  });
}
