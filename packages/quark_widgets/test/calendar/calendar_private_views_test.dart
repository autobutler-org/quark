import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// Lock icon indicators for private calendar events across every view (#4840),
/// checked on both narrow (360x640) and wide (1280x800) viewports.
void main() {
  final day = DateTime(2026, 9, 29);
  final now = DateTime(2026, 9, 29, 10, 45);
  final privateTimed = CalendarEventItem(
    eventId: 101,
    title: 'Doctor visit',
    start: DateTime(2026, 9, 29, 11),
    end: DateTime(2026, 9, 29, 12),
    reminderMinutes: 30,
    isPrivate: true,
  );
  final publicTimed = CalendarEventItem(
    eventId: 102,
    title: 'Household dinner',
    start: DateTime(2026, 9, 29, 18),
    end: DateTime(2026, 9, 29, 19),
    household: true,
  );
  final privateAllDay = CalendarEventItem(
    eventId: 103,
    title: 'Personal day',
    start: DateTime(2026, 9, 29),
    end: DateTime(2026, 9, 30),
    allDay: true,
    isPrivate: true,
  );
  final shortPrivate = CalendarEventItem(
    eventId: 104,
    title: 'Quick call',
    start: DateTime(2026, 9, 29, 13),
    end: DateTime(2026, 9, 29, 13, 15),
    isPrivate: true,
  );

  testBothViewports('CalendarEventChip shows a lock only on private events', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          CalendarEventChip(item: privateTimed),
          CalendarEventChip(item: privateAllDay, dense: true),
          CalendarEventChip(item: publicTimed),
        ],
      ),
      size: size,
    );
    expect(
      find.byKey(ValueKey('calendar_private_${privateTimed.key}')),
      findsOneWidget,
    );
    expect(
      find.byKey(ValueKey('calendar_private_${privateAllDay.key}')),
      findsOneWidget,
    );
    expect(
      find.byKey(ValueKey('calendar_private_${publicTimed.key}')),
      findsNothing,
    );
    expect(
      tester
          .widget<Icon>(
            find.byKey(ValueKey('calendar_private_${privateTimed.key}')),
          )
          .icon,
      QuarkIcons.lock_outline,
    );
    expect(tester.takeException(), isNull);
  });

  testBothViewports('CalendarMonthGrid shows a lock on private events', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      SizedBox.fromSize(
        size: size,
        child: CalendarMonthGrid(
          month: day,
          today: day,
          events: [privateTimed, publicTimed],
        ),
      ),
      size: size,
    );
    expect(
      find.byKey(ValueKey('calendar_private_${privateTimed.key}')),
      findsOneWidget,
    );
    expect(
      find.byKey(ValueKey('calendar_private_${publicTimed.key}')),
      findsNothing,
    );
    expect(tester.takeException(), isNull);
  });

  testBothViewports('CalendarTimeGrid shows a lock on private events', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      SizedBox.fromSize(
        size: size,
        child: CalendarTimeGrid(
          days: CalendarDates.weekOf(day),
          today: day,
          now: now,
          initialHour: 10,
          events: [privateAllDay, privateTimed, shortPrivate, publicTimed],
        ),
      ),
      size: size,
    );
    expect(
      find.byKey(ValueKey('calendar_private_${privateAllDay.key}')),
      findsOneWidget,
    );
    expect(
      find.byKey(ValueKey('calendar_private_${privateTimed.key}')),
      findsOneWidget,
    );
    expect(
      find.byKey(ValueKey('calendar_private_${shortPrivate.key}')),
      findsOneWidget,
    );
    expect(
      find.byKey(ValueKey('calendar_private_${publicTimed.key}')),
      findsNothing,
    );
    expect(tester.takeException(), isNull);
  });

  testBothViewports('CalendarAgendaList shows a lock on private events', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      SizedBox.fromSize(
        size: size,
        child: CalendarAgendaList(
          days: [
            CalendarDayEvents(day: day, events: [privateTimed, publicTimed]),
          ],
          today: day,
        ),
      ),
      size: size,
    );
    expect(
      find.byKey(ValueKey('calendar_private_${privateTimed.key}')),
      findsOneWidget,
    );
    expect(
      find.byKey(ValueKey('calendar_private_${publicTimed.key}')),
      findsNothing,
    );
    expect(tester.takeException(), isNull);
  });

  testBothViewports('CalendarUpcomingList shows a lock on private events', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      SizedBox.fromSize(
        size: size,
        child: CalendarUpcomingList(
          days: [
            CalendarDayEvents(day: day, events: [privateTimed, publicTimed]),
          ],
          today: day,
          now: now,
        ),
      ),
      size: size,
    );
    expect(
      find.byKey(ValueKey('calendar_private_${privateTimed.key}')),
      findsOneWidget,
    );
    expect(
      find.byKey(ValueKey('calendar_private_${publicTimed.key}')),
      findsNothing,
    );
    expect(tester.takeException(), isNull);
  });

  testBothViewports('CalendarReminderBanner shows a lock on private events', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          CalendarReminderBanner(item: privateTimed, now: now),
          CalendarReminderBanner(item: publicTimed, now: now),
        ],
      ),
      size: size,
    );
    expect(
      find.byKey(ValueKey('calendar_private_${privateTimed.key}')),
      findsOneWidget,
    );
    expect(
      find.byKey(ValueKey('calendar_private_${publicTimed.key}')),
      findsNothing,
    );
    expect(tester.takeException(), isNull);
  });
}
