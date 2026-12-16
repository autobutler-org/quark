import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// The due-reminder bar above the calendar views.
final _now = DateTime(2026, 9, 29, 15, 40);

final _vet = CalendarEventItem(
  eventId: 14,
  title: 'Vet',
  start: DateTime(2026, 9, 29, 16),
  end: DateTime(2026, 9, 29, 16, 45),
  reminderMinutes: 30,
);

final _rent = CalendarEventItem(
  eventId: 1,
  title: 'Rent due',
  start: DateTime(2026, 9, 30),
  end: DateTime(2026, 10, 1),
  allDay: true,
  reminderMinutes: 900,
);

void main() {
  for (final (name, item, text) in [
    (
      'says when a timed event starts',
      _vet,
      'Vet starts at 4:00 PM · in 20 min',
    ),
    ('says which day an all-day event falls on', _rent, 'Rent due is tomorrow'),
  ]) {
    testWidgets(name, (tester) async {
      await pumpAt(tester, CalendarReminderBanner(item: item, now: _now));
      expect(find.text(text), findsOneWidget);
      expect(find.text('Open'), findsNothing);
    });
  }

  testWidgets('opens and dismisses', (tester) async {
    var opens = 0;
    var dismissals = 0;
    await pumpAt(
      tester,
      CalendarReminderBanner(
        item: _vet,
        now: _now,
        onOpen: () => opens++,
        onDismiss: () => dismissals++,
      ),
    );
    await tester.tap(
      find.byKey(const ValueKey('calendar_reminder_open_14_2026-09-29')),
    );
    await tester.tap(
      find.byKey(const ValueKey('calendar_reminder_dismiss_14_2026-09-29')),
    );
    expect((opens, dismissals), (1, 1));
  });

  testTextScales('holds together', (tester, size) async {
    final long = CalendarEventItem(
      eventId: 9,
      title:
          'Parent–teacher conference with Ms. Abernathy-Richardson about the field trip',
      start: DateTime(2026, 9, 29, 16),
      end: DateTime(2026, 9, 29, 17),
      reminderMinutes: 30,
    );
    await pumpAt(
      tester,
      Padding(
        padding: const EdgeInsets.all(16),
        child: CalendarReminderBanner(
          item: long,
          now: _now,
          onOpen: () {},
          onDismiss: () {},
        ),
      ),
      size: size,
    );
    await expectHoldsTogether(tester, size);
  });
}
