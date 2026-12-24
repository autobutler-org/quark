import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

void main() {
  final nov26 = DateTime(2026, 11, 26);
  final thanksgiving = CalendarHolidayItem(
    date: nov26,
    title: 'Thanksgiving Day',
    source: 'United States',
  );

  testWidgets(
    'CalendarMonthGrid shows holiday chip without hiding empty month notice',
    (tester) async {
      CalendarHolidayItem? tapped;
      await pumpAt(
        tester,
        SizedBox(
          height: 700,
          child: CalendarMonthGrid(
            month: DateTime(2026, 11, 1),
            today: DateTime(2026, 11, 10),
            events: const [],
            holidays: [thanksgiving],
            onHolidayTap: (h) => tapped = h,
            onAddEvent: () {},
          ),
        ),
        size: wideViewport,
      );

      expect(find.text('Thanksgiving Day'), findsOneWidget);
      expect(find.text('Nothing planned this month'), findsOneWidget);

      await tester.tap(
        find.byKey(ValueKey('calendar_holiday_${thanksgiving.key}')),
      );
      expect(tapped, thanksgiving);
    },
  );

  testWidgets(
    'CalendarMonthView on phone adds no event dot and keeps Nothing on this day',
    (tester) async {
      await pumpAt(
        tester,
        SizedBox(
          height: 600,
          child: CalendarMonthView(
            selectedDay: nov26,
            today: DateTime(2026, 11, 10),
            events: const [],
            holidays: [thanksgiving],
            onAddOn: (_) {},
          ),
        ),
        size: narrowViewport,
      );

      expect(
        find.byKey(const ValueKey('calendar_dots_2026-11-26')),
        findsNothing,
      );
      expect(find.text('Thanksgiving Day'), findsOneWidget);
      expect(find.text('Nothing on this day'), findsOneWidget);
    },
  );

  testWidgets(
    'CalendarTimeGrid shows holiday in all-day row and keeps Free day',
    (tester) async {
      await pumpAt(
        tester,
        SizedBox(
          height: 600,
          child: CalendarTimeGrid(
            days: [nov26],
            today: DateTime(2026, 11, 10),
            events: const [],
            holidays: [thanksgiving],
            onAddEvent: () {},
          ),
        ),
        size: wideViewport,
      );

      expect(find.text('Thanksgiving Day'), findsOneWidget);
      expect(find.text('Free day'), findsOneWidget);
    },
  );

  testWidgets(
    'CalendarAgendaList keeps Nothing this week and Next link with holiday note',
    (tester) async {
      final week = CalendarDates.weekOf(nov26);
      final nextEvent = CalendarEventItem(
        eventId: 1,
        title: 'Dentist',
        start: DateTime(2026, 12, 3, 10),
        end: DateTime(2026, 12, 3, 11),
      );
      await pumpAt(
        tester,
        SizedBox(
          height: 600,
          child: CalendarAgendaList(
            days: [
              for (final d in week) CalendarDayEvents(day: d, events: const []),
            ],
            today: DateTime(2026, 11, 24),
            holidays: [thanksgiving],
            nextEvent: nextEvent,
            onNextEventTap: (_) {},
          ),
        ),
        size: narrowViewport,
      );

      expect(find.text('Nothing this week'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('calendar_agenda_empty_week_holidays')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('calendar_agenda_next')),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'CalendarUpcomingList ignores holiday-only days and annotates days with events',
    (tester) async {
      // Holiday-only list still shows "Nothing coming up".
      await pumpAt(
        tester,
        SizedBox(
          height: 600,
          child: CalendarUpcomingList(
            days: const [],
            today: DateTime(2026, 11, 20),
            now: DateTime(2026, 11, 20, 9),
            holidays: [thanksgiving],
          ),
        ),
        size: wideViewport,
      );
      expect(find.text('Nothing coming up'), findsOneWidget);
      expect(find.textContaining('Thanksgiving Day'), findsNothing);

      // Day with a household event quietly appends the holiday name to its header.
      final dinner = CalendarEventItem(
        eventId: 2,
        title: 'Family dinner',
        start: DateTime(2026, 11, 26, 17),
        end: DateTime(2026, 11, 26, 20),
      );
      await pumpAt(
        tester,
        SizedBox(
          height: 600,
          child: CalendarUpcomingList(
            days: [
              CalendarDayEvents(day: nov26, events: [dinner]),
            ],
            today: DateTime(2026, 11, 20),
            now: DateTime(2026, 11, 20, 9),
            holidays: [thanksgiving],
          ),
        ),
        size: wideViewport,
      );
      expect(find.text('Family dinner'), findsOneWidget);
      expect(find.textContaining('Thanksgiving Day'), findsOneWidget);
    },
  );

  testWidgets(
    'CalendarSearchResults shows Holidays section below Coming up and above Earlier',
    (tester) async {
      CalendarHolidaySearchItem? tapped;
      final holidayHit = CalendarHolidaySearchItem(
        title: 'Thanksgiving Day',
        source: 'United States',
        nextDate: nov26,
      );
      final upcomingEvent = CalendarEventItem(
        eventId: 3,
        title: 'Thanksgiving dinner',
        start: DateTime(2026, 11, 26, 17),
        end: DateTime(2026, 11, 26, 20),
      );
      final earlierEvent = CalendarEventItem(
        eventId: 4,
        title: 'Thanksgiving 2025',
        start: DateTime(2025, 11, 27, 17),
        end: DateTime(2025, 11, 27, 20),
      );

      await pumpAt(
        tester,
        CalendarSearchResults(
          comingUp: [upcomingEvent],
          earlier: [earlierEvent],
          holidays: [holidayHit],
          hasSearched: true,
          onHolidayTap: (h) => tapped = h,
        ),
        size: wideViewport,
      );

      final comingUpY = tester.getTopLeft(find.text('Coming up')).dy;
      final holidaysY = tester.getTopLeft(find.text('Holidays')).dy;
      final earlierY = tester.getTopLeft(find.text('Earlier')).dy;
      expect(comingUpY, lessThan(holidaysY));
      expect(holidaysY, lessThan(earlierY));

      await tester.tap(
        find.byKey(ValueKey('calendar_search_holiday_${holidayHit.key}')),
      );
      expect(tapped, holidayHit);
    },
  );

  testBothViewports(
    'CalendarAgendaList offers Show holidays switch when holidays are enabled',
    (tester, size) async {
      final week = CalendarDates.weekOf(nov26);
      bool? toggled;
      await pumpAt(
        tester,
        SizedBox(
          height: 600,
          child: CalendarAgendaList(
            days: [
              for (final d in week) CalendarDayEvents(day: d, events: const []),
            ],
            today: DateTime(2026, 11, 24),
            holidays: [thanksgiving],
            canToggleHolidays: true,
            showHolidays: true,
            onShowHolidaysChanged: (on) => toggled = on,
          ),
        ),
        size: size,
      );

      expect(find.text('Show holidays'), findsOneWidget);
      await tester.tap(
        find.byKey(const ValueKey('calendar_agenda_show_holidays')),
      );
      expect(toggled, isFalse);
      expect(tester.takeException(), isNull);
    },
  );
}
