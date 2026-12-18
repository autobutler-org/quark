import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

const _finished = [
  BookItem(
    id: 'dune.epub',
    title: 'Dune',
    author: 'Frank Herbert',
    finished: true,
  ),
  BookItem(
    id: 'long.epub',
    title: 'The Remarkably Long Book Title That Wraps Cleanly Across Two Lines',
    author: 'Jane Author',
    finished: true,
  ),
  BookItem(id: 'guide.pdf', title: 'Field Guide', isPdf: true, finished: true),
];

/// Finished-books row (#4918): count, horizontal covers, empty copy, tap
/// callback, token colors, and narrow/wide layouts.
void main() {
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
          books: _finished,
          onOpen: (book) => opened.add(book.id),
        ),
      ),
      size: size,
    );

    expect(find.byKey(const ValueKey('finished_books_row')), findsOneWidget);
    expect(find.text('This year'), findsOneWidget);
    expect(find.byKey(const ValueKey('finished_books_count')), findsOneWidget);
    expect(find.text('3 books'), findsOneWidget);
    for (final book in _finished) {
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
        child: QuarkFinishedBooksRow(books: _finished),
      ),
      size: size,
    );

    expect(tester.takeException(), isNull);
  });

  testWidgets('shows singular count for one book and empty copy for zero', (
    tester,
  ) async {
    await pumpAt(tester, QuarkFinishedBooksRow(books: [_finished.first]));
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
          child: QuarkFinishedBooksRow(books: _finished, goalBooks: 12),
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

  for (final (label, brightness, tokens) in [
    ('dark', Brightness.dark, QuarkTokens.dark),
    ('light', Brightness.light, QuarkTokens.light),
  ]) {
    testWidgets('$label: card reads colors from QuarkTokens', (tester) async {
      await pumpAt(
        tester,
        const QuarkFinishedBooksRow(books: _finished),
        brightness: brightness,
      );

      final card = tester.widget<DecoratedBox>(
        find.byKey(const ValueKey('finished_books_row')),
      );
      expect((card.decoration as BoxDecoration).color, tokens.card);
      expect(tester.takeException(), isNull);
    });
  }
}
