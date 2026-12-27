import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

void main() {
  /// A book's cover: the drawn placeholder, the image over it, the progress
  /// bar, the finished check and the PDF badge.
  group('QuarkBookCover', () {
    Widget cover({
      double width = 150,
      String title = 'Pride and Prejudice',
      String author = 'Jane Austen',
      double progress = 0,
      bool finished = false,
      bool isPdf = false,
      bool isAudiobook = false,
      WidgetBuilder? coverBuilder,
    }) => Center(
      child: SizedBox(
        width: width,
        child: QuarkBookCover(
          title: title,
          author: author,
          progress: progress,
          finished: finished,
          isPdf: isPdf,
          isAudiobook: isAudiobook,
          coverBuilder: coverBuilder,
        ),
      ),
    );

    testWidgets('a book with no cover shows its title and author', (
      tester,
    ) async {
      await pumpAt(tester, cover());

      expect(
        find.byKey(const ValueKey('book_cover_placeholder')),
        findsOneWidget,
      );
      expect(find.text('Pride and Prejudice'), findsOneWidget);
      expect(find.text('Jane Austen'), findsOneWidget);
      expect(find.byKey(const ValueKey('book_cover_progress')), findsNothing);
      expect(find.byKey(const ValueKey('book_cover_finished')), findsNothing);
      expect(find.byKey(const ValueKey('book_cover_pdf')), findsNothing);
      // A book's shape: 2 wide by 3 tall.
      expect(tester.getSize(find.byType(QuarkBookCover)), const Size(150, 225));
      expect(tester.takeException(), isNull);
    });

    testWidgets('the image is drawn over the placeholder', (tester) async {
      await pumpAt(
        tester,
        cover(coverBuilder: (_) => const SizedBox(key: ValueKey('image'))),
      );

      // The placeholder stays under the image, so a failed image leaves it.
      expect(
        find.byKey(const ValueKey('book_cover_placeholder')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('image')), findsOneWidget);
    });

    testWidgets('a started book shows a progress bar', (tester) async {
      await pumpAt(tester, cover(progress: 0.4));

      final bar = tester.widget<LinearProgressIndicator>(
        find.byKey(const ValueKey('book_cover_progress')),
      );
      expect(bar.value, 0.4);
      expect(find.byKey(const ValueKey('book_cover_finished')), findsNothing);
    });

    testWidgets('a finished book shows a check and no bar', (tester) async {
      await pumpAt(tester, cover(progress: 1, finished: true));

      expect(find.byKey(const ValueKey('book_cover_finished')), findsOneWidget);
      expect(find.byKey(const ValueKey('book_cover_progress')), findsNothing);
    });

    testWidgets('a PDF wears a badge', (tester) async {
      await pumpAt(tester, cover(isPdf: true));

      expect(find.byKey(const ValueKey('book_cover_pdf')), findsOneWidget);
      expect(find.text('PDF'), findsOneWidget);
    });

    testWidgets('an audiobook wears an AUDIO badge', (tester) async {
      await pumpAt(tester, cover(isAudiobook: true));

      expect(
        find.byKey(const ValueKey('book_cover_audiobook')),
        findsOneWidget,
      );
      expect(find.text('AUDIO'), findsOneWidget);
    });

    testWidgets('a long title fits the cover', (tester) async {
      await pumpAt(
        tester,
        cover(title: 'A very long book title ' * 20, author: 'Someone ' * 20),
      );

      expect(tester.takeException(), isNull);
    });

    testWidgets('a small cover shows a glyph, and keeps the bar', (
      tester,
    ) async {
      await pumpAt(tester, cover(width: 44, progress: 0.5, isPdf: true));

      expect(find.text('Pride and Prejudice'), findsNothing);
      expect(find.byKey(const ValueKey('book_cover_progress')), findsOneWidget);
      expect(find.byKey(const ValueKey('book_cover_pdf')), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('the same title always gets the same color', (tester) async {
      const tokens = QuarkTokens.light;
      expect(
        QuarkBookCover.colorFor('Emma', tokens),
        QuarkBookCover.colorFor('Emma', tokens),
      );
      expect(tokens.eventColors, contains(QuarkBookCover.colorFor('', tokens)));
    });

    testWidgets('screen readers hear the title and author', (tester) async {
      final semantics = tester.ensureSemantics();
      await pumpAt(tester, cover());

      expect(
        find.bySemanticsLabel('Cover of Pride and Prejudice by Jane Austen'),
        findsOneWidget,
      );
      semantics.dispose();
    });
  });

  /// An author's row: the name, the count in words, the cover only when there
  /// is one, and one tap target that opens the author.
  group('QuarkBookAuthorRow', () {
    test('the count reads in words', () {
      expect(
        const BookGroupItem(id: 'a', name: 'A', bookCount: 1).countLabel,
        '1 book',
      );
      expect(
        const BookGroupItem(id: 'a', name: 'A', bookCount: 6).countLabel,
        '6 books',
      );
    });

    testBothViewports('shows the name and count, and opens on a tap', (
      tester,
      size,
    ) async {
      final opened = <String>[];
      final asked = <String>[];
      await pumpAt(
        tester,
        Align(
          alignment: Alignment.topLeft,
          child: QuarkBookAuthorRow(
            author: const BookGroupItem(
              id: 'austen',
              name: 'Jane Austen, with a name long enough to wrap on a phone',
              bookCount: 6,
              hasCover: true,
            ),
            coverBuilder: (context, a) {
              asked.add(a.id);
              return const SizedBox.shrink();
            },
            onOpen: (a) => opened.add(a.id),
          ),
        ),
        size: size,
      );

      expect(
        find.text('Jane Austen, with a name long enough to wrap on a phone'),
        findsWidgets,
      );
      expect(find.text('6 books'), findsOneWidget);
      expect(asked, ['austen']);
      await tester.tap(find.byKey(const ValueKey('book_author_austen')));
      expect(opened, ['austen']);
      expect(tester.takeException(), isNull);
    });

    testWidgets('an author without a cover never asks for one', (tester) async {
      final semantics = tester.ensureSemantics();
      var asked = false;
      await pumpAt(
        tester,
        QuarkBookAuthorRow(
          author: const BookGroupItem(id: 'x', name: 'Anon', bookCount: 1),
          coverBuilder: (context, a) {
            asked = true;
            return const SizedBox.shrink();
          },
          onOpen: (_) {},
        ),
      );
      expect(asked, isFalse);
      expect(find.bySemanticsLabel('Anon, 1 book'), findsOneWidget);
      semantics.dispose();
    });
  });

  /// A series' card: the name, the count in words, the first cover only when
  /// there is one, and one tap target that opens the series.
  group('QuarkBookSeriesCard', () {
    testBothViewports('shows the name and count, and opens on a tap', (
      tester,
      size,
    ) async {
      final opened = <String>[];
      final asked = <String>[];
      await pumpAt(
        tester,
        Align(
          alignment: Alignment.topLeft,
          child: QuarkBookSeriesCard(
            series: const BookGroupItem(
              id: 'little house',
              name: 'Little House',
              bookCount: 41,
              hasCover: true,
            ),
            coverBuilder: (context, s) {
              asked.add(s.id);
              return const SizedBox.shrink();
            },
            onOpen: (s) => opened.add(s.id),
          ),
        ),
        size: size,
      );

      // The name is on the placeholder cover too.
      expect(find.text('Little House'), findsWidgets);
      expect(find.text('41 books'), findsOneWidget);
      expect(asked, ['little house']);
      await tester.tap(find.byKey(const ValueKey('book_series_little house')));
      expect(opened, ['little house']);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a series without a cover never asks for one', (tester) async {
      final semantics = tester.ensureSemantics();
      var asked = false;
      await pumpAt(
        tester,
        QuarkBookSeriesCard(
          series: const BookGroupItem(id: 'd', name: 'Dune', bookCount: 2),
          coverBuilder: (context, s) {
            asked = true;
            return const SizedBox.shrink();
          },
          onOpen: (_) {},
        ),
      );
      expect(asked, isFalse);
      expect(find.bySemanticsLabel('Dune, 2 books'), findsOneWidget);
      semantics.dispose();
    });
  });

  /// A collection's card: its name, its count in words, its cover only when
  /// it has one, and one tap target that opens it.
  group('QuarkBookCollectionCard', () {
    test('the count reads in words', () {
      expect(
        const BookCollectionItem(id: '1', name: 'A').countLabel,
        'No books',
      );
      expect(
        const BookCollectionItem(id: '1', name: 'A', bookCount: 1).countLabel,
        '1 book',
      );
      expect(
        const BookCollectionItem(id: '1', name: 'A', bookCount: 12).countLabel,
        '12 books',
      );
    });

    testBothViewports('shows the name and count, and opens on a tap', (
      tester,
      size,
    ) async {
      final opened = <String>[];
      final asked = <String>[];
      await pumpAt(
        tester,
        Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: 160,
            child: QuarkBookCollectionCard(
              collection: const BookCollectionItem(
                id: '3',
                name: 'Book club',
                bookCount: 4,
                hasCover: true,
              ),
              coverBuilder: (context, c) {
                asked.add(c.id);
                return const SizedBox.shrink();
              },
              onOpen: (c) => opened.add(c.id),
            ),
          ),
        ),
        size: size,
      );

      // The name is on the placeholder cover too.
      expect(find.text('Book club'), findsWidgets);
      expect(find.text('4 books'), findsOneWidget);
      expect(asked, ['3']);
      await tester.tap(find.byKey(const ValueKey('book_collection_3')));
      expect(opened, ['3']);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a collection without a cover never asks for one', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      var asked = false;
      await pumpAt(
        tester,
        Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: 160,
            child: QuarkBookCollectionCard(
              collection: const BookCollectionItem(id: '4', name: 'Empty'),
              coverBuilder: (context, c) {
                asked = true;
                return const SizedBox.shrink();
              },
              onOpen: (_) {},
            ),
          ),
        ),
      );

      expect(asked, isFalse);
      expect(find.bySemanticsLabel('Empty, No books'), findsOneWidget);
      semantics.dispose();
    });
  });

  /// The grid of collections: a card each, two to a row on a phone, opening
  /// the one tapped.
  group('QuarkBookCollectionGrid', () {
    const collections = [
      BookCollectionItem(id: '1', name: 'Book club', bookCount: 4),
      BookCollectionItem(id: '2', name: 'To read on holiday', bookCount: 1),
      BookCollectionItem(id: '3', name: 'For the grandchildren', bookCount: 12),
    ];

    testBothViewports('lays out a card per collection and opens one', (
      tester,
      size,
    ) async {
      final opened = <String>[];
      await pumpAt(
        tester,
        QuarkBookCollectionGrid(
          collections: collections,
          onOpen: (c) => opened.add(c.id),
        ),
        size: size,
      );

      final first = tester.getTopLeft(
        find.byKey(const ValueKey('book_collection_1')),
      );
      final second = tester.getTopLeft(
        find.byKey(const ValueKey('book_collection_2')),
      );
      final third = tester.getTopLeft(
        find.byKey(const ValueKey('book_collection_3')),
      );
      expect(second.dy, first.dy);
      if (size == narrowViewport) {
        expect(third.dy, greaterThan(first.dy));
      } else {
        expect(third.dy, first.dy);
      }
      await tester.tap(find.byKey(const ValueKey('book_collection_2')));
      expect(opened, ['2']);
      expect(tester.takeException(), isNull);
    });
  });

  /// The add-to-collection sheet: a check on each collection that holds the
  /// books, a tap that asks for the other state, New collection at the bottom,
  /// and its loading and error states.
  group('QuarkBookCollectionSheet', () {
    const collections = [
      BookCollectionItem(id: '1', name: 'Book club', bookCount: 4),
      BookCollectionItem(id: '2', name: 'To read on holiday', bookCount: 1),
      BookCollectionItem(id: '3', name: 'For the grandchildren', bookCount: 12),
    ];

    Widget buildSheet({
      List<BookCollectionItem> collections = collections,
      Set<String> checkedIds = const {},
      Set<String> busyIds = const {},
      bool isLoading = false,
      String? error,
      VoidCallback? onRetry,
      void Function(BookCollectionItem, bool)? onToggle,
      VoidCallback? onNewCollection,
      VoidCallback? onDone,
    }) => SingleChildScrollView(
      child: QuarkBookCollectionSheet(
        collections: collections,
        checkedIds: checkedIds,
        busyIds: busyIds,
        isLoading: isLoading,
        error: error,
        onRetry: onRetry,
        onToggle: onToggle ?? (_, _) {},
        onNewCollection: onNewCollection ?? () {},
        onDone: onDone ?? () {},
      ),
    );

    testBothViewports('checks the collections that hold the books', (
      tester,
      size,
    ) async {
      final toggled = <String>[];
      var made = 0;
      var done = 0;
      await pumpAt(
        tester,
        buildSheet(
          checkedIds: const {'2'},
          onToggle: (c, checked) => toggled.add('${c.id} $checked'),
          onNewCollection: () => made++,
          onDone: () => done++,
        ),
        size: size,
      );

      expect(find.text('Book club'), findsOneWidget);
      expect(find.text('12 books'), findsOneWidget);
      final holiday = find.byKey(const ValueKey('book_collection_sheet_2'));
      expect(
        find.descendant(
          of: holiday,
          matching: find.byIcon(QuarkIcons.check_circle_outline),
        ),
        findsOneWidget,
      );
      expect(
        tester
            .getSize(find.byKey(const ValueKey('book_collection_sheet_1')))
            .height,
        greaterThanOrEqualTo(kMinInteractiveDimension),
      );

      await tester.tap(find.byKey(const ValueKey('book_collection_sheet_1')));
      await tester.tap(holiday);
      expect(toggled, ['1 true', '2 false']);

      // New collection comes after every collection.
      final newRow = find.byKey(const ValueKey('book_collection_sheet_new'));
      expect(
        tester.getTopLeft(newRow).dy,
        greaterThan(
          tester
              .getTopLeft(find.byKey(const ValueKey('book_collection_sheet_3')))
              .dy,
        ),
      );
      await tester.tap(newRow);
      await tester.tap(
        find.byKey(const ValueKey('book_collection_sheet_done')),
      );
      expect(made, 1);
      expect(done, 1);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a busy collection shows a spinner and takes no tap', (
      tester,
    ) async {
      final toggled = <String>[];
      await pumpAt(
        tester,
        buildSheet(
          busyIds: const {'1'},
          onToggle: (c, checked) => toggled.add(c.id),
        ),
      );

      expect(
        find.descendant(
          of: find.byKey(const ValueKey('book_collection_sheet_1')),
          matching: find.byType(QuarkLoader),
        ),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('book_collection_sheet_1')));
      expect(toggled, isEmpty);
    });

    testWidgets('with no collections it still offers a new one', (
      tester,
    ) async {
      await pumpAt(tester, buildSheet(collections: const []));

      expect(find.textContaining('no collections yet'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('book_collection_sheet_new')),
        findsOneWidget,
      );
    });

    testWidgets('loading and error stand in for the list', (tester) async {
      await pumpAt(tester, buildSheet(isLoading: true));
      expect(find.byType(QuarkLoader), findsOneWidget);
      expect(
        find.byKey(const ValueKey('book_collection_sheet_1')),
        findsNothing,
      );

      var retried = 0;
      await pumpAt(
        tester,
        buildSheet(
          error: "Couldn't load your collections.",
          onRetry: () => retried++,
        ),
      );
      expect(find.text("Couldn't load your collections."), findsOneWidget);
      await tester.tap(
        find.byKey(const ValueKey('book_collection_sheet_retry')),
      );
      expect(retried, 1);
      expect(
        find.byKey(const ValueKey('book_collection_sheet_done')),
        findsOneWidget,
      );
    });
  });
}
