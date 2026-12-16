import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

const _timed = ValueKey('settings_new_event_reminder_timed');
const _allDay = ValueKey('settings_new_event_reminder_all_day');

/// The Settings section choosing a new calendar event's reminder (#4850).
void main() {
  testBothViewports('shows both choices and fits', (tester, size) async {
    await pumpAt(
      tester,
      SingleChildScrollView(
        child: NewEventReminderSetting(
          timed: 60,
          allDay: null,
          onTimedChanged: (_) {},
          onAllDayChanged: (_) {},
        ),
      ),
      size: size,
    );

    expect(find.text('Remind me before new events'), findsOneWidget);
    expect(find.text('1 hour before'), findsOneWidget);
    expect(find.text('None'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('reports the timed reminder picked', (tester) async {
    final picks = <int?>[];
    await pumpAt(
      tester,
      NewEventReminderSetting(
        timed: 60,
        allDay: null,
        onTimedChanged: picks.add,
        onAllDayChanged: (_) {},
      ),
    );

    await tester.tap(find.byKey(_timed));
    await tester.pumpAndSettle();
    await tester.tap(find.text('1 day before').last);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(_timed));
    await tester.pumpAndSettle();
    await tester.tap(find.text('None').last);
    await tester.pumpAndSettle();

    expect(picks, [1440, null]);
  });

  testWidgets('reports the all-day reminder picked', (tester) async {
    final picks = <int?>[];
    await pumpAt(
      tester,
      NewEventReminderSetting(
        timed: null,
        allDay: null,
        onTimedChanged: (_) {},
        onAllDayChanged: picks.add,
      ),
    );

    await tester.tap(find.byKey(_allDay));
    await tester.pumpAndSettle();
    await tester.tap(find.text('On the day, 9 AM').last);
    await tester.pumpAndSettle();

    expect(picks, [-540]);
  });

  testWidgets('keeps a value that is not among the choices', (tester) async {
    await pumpAt(
      tester,
      const NewEventReminderSetting(timed: 30, allDay: null),
    );

    expect(find.text('30 min before'), findsOneWidget);
  });

  testWidgets('null callbacks disable the dropdowns', (tester) async {
    await pumpAt(
      tester,
      const NewEventReminderSetting(timed: 60, allDay: -540),
    );

    for (final key in [_timed, _allDay]) {
      expect(
        tester.widget<QuarkDropdownField<String>>(find.byKey(key)).onChanged,
        isNull,
      );
    }
  });
}
