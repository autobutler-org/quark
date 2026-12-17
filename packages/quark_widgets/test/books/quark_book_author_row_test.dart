import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// An author's row: the name, the count in words, the cover only when there
/// is one, and one tap target that opens the author.
void main() {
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
}
