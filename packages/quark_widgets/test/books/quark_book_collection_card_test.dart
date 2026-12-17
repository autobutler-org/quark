import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// A collection's card: its name, its count in words, its cover only when
/// it has one, and one tap target that opens it.
void main() {
  test('the count reads in words', () {
    expect(const BookCollectionItem(id: '1', name: 'A').countLabel, 'No books');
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
}
