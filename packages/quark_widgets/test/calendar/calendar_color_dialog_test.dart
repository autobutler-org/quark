import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// Picks a followed calendar's color (#4885).
void main() {
  testBothViewports('names the calendar and answers with the swatch picked', (
    tester,
    size,
  ) async {
    final events = <String>[];
    await pumpAt(
      tester,
      CalendarColorDialog(
        name: 'School terms',
        value: 2,
        onSelected: (index) => events.add('$index'),
        onCancel: () => events.add('cancel'),
      ),
      size: size,
    );
    expect(find.text('Color for School terms'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('event_color_4')));
    await tester.tap(find.byKey(const ValueKey('calendar_color_cancel')));
    expect(events, ['4', 'cancel']);
    expect(tester.takeException(), isNull);
  });
}
