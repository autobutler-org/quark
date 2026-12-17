import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// The Dark at night control (#4859): the switch, and the start and end
/// times picked with the system time picker.
void main() {
  late List<bool> switched;
  late List<TimeOfDay> starts;
  late List<TimeOfDay> ends;

  setUp(() {
    switched = [];
    starts = [];
    ends = [];
  });

  Widget control({required bool enabled}) => Padding(
    padding: const EdgeInsets.all(24),
    child: QuarkReaderNightControl(
      enabled: enabled,
      start: const TimeOfDay(hour: 21, minute: 0),
      end: const TimeOfDay(hour: 7, minute: 0),
      nightLabel: 'Black',
      onEnabledChanged: switched.add,
      onStartChanged: starts.add,
      onEndChanged: ends.add,
    ),
  );

  testWidgets('the switch calls back, and off hides the times', (tester) async {
    await pumpAt(tester, control(enabled: false));
    expect(find.byKey(const ValueKey('reader_night_start')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('reader_night')));
    expect(switched, [true]);
  });

  testBothViewports('says the times and the night color', (tester, size) async {
    await pumpAt(tester, control(enabled: true), size: size);
    expect(
      find.text('From 9:00 PM until 7:00 AM the page is Black.'),
      findsOne,
    );
    expect(find.text('From 9:00 PM'), findsOneWidget);
    expect(find.text('Until 7:00 AM'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a time button opens the time picker and reports the time', (
    tester,
  ) async {
    await pumpAt(tester, control(enabled: true));
    await tester.tap(find.byKey(const ValueKey('reader_night_start')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    expect(starts, [const TimeOfDay(hour: 21, minute: 0)]);

    await tester.tap(find.byKey(const ValueKey('reader_night_end')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(ends, isEmpty);
  });

  testBothViewports('meets the tap target guidelines', (tester, size) async {
    await pumpAt(tester, control(enabled: true), size: size);
    await expectTapTargetGuidelines(tester);
  });
}
