import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

final _photos = [
  AutoAddLogItem(
    id: 'a',
    name: 'IMG_20240704_a_very_long_name_for_a_garden_photo_at_dusk.jpg',
    folder: 'DCIM/Garden/2024/July',
    addedAt: DateTime(2024, 7, 5),
  ),
  AutoAddLogItem(id: 'b', name: 'IMG_0001.JPG', addedAt: DateTime(2024, 7, 6)),
];

void main() {
  testBothViewports('lists each photo with its folder and day, and fits', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      SingleChildScrollView(child: AutoAddLogList(photos: _photos)),
      size: size,
    );
    expect(tester.takeException(), isNull);
    expect(find.byKey(const ValueKey('auto_add_log_a')), findsOneWidget);
    expect(find.text('IMG_0001.JPG'), findsOneWidget);
    expect(find.textContaining('DCIM/Garden/2024/July'), findsOneWidget);
    expect(find.textContaining('added '), findsNWidgets(2));
  });

  testWidgets('shows loading, an error, and an empty log', (tester) async {
    await pumpAt(tester, const AutoAddLogList(photos: [], isLoading: true));
    expect(find.byType(QuarkLoader), findsOneWidget);

    await pumpAt(
      tester,
      const AutoAddLogList(photos: [], error: 'Couldn\'t load the log.'),
    );
    expect(find.text('Couldn\'t load the log.'), findsOneWidget);

    await pumpAt(tester, const AutoAddLogList(photos: []));
    expect(find.text('The rule has not added any photos yet.'), findsOneWidget);
  });
}
