import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// Settings › People row for printing the household sheet (#5224).
void main() {
  testBothViewports('renders and fires onPrint when tapped', (
    tester,
    size,
  ) async {
    var tapped = 0;
    await pumpAt(
      tester,
      Scaffold(body: HouseholdSheetTile(onPrint: () => tapped++)),
      size: size,
    );

    expect(find.text('Print household sheet'), findsOneWidget);
    expect(find.text('Printable family sheet (no passwords).'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('household_sheet_tile')));
    await tester.pump();
    expect(tapped, 1);
    expect(tester.takeException(), isNull);
  });
}
