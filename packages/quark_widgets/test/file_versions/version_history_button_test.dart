import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// The editor bar's version history action (#4714): a history glyph with
/// its tooltip at both viewports, a tap that calls back, and a null handler
/// that disables it.
void main() {
  const key = ValueKey('version_history_button');

  testBothViewports('shows the history glyph with its tooltip', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      Center(child: VersionHistoryButton(onPressed: () {})),
      size: size,
    );
    expect(find.byKey(key), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(key),
        matching: find.byIcon(QuarkIcons.history),
      ),
      findsOneWidget,
    );
    expect(find.byTooltip(VersionHistoryButton.label), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a tap calls back', (tester) async {
    var taps = 0;
    await pumpAt(
      tester,
      Center(child: VersionHistoryButton(onPressed: () => taps++)),
    );
    await tester.tap(find.byKey(key));
    expect(taps, 1);
  });

  testWidgets('a null handler disables it', (tester) async {
    await pumpAt(
      tester,
      const Center(child: VersionHistoryButton(onPressed: null)),
    );
    await tester.tap(find.byKey(key), warnIfMissed: false);
    final button = tester.widget<QuarkBarIconButton>(
      find.byType(QuarkBarIconButton),
    );
    expect(button.onPressed, isNull);
  });
}
