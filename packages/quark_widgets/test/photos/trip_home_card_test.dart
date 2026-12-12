import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

void main() {
  testBothViewports('says the message and offers both buttons', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      TripHomeCard(
        message: 'Most of your photos were taken near Edinburgh. Is that home?',
        confirmLabel: 'Yes, that is home',
        onConfirm: () {},
        onEdit: () {},
      ),
      size: size,
    );

    expect(find.textContaining('Edinburgh'), findsOneWidget);
    expect(find.text('Yes, that is home'), findsOneWidget);
    expect(find.text('Change home'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('each button reaches its callback', (tester) async {
    final events = <String>[];
    await pumpAt(
      tester,
      TripHomeCard(
        message: 'Is that home?',
        confirmLabel: 'Yes',
        onConfirm: () => events.add('confirm'),
        onEdit: () => events.add('edit'),
      ),
    );

    await tester.tap(find.byKey(const ValueKey('trip_home_confirm')));
    await tester.tap(find.byKey(const ValueKey('trip_home_edit')));

    expect(events, ['confirm', 'edit']);
  });

  testWidgets('leaves confirm out without one, and disables while busy', (
    tester,
  ) async {
    var edits = 0;
    await pumpAt(
      tester,
      TripHomeCard(message: 'Home', onEdit: () => edits++, isBusy: true),
    );

    expect(find.byKey(const ValueKey('trip_home_confirm')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('trip_home_edit')));
    expect(edits, 0);
  });
}
