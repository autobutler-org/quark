import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

void main() {
  /// The grid of covers: its columns per width, its tiles, and asking for a
  /// cover only for a book that has one.
  group('QuarkBookGrid', () {
    const sampleBooks = [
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
          books: sampleBooks,
          coverBuilder: (context, book) {
            asked.add(book.id);
            return const SizedBox.shrink();
          },
          onOpen: (book) => opened.add(book.id),
        ),
        size: size,
      );

      expect(
        find.byKey(const ValueKey('book_tile_pride.epub')),
        findsOneWidget,
      );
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
        QuarkBookGrid(books: sampleBooks, onOpen: (_) {}),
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
      await pumpAt(tester, QuarkBookGrid(books: sampleBooks, onOpen: (_) {}));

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
          books: sampleBooks,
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
      await tester.tap(
        find.byKey(const ValueKey('book_mark_unread_farm.epub')),
      );
      await tester.pumpAndSettle();
      expect(unread, ['farm.epub']);

      // An unread book can only be marked finished, from a long press.
      await tester.longPress(find.byKey(const ValueKey('book_tile_tax.pdf')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('book_mark_unread_tax.pdf')),
        findsNothing,
      );
      await tester.tap(
        find.byKey(const ValueKey('book_mark_finished_tax.pdf')),
      );
      await tester.pumpAndSettle();
      expect(finished, ['tax.pdf']);
    });

    testWidgets('without menu callbacks there is no menu', (tester) async {
      await pumpAt(tester, QuarkBookGrid(books: sampleBooks, onOpen: (_) {}));

      expect(find.byKey(const ValueKey('book_menu_pride.epub')), findsNothing);
    });

    testWidgets('the menu adds to a collection, removes, and selects', (
      tester,
    ) async {
      final calls = <String>[];
      await pumpAt(
        tester,
        QuarkBookGrid(
          books: sampleBooks,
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
          books: sampleBooks,
          onOpen: (b) => opened.add(b.id),
          onSelect: (_) {},
          selectedIds: const {'farm.epub'},
        ),
        size: size,
      );

      expect(
        find.byKey(const ValueKey('book_check_pride.epub')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('book_check_farm.epub')),
        findsOneWidget,
      );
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
  });

  /// One book as a list row: its words, its small cover, its height, and the
  /// callback.
  group('QuarkBookListRow', () {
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

      await tester.tap(
        find.byKey(const ValueKey('book_tile_STICK_pride.epub')),
      );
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
  });

  /// The Continue reading shelf: its books and percents, its arrows on a wide
  /// screen, reduced motion, and each book's menu.
  group('QuarkBookShelfRow', () {
    final sampleBooks = [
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

    Widget shelf({
      List<BookItem>? books,
      ValueChanged<BookItem>? onOpen,
      ValueChanged<BookItem>? onMarkFinished,
      ValueChanged<BookItem>? onMarkUnread,
    }) => Align(
      alignment: Alignment.topCenter,
      child: QuarkBookShelfRow(
        books: books ?? sampleBooks,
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

      await tester.tap(
        find.byKey(const ValueKey('book_shelf_tile_book1.epub')),
      );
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

    testWidgets('the arrows scroll the row and stop at its ends', (
      tester,
    ) async {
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

      await tester.tap(
        find.byKey(const ValueKey('book_shelf_menu_book1.epub')),
      );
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
      await tester.tap(
        find.byKey(const ValueKey('book_mark_unread_book2.epub')),
      );
      await tester.pumpAndSettle();
      expect(unread, ['book2.epub']);
    });

    testWidgets(
      'a listening shelf uses its title, keyPrefix and listened copy',
      (tester) async {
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
        expect(
          find.byKey(const ValueKey('book_listening_shelf')),
          findsOneWidget,
        );
        expect(
          find.byKey(
            const ValueKey('book_listening_shelf_tile_Audiobooks/Dune'),
          ),
          findsOneWidget,
        );
      },
    );
  });

  group('QuarkBookFilterBar', () {
    const drives = [
      BookDrive(id: 'internal', name: 'Built-in storage'),
      BookDrive(id: 'SN1', name: 'Photos drive'),
    ];

    /// The Books filter chips: the status chips, the More filters menu's kind and
    /// drive, and the chips wrapping rather than overflowing a phone.

    const driveOnly = BookDrive(id: 'internal', name: 'Built-in storage');

    Widget bar({
      BookStatusFilter status = BookStatusFilter.all,
      BookKindFilter kind = BookKindFilter.all,
      List<BookDrive> drives = drives,
      String? drive,
      ValueChanged<BookStatusFilter>? onStatus,
      ValueChanged<BookKindFilter>? onKind,
      ValueChanged<String?>? onDrive,
    }) => Align(
      alignment: Alignment.topCenter,
      child: QuarkBookFilterBar(
        status: status,
        kind: kind,
        drives: drives,
        drive: drive,
        onStatus: onStatus ?? (_) {},
        onKind: onKind ?? (_) {},
        onDrive: onDrive ?? (_) {},
      ),
    );

    testBothViewports('every chip shows, wraps, and stays a large target', (
      tester,
      size,
    ) async {
      // Large text, the hardest case for a phone's width.
      await pumpAt(
        tester,
        Builder(
          builder: (context) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: const TextScaler.linear(1.5)),
            child: bar(),
          ),
        ),
        size: size,
      );

      for (final s in BookStatusFilter.values) {
        final chip = find.byKey(ValueKey('book_filter_${s.name}'));
        expect(chip, findsOneWidget);
        expect(tester.getSize(chip).height, greaterThanOrEqualTo(48));
        expect(tester.getRect(chip).right, lessThanOrEqualTo(size.width));
      }
      final more = find.byKey(const ValueKey('book_filter_more'));
      expect(tester.getRect(more).right, lessThanOrEqualTo(size.width));
      expect(find.text('More filters'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a chip calls back with its status', (tester) async {
      final picked = <BookStatusFilter>[];
      await pumpAt(tester, bar(onStatus: picked.add));

      await tester.tap(find.byKey(const ValueKey('book_filter_reading')));
      await tester.tap(find.byKey(const ValueKey('book_filter_all')));
      expect(picked, [BookStatusFilter.reading, BookStatusFilter.all]);
    });

    testWidgets('More filters picks the kind and the drive', (tester) async {
      final kinds = <BookKindFilter>[];
      final drives = <String?>[];
      await pumpAt(tester, bar(onKind: kinds.add, onDrive: drives.add));

      await tester.tap(find.byKey(const ValueKey('book_filter_more')));
      await tester.pumpAndSettle();
      expect(find.text('All kinds'), findsOneWidget);
      expect(find.text('Audiobooks'), findsOneWidget);
      expect(find.text('Photos drive'), findsOneWidget);
      await tester.tap(
        find.byKey(const ValueKey('book_filter_kind_audiobook')),
      );
      await tester.pumpAndSettle();
      expect(kinds, [BookKindFilter.audiobook]);

      await tester.tap(find.byKey(const ValueKey('book_filter_more')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('book_filter_kind_pdf')));
      await tester.pumpAndSettle();
      expect(kinds, [BookKindFilter.audiobook, BookKindFilter.pdf]);

      await tester.tap(find.byKey(const ValueKey('book_filter_more')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('book_filter_drive_SN1')));
      await tester.pumpAndSettle();
      expect(drives, ['SN1']);
    });

    testWidgets('one drive offers no drive choice', (tester) async {
      await pumpAt(tester, bar(drives: const [driveOnly]));

      await tester.tap(find.byKey(const ValueKey('book_filter_more')));
      await tester.pumpAndSettle();
      expect(find.text('Books'), findsOneWidget);
      expect(find.byKey(const ValueKey('book_filter_drive_all')), findsNothing);
    });

    testWidgets('More filters counts what is on', (tester) async {
      await pumpAt(tester, bar(kind: BookKindFilter.epub, drive: 'SN1'));

      expect(find.text('More filters (2)'), findsOneWidget);
    });

    testWidgets('settles under reduced motion', (tester) async {
      final picked = <BookStatusFilter>[];
      await pumpAt(
        tester,
        Builder(
          builder: (context) => MediaQuery(
            data: MediaQuery.of(context).copyWith(disableAnimations: true),
            child: bar(onStatus: picked.add),
          ),
        ),
      );

      await tester.tap(find.byKey(const ValueKey('book_filter_finished')));
      // Nothing repeats: the bar settles.
      await tester.pumpAndSettle();
      expect(picked, [BookStatusFilter.finished]);
    });
  });

  /// Finished-books row (#4918): count, horizontal covers, empty copy, tap
  /// callback, token colors, and narrow/wide layouts.
  group('QuarkFinishedBooksRow', () {
    const finished = [
      BookItem(
        id: 'dune.epub',
        title: 'Dune',
        author: 'Frank Herbert',
        finished: true,
      ),
      BookItem(
        id: 'long.epub',
        title:
            'The Remarkably Long Book Title That Wraps Cleanly Across Two Lines',
        author: 'Jane Author',
        finished: true,
      ),
      BookItem(
        id: 'guide.pdf',
        title: 'Field Guide',
        isPdf: true,
        finished: true,
      ),
    ];

    testBothViewports('renders finished book covers and count cleanly', (
      tester,
      size,
    ) async {
      final opened = <String>[];
      await pumpAt(
        tester,
        Padding(
          padding: const EdgeInsets.all(16),
          child: QuarkFinishedBooksRow(
            books: finished,
            onOpen: (book) => opened.add(book.id),
          ),
        ),
        size: size,
      );

      expect(find.byKey(const ValueKey('finished_books_row')), findsOneWidget);
      expect(find.text('This year'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('finished_books_count')),
        findsOneWidget,
      );
      expect(find.text('3 books'), findsOneWidget);
      for (final book in finished) {
        expect(
          find.byKey(ValueKey('finished_book_tile_${book.id}')),
          findsOneWidget,
        );
      }

      await tester.tap(
        find.byKey(const ValueKey('finished_book_tile_dune.epub')),
      );
      await tester.pump();
      expect(opened, ['dune.epub']);
      expect(tester.takeException(), isNull);
    });

    testBothViewports('survives large text scale without overflow', (
      tester,
      size,
    ) async {
      tester.platformDispatcher.textScaleFactorTestValue = largeTextScale;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

      await pumpAt(
        tester,
        const Padding(
          padding: EdgeInsets.all(16),
          child: QuarkFinishedBooksRow(books: finished),
        ),
        size: size,
      );

      expect(tester.takeException(), isNull);
    });

    testWidgets('shows singular count for one book and empty copy for zero', (
      tester,
    ) async {
      await pumpAt(tester, QuarkFinishedBooksRow(books: [finished.first]));
      expect(find.text('1 book'), findsOneWidget);

      await pumpAt(tester, const QuarkFinishedBooksRow(books: []));
      expect(find.text('0 books'), findsOneWidget);
      expect(find.text('No books finished this year yet.'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('finished_books_goal_progress')),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
    });

    testBothViewports(
      'shows X of Y books and progress bar when goalBooks is set',
      (tester, size) async {
        await pumpAt(
          tester,
          const Padding(
            padding: EdgeInsets.all(16),
            child: QuarkFinishedBooksRow(books: finished, goalBooks: 12),
          ),
          size: size,
        );

        expect(find.text('3 of 12 books'), findsOneWidget);
        final bar = tester.widget<LinearProgressIndicator>(
          find.byKey(const ValueKey('finished_books_goal_progress')),
        );
        expect(bar.value, closeTo(0.25, 0.001));
        expect(tester.takeException(), isNull);
      },
    );
  });
}
