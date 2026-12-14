import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// #4230: a dashed tile that adds one more to a row of tiles.
void main() {
  const key = ValueKey('add');

  testBothViewports('fills the box it is given, around a plus', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      const Center(
        child: SizedBox(
          width: 96,
          height: 54,
          child: QuarkAddTile(key: key, tooltip: 'New slide'),
        ),
      ),
      size: size,
    );
    expect(tester.takeException(), isNull);
    expect(tester.getSize(find.byKey(key)), const Size(96, 54));
    expect(find.byIcon(QuarkIcons.add), findsOneWidget);
  });

  testWidgets('a tap adds; without an action it is disabled', (tester) async {
    final semantics = tester.ensureSemantics();
    var added = 0;
    Widget tile(VoidCallback? onPressed) => Center(
      child: SizedBox(
        width: 96,
        height: 54,
        child: QuarkAddTile(
          key: key,
          tooltip: 'New slide',
          onPressed: onPressed,
        ),
      ),
    );
    await pumpAt(tester, tile(() => added++), size: narrowViewport);
    await tester.tap(find.byKey(key));
    expect(added, 1);
    expect(
      tester.getSemantics(find.byKey(key)),
      isSemantics(
        label: 'New slide',
        isButton: true,
        hasEnabledState: true,
        isEnabled: true,
        hasTapAction: true,
      ),
    );

    await pumpAt(tester, tile(null), size: narrowViewport);
    await tester.tap(find.byKey(key));
    expect(added, 1);
    expect(
      tester.getSemantics(find.byKey(key)),
      isSemantics(label: 'New slide', isButton: true, hasEnabledState: true),
    );
    semantics.dispose();
  });
}
