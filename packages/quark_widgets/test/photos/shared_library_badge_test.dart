import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

void main() {
  testBothViewports('is a small mark a screen reader can name', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      const Align(alignment: Alignment.topLeft, child: SharedLibraryBadge()),
      size: size,
    );

    expect(find.bySemanticsLabel('In the shared library'), findsOneWidget);
    expect(
      tester.getSize(find.byType(SharedLibraryBadge)).height,
      lessThan(24),
    );
    expect(tester.takeException(), isNull);
  });
}
