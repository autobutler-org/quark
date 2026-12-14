import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// The "Let several people use one photo frame" switch on Quark admin › People
/// (#3438).
void main() {
  testBothViewports('shows the setting and reports the new one', (
    tester,
    size,
  ) async {
    final changes = <bool>[];
    await pumpAt(
      tester,
      SharedScreensTile(enabled: false, onChanged: changes.add),
      size: size,
    );

    expect(find.text('Let several people use one photo frame'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('shared_screens_toggle')));
    await tester.pump();

    expect(changes, [true]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('holds still while a change is saving', (tester) async {
    final changes = <bool>[];
    await pumpAt(
      tester,
      SharedScreensTile(enabled: true, isBusy: true, onChanged: changes.add),
    );

    await tester.tap(find.byKey(const ValueKey('shared_screens_toggle')));
    await tester.pump();

    expect(changes, isEmpty);
    expect(find.textContaining('Saving', findRichText: true), findsOneWidget);
  });

  // Who sees what is said in words, not left to the switch's color.
  for (final (state, enabled, sentence) in [
    ('On', true, 'Anyone in front of the frame can show'),
    ('Off', false, 'the first person is signed out'),
  ]) {
    testWidgets('says $state and what it means', (tester) async {
      await pumpAt(
        tester,
        SharedScreensTile(enabled: enabled, onChanged: (_) {}),
      );

      expect(
        find.textContaining('$state · ', findRichText: true),
        findsOneWidget,
      );
      expect(find.textContaining(sentence, findRichText: true), findsOneWidget);
    });
  }
}
