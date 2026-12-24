import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

void main() {
  testBothViewports('renders view-only and contributor copy cleanly', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      const Scaffold(
        body: Column(
          children: [
            SharedAlbumBanner(sharedBy: 'alice'),
            SharedAlbumBanner(sharedBy: 'bob', canAddPhotos: true),
          ],
        ),
      ),
      size: size,
    );

    expect(tester.takeException(), isNull);
    expect(find.text('Shared by alice · View only'), findsOneWidget);
    expect(find.text('Shared by bob · Can add photos'), findsOneWidget);
  });
}
