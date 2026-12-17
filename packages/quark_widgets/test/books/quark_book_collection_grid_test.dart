import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

const _collections = [
  BookCollectionItem(id: '1', name: 'Book club', bookCount: 4),
  BookCollectionItem(id: '2', name: 'To read on holiday', bookCount: 1),
  BookCollectionItem(id: '3', name: 'For the grandchildren', bookCount: 12),
];

/// The grid of collections: a card each, two to a row on a phone, opening
/// the one tapped.
void main() {
  testBothViewports('lays out a card per collection and opens one', (
    tester,
    size,
  ) async {
    final opened = <String>[];
    await pumpAt(
      tester,
      QuarkBookCollectionGrid(
        collections: _collections,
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
}
