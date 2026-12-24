import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

void main() {
  const catalog = [
    CalendarHolidayCountryOption(
      code: 'US',
      name: 'United States',
      hasObservances: true,
      subdivisions: [
        CalendarHolidaySubdivisionOption(code: 'CA', name: 'California'),
        CalendarHolidaySubdivisionOption(code: 'NY', name: 'New York'),
      ],
    ),
    CalendarHolidayCountryOption(
      code: 'GB',
      name: 'United Kingdom',
      subdivisions: [
        CalendarHolidaySubdivisionOption(code: 'ENG', name: 'England'),
        CalendarHolidaySubdivisionOption(code: 'SCT', name: 'Scotland'),
      ],
    ),
  ];

  const calendars = [
    CalendarHolidayCalendarOption(
      id: 'christian_western',
      name: 'Christian (Western)',
    ),
    CalendarHolidayCalendarOption(id: 'jewish', name: 'Jewish'),
    CalendarHolidayCalendarOption(
      id: 'islamic',
      name: 'Islamic',
      lunarNote:
          'Dates follow the standard lunar calendar and may shift by a day '
          'based on local moon sighting.',
    ),
  ];

  testBothViewports(
    'CalendarHolidaysSettings off state offers one-tap suggested start',
    (tester, viewport) async {
      String? added;
      await pumpAt(
        tester,
        SingleChildScrollView(
          child: CalendarHolidaysSettings(
            canEdit: true,
            catalog: catalog,
            selected: const [],
            suggestedCountry: catalog.first,
            showHolidays: true,
            onAddCountry: (code) => added = code,
          ),
        ),
        size: viewport,
      );
      expect(
        find.text('Turn on public holidays for United States'),
        findsOneWidget,
      );
      expect(find.text('Choose another country'), findsOneWidget);
      await tester.tap(
        find.byKey(const ValueKey('calendar_holidays_turn_on_suggested')),
      );
      expect(added, 'US');
    },
  );

  testBothViewports(
    'CalendarHolidaysSettings on state renders regions, toggle, and update note',
    (tester, viewport) async {
      bool? toggled;
      await pumpAt(
        tester,
        SingleChildScrollView(
          child: CalendarHolidaysSettings(
            canEdit: true,
            catalog: catalog,
            selected: const [
              CalendarHolidayEntry(code: 'US', subdivision: 'CA'),
            ],
            showHolidays: true,
            updateNoticeYear: 2034,
            onAddCountry: (_) {},
            onSubdivisionChanged: (_, _) {},
            onRemoveCountry: (_) {},
            onShowHolidaysChanged: (on) => toggled = on,
          ),
        ),
        size: viewport,
      );
      expect(find.text('United States'), findsOneWidget);
      expect(find.text('State, province, or region'), findsOneWidget);
      expect(find.text('Add another country'), findsOneWidget);
      expect(
        find.text(
          'Holiday dates are included through 2034. Update your Quark for '
          'later years.',
        ),
        findsOneWidget,
      );
      await tester.tap(
        find.byKey(const ValueKey('calendar_holidays_show_toggle')),
      );
      expect(toggled, isFalse);
    },
  );

  testWidgets(
    'CalendarHolidaysSettings lets non-admin view read-only and toggle visibility',
    (tester) async {
      bool? toggled;
      await pumpAt(
        tester,
        SingleChildScrollView(
          child: CalendarHolidaysSettings(
            canEdit: false,
            catalog: catalog,
            selected: const [
              CalendarHolidayEntry(code: 'GB', subdivision: 'SCT'),
            ],
            showHolidays: true,
            onShowHolidaysChanged: (on) => toggled = on,
          ),
        ),
        size: narrowViewport,
      );
      expect(find.text('United Kingdom'), findsOneWidget);
      expect(find.text('Scotland'), findsOneWidget);
      expect(find.text('Add another country'), findsNothing);
      expect(
        find.byKey(const ValueKey('calendar_holidays_remove_0')),
        findsNothing,
      );
      await tester.tap(
        find.byKey(const ValueKey('calendar_holidays_show_toggle')),
      );
      expect(toggled, isFalse);
    },
  );

  testWidgets(
    'CalendarHolidaysSettings searchable country picker selects code',
    (tester) async {
      String? added;
      await pumpAt(
        tester,
        CalendarHolidaysSettings(
          canEdit: true,
          catalog: catalog,
          selected: const [],
          showHolidays: true,
          onAddCountry: (code) => added = code,
        ),
        size: wideViewport,
      );
      await tester.tap(
        find.byKey(const ValueKey('calendar_holidays_choose_country')),
      );
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('calendar_holidays_country_search')),
        'kingdom',
      );
      await tester.pump();
      expect(find.text('United States'), findsNothing);
      await tester.tap(
        find.byKey(const ValueKey('calendar_holidays_country_option_GB')),
      );
      await tester.pumpAndSettle();
      expect(added, 'GB');
    },
  );

  testBothViewports(
    'CalendarHolidaysSettings renders observances and religious/cultural calendars',
    (tester, viewport) async {
      (int, bool)? obsChange;
      (String, bool)? calChange;
      await pumpAt(
        tester,
        SingleChildScrollView(
          child: CalendarHolidaysSettings(
            canEdit: true,
            catalog: catalog,
            selected: const [
              CalendarHolidayEntry(code: 'US', subdivision: 'CA'),
            ],
            calendars: calendars,
            selectedCalendars: const ['jewish'],
            showHolidays: true,
            onObservancesChanged: (i, on) => obsChange = (i, on),
            onCalendarToggled: (id, on) => calChange = (id, on),
            onShowHolidaysChanged: (_) {},
          ),
        ),
        size: viewport,
      );

      expect(find.text('Include non-public observances'), findsOneWidget);
      expect(find.text('Religious and cultural calendars'), findsOneWidget);
      expect(find.text('Jewish'), findsOneWidget);
      expect(
        find.text(
          'Dates follow the standard lunar calendar and may shift by a day '
          'based on local moon sighting.',
        ),
        findsOneWidget,
      );

      await tester.tap(
        find.byKey(const ValueKey('calendar_holidays_observances_0')),
      );
      expect(obsChange, (0, true));

      final islamicToggle = find.byKey(
        const ValueKey('calendar_holidays_calendar_islamic'),
      );
      await tester.ensureVisible(islamicToggle);
      await tester.pumpAndSettle();
      await tester.tap(islamicToggle);
      expect(calChange, ('islamic', true));
      expect(tester.takeException(), isNull);
    },
  );

  testBothViewports(
    'CalendarHolidaysSettings shows Show holidays when only a religious calendar is enabled',
    (tester, viewport) async {
      bool? toggled;
      await pumpAt(
        tester,
        SingleChildScrollView(
          child: CalendarHolidaysSettings(
            canEdit: false,
            catalog: catalog,
            selected: const [],
            calendars: calendars,
            selectedCalendars: const ['islamic'],
            showHolidays: true,
            onShowHolidaysChanged: (on) => toggled = on,
          ),
        ),
        size: viewport,
      );
      expect(find.text('Islamic'), findsOneWidget);
      expect(find.text('Jewish'), findsNothing);
      await tester.tap(
        find.byKey(const ValueKey('calendar_holidays_show_toggle')),
      );
      expect(toggled, isFalse);
      expect(tester.takeException(), isNull);
    },
  );
}
