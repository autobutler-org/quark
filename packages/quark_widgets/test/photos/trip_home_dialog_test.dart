import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

void main() {
  testBothViewports('shows the three fields and lays out', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      TripHomeDialog(onSave: (_, _, _) {}, onCancel: () {}),
      size: size,
    );

    expect(find.text('Latitude'), findsOneWidget);
    expect(find.text('Longitude'), findsOneWidget);
    expect(find.text('Home radius (km)'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('saves only a position on the globe', (tester) async {
    final saved = <(double, double, double)>[];
    await pumpAt(
      tester,
      TripHomeDialog(
        onSave: (lat, lon, radius) => saved.add((lat, lon, radius)),
        onCancel: () {},
      ),
    );
    final save = find.byKey(const ValueKey('trip_home_save'));

    await tester.enterText(find.byKey(const ValueKey('trip_home_lat')), '91');
    await tester.enterText(
      find.byKey(const ValueKey('trip_home_lon')),
      '-3.19',
    );
    await tester.pump();
    await tester.tap(save);
    expect(saved, isEmpty);

    await tester.enterText(
      find.byKey(const ValueKey('trip_home_lat')),
      '55.95',
    );
    await tester.enterText(
      find.byKey(const ValueKey('trip_home_radius')),
      '30',
    );
    await tester.pump();
    await tester.tap(save);
    expect(saved, [(55.95, -3.19, 30.0)]);
  });

  testWidgets('starts from the values given, and cancels', (tester) async {
    var canceled = 0;
    await pumpAt(
      tester,
      TripHomeDialog(
        initialLat: 1.5,
        initialLon: 2.5,
        onSave: (_, _, _) {},
        onCancel: () => canceled++,
      ),
    );

    expect(find.text('1.5'), findsOneWidget);
    expect(find.text('50'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('trip_home_cancel')));
    expect(canceled, 1);
  });
}
