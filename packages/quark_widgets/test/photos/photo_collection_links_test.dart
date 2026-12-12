import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

void main() {
  testBothViewports('labels both collections and lays out', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      PhotoCollectionLinks(onArchive: () {}, onPrivate: () {}),
      size: size,
    );

    expect(find.text('Archive'), findsOneWidget);
    expect(find.text('Private'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('each link reaches its own callback', (tester) async {
    final events = <String>[];
    await pumpAt(
      tester,
      PhotoCollectionLinks(
        onArchive: () => events.add('archive'),
        onPrivate: () => events.add('private'),
      ),
    );

    await tester.tap(
      find.byKey(const ValueKey('photo_collection_link_archive')),
    );
    await tester.tap(
      find.byKey(const ValueKey('photo_collection_link_private')),
    );

    expect(events, ['archive', 'private']);
  });

  testWidgets('Trips shows only with its callback, and reaches it', (
    tester,
  ) async {
    await pumpAt(
      tester,
      PhotoCollectionLinks(onArchive: () {}, onPrivate: () {}),
    );
    expect(find.text('Trips'), findsNothing);

    var opened = 0;
    await pumpAt(
      tester,
      PhotoCollectionLinks(
        onArchive: () {},
        onPrivate: () {},
        onTrips: () => opened++,
      ),
    );
    await tester.tap(find.byKey(const ValueKey('photo_collection_link_trips')));
    expect(opened, 1);
  });
}
