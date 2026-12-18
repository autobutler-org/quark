import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// The end of a book with a next one: "The end", the series, the next
/// book's cover, and one button that opens it.
void main() {
  testBothViewports('offers the next book and opens it on a tap', (
    tester,
    size,
  ) async {
    final opened = <String>[];
    final asked = <String>[];
    await pumpAt(
      tester,
      SingleChildScrollView(
        child: QuarkBookNextUp(
          next: const BookItem(
            id: 'b2',
            title: 'The Two Towers',
            author: 'J. R. R. Tolkien',
            hasCover: true,
          ),
          series: 'The Lord of the Rings',
          coverBuilder: (context, b) {
            asked.add(b.id);
            return const SizedBox.shrink();
          },
          onOpen: (b) => opened.add(b.id),
        ),
      ),
      size: size,
    );

    expect(find.text('The end'), findsOneWidget);
    expect(
      find.text('The next book in The Lord of the Rings is ready.'),
      findsOneWidget,
    );
    expect(find.text('Next: The Two Towers'), findsOneWidget);
    expect(asked, ['b2']);
    await tester.tap(find.byKey(const ValueKey('book_next_b2')));
    expect(opened, ['b2']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('without a series name it still says what is next', (
    tester,
  ) async {
    await pumpAt(
      tester,
      SingleChildScrollView(
        child: QuarkBookNextUp(
          next: const BookItem(id: 'b3', title: 'Book three'),
          onOpen: (_) {},
        ),
      ),
    );
    expect(find.text('The next book in the series is ready.'), findsOneWidget);
    expect(find.text('Next: Book three'), findsOneWidget);
  });

  testWidgets('omits the heading when composed inside an end panel', (
    tester,
  ) async {
    await pumpAt(
      tester,
      SingleChildScrollView(
        child: QuarkBookNextUp(
          next: const BookItem(id: 'b4', title: 'Book four'),
          series: 'Chronicles',
          showHeading: false,
          onOpen: (_) {},
        ),
      ),
    );
    expect(find.text('The end'), findsNothing);
    expect(find.text('The next book in Chronicles is ready.'), findsOneWidget);
    expect(find.text('Next: Book four'), findsOneWidget);
  });
}
