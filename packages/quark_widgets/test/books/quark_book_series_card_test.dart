import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// A series' card: the name, the count in words, the first cover only when
/// there is one, and one tap target that opens the series.
void main() {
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
}
