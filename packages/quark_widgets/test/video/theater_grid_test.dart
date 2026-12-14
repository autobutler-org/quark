import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

final _films = [
  for (var i = 0; i < 12; i++)
    TheaterTileItem(id: 'film$i', title: 'Film $i', subtitle: '${2000 + i}'),
];

void main() {
  testBothViewports('lays out a tile per film without overflowing', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      TheaterGrid(
        items: _films,
        emptyHeadline: 'No films yet',
        header: const Text('Continue watching here'),
        onOpen: (_) {},
      ),
      size: size,
    );

    expect(tester.takeException(), isNull);
    expect(find.text('Continue watching here'), findsOneWidget);
    expect(find.byKey(const ValueKey('theater_tile_film0')), findsOneWidget);
    // Several across, wider on a wide screen.
    final first = tester.getTopLeft(
      find.byKey(const ValueKey('theater_tile_film0')),
    );
    final second = tester.getTopLeft(
      find.byKey(const ValueKey('theater_tile_film1')),
    );
    expect(second.dy, first.dy);
  });

  testBothViewports('shows the empty state with nothing to show', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      TheaterGrid(
        items: const [],
        emptyHeadline: 'No films yet',
        emptySubtext: 'Put videos in a folder named Movies.',
        onOpen: (_) {},
      ),
      size: size,
    );

    expect(tester.takeException(), isNull);
    expect(find.text('No films yet'), findsOneWidget);
    expect(find.text('Put videos in a folder named Movies.'), findsOneWidget);
  });

  testWidgets('shows the loader while loading', (tester) async {
    await pumpAt(
      tester,
      TheaterGrid(
        items: const [],
        isLoading: true,
        emptyHeadline: 'No films yet',
        onOpen: (_) {},
      ),
    );
    expect(find.byType(QuarkLoader), findsOneWidget);
    expect(find.text('No films yet'), findsNothing);
  });

  testWidgets('shows the error instead of the tiles', (tester) async {
    await pumpAt(
      tester,
      TheaterGrid(
        items: _films,
        error: "Couldn't load your videos.",
        emptyHeadline: 'No films yet',
        onOpen: (_) {},
      ),
    );
    expect(find.text("Couldn't load your videos."), findsOneWidget);
    expect(find.byKey(const ValueKey('theater_tile_film0')), findsNothing);
  });

  testWidgets('tapping a tile opens its film', (tester) async {
    final opened = <String>[];
    await pumpAt(
      tester,
      TheaterGrid(
        items: _films,
        emptyHeadline: 'No films yet',
        onOpen: (item) => opened.add(item.id),
      ),
    );
    await tester.tap(find.byKey(const ValueKey('theater_tile_film1')));
    expect(opened, ['film1']);
  });
}
