import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

const _photos = [
  CollectionExclusionItem(
    id: 'a',
    name: 'Screenshot_20240301_a_very_long_name_for_a_bank_statement.png',
    folder: 'Pictures/Screenshots/2024/March',
  ),
  CollectionExclusionItem(id: 'b', name: 'IMG_0001.PNG'),
];

void main() {
  testBothViewports('lists each photo with its folder and fits', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      SingleChildScrollView(
        child: CollectionExclusionList(photos: _photos, onRestore: (_) {}),
      ),
      size: size,
    );
    expect(tester.takeException(), isNull);
    expect(find.text('IMG_0001.PNG'), findsOneWidget);
    expect(find.text('Pictures/Screenshots/2024/March'), findsOneWidget);
  });

  testWidgets('Put back hands the photo out', (tester) async {
    final restored = <String>[];
    await pumpAt(
      tester,
      CollectionExclusionList(photos: _photos, onRestore: restored.add),
    );
    await tester.tap(
      find.byKey(const ValueKey('collection_exclusion_restore_b')),
    );
    expect(restored, ['b']);
  });

  testWidgets('shows loading, an error, and an empty list', (tester) async {
    await pumpAt(
      tester,
      CollectionExclusionList(
        photos: const [],
        isLoading: true,
        onRestore: (_) {},
      ),
    );
    expect(find.byType(QuarkLoader), findsOneWidget);

    await pumpAt(
      tester,
      CollectionExclusionList(
        photos: const [],
        error: "Couldn't load the photos.",
        onRestore: (_) {},
      ),
    );
    expect(find.text("Couldn't load the photos."), findsOneWidget);

    await pumpAt(
      tester,
      CollectionExclusionList(photos: const [], onRestore: (_) {}),
    );
    expect(find.text('No photos have been taken out.'), findsOneWidget);
  });
}
