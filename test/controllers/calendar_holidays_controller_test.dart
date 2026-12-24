import 'dart:ui' show Locale;

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/calendar_controller.dart';
import 'package:quark/controllers/calendar_holidays_controller.dart';
import 'package:quark/controllers/calendar_search_controller.dart';
import 'package:quark/models/calendar_holiday.dart';
import 'package:quark/models/calendar_view.dart';
import 'package:quark_widgets/quark_widgets.dart';

void main() {
  const catalog = CalendarHolidayCatalog(
    firstYear: 2024,
    lastYear: 2034,
    countries: [
      CalendarHolidayCountryOption(
        code: 'US',
        name: 'United States',
        subdivisions: [
          CalendarHolidaySubdivisionOption(code: 'CA', name: 'California'),
        ],
      ),
      CalendarHolidayCountryOption(
        code: 'GB',
        name: 'United Kingdom',
        subdivisions: [
          CalendarHolidaySubdivisionOption(code: 'SCT', name: 'Scotland'),
        ],
      ),
    ],
  );

  test(
    'CalendarHolidaysController loads, suggests locale country, edits countries, and toggles hideHolidays with rollback',
    () async {
      var savedHousehold = const CalendarHolidaySettings(
        firstYear: 2024,
        lastYear: 2034,
      );
      var mySettings = <String, dynamic>{};
      var failPersonalSave = false;
      var changedCalls = 0;

      final controller =
          CalendarHolidaysController(
              loadCatalog: () async => catalog,
              loadSettings: () async => savedHousehold,
              saveSettings: (next) async {
                savedHousehold = next.copyWith(firstYear: 2024, lastYear: 2034);
                return savedHousehold;
              },
              loadMySettings: () async => Map<String, dynamic>.from(mySettings),
              updateMySettings: (change) async {
                if (failPersonalSave) throw Exception('network error');
                mySettings = change(Map<String, dynamic>.from(mySettings));
                return mySettings;
              },
              clock: () => DateTime(2033, 6, 1),
              deviceLocale: () => const Locale('en', 'US'),
            )
            ..onHolidaysChanged = () async {
              changedCalls++;
            };
      addTearDown(controller.dispose);

      await controller.load(includeCatalog: true);
      expect(controller.suggestedCountry?.code, 'US');
      expect(controller.updateNoticeYear, 2034);
      expect(controller.enabled, isFalse);
      expect(controller.showHolidays, isTrue);

      await controller.addCountry('US');
      expect(controller.enabled, isTrue);
      expect(controller.selectedEntries, const [
        CalendarHolidayEntry(code: 'US'),
      ]);
      expect(changedCalls, 1);

      await controller.setSubdivision(0, 'CA');
      expect(controller.selectedEntries.single.subdivision, 'CA');
      expect(changedCalls, 2);

      // Personal hideHolidays persists to /settings/me and removes when shown again.
      await controller.setShowHolidays(false);
      expect(controller.showHolidays, isFalse);
      expect(controller.visible, isFalse);
      expect(mySettings['hideHolidays'], isTrue);

      await controller.setShowHolidays(true);
      expect(controller.showHolidays, isTrue);
      expect(mySettings.containsKey('hideHolidays'), isFalse);

      // Failed save rolls back immediately.
      failPersonalSave = true;
      await expectLater(controller.setShowHolidays(false), throwsException);
      expect(controller.showHolidays, isTrue);

      await controller.removeCountryAt(0);
      expect(controller.enabled, isFalse);
    },
  );

  test(
    'CalendarController keeps holidays out of occurrences/reminders and hides them when toggled off',
    () async {
      final holiday = CalendarHoliday(
        date: DateTime(2026, 11, 26),
        title: 'Thanksgiving Day',
        source: 'United States',
      );
      final holidays = CalendarHolidaysController(
        loadCatalog: () async => catalog,
        loadSettings: () async => const CalendarHolidaySettings(
          countries: [CalendarHolidayEntry(code: 'US')],
          firstYear: 2024,
          lastYear: 2034,
        ),
        saveSettings: (s) async => s,
        loadMySettings: () async => const {},
        updateMySettings: (change) async => change({}),
      );
      final calendar = CalendarController(
        listEvents: (_, _) async => const [],
        listHolidays: (_, _) async => [holiday],
        listPeople: () async => const [],
        canListPeople: () => false,
        syncAlerts: () async {},
        clock: () => DateTime(2026, 11, 26, 9),
        holidays: holidays,
      );
      addTearDown(calendar.dispose);

      await calendar.show(CalendarView.month, DateTime(2026, 11, 1));
      await calendar.holidays.load();

      expect(calendar.occurrences, isEmpty);
      expect(calendar.dueReminder, isNull);
      expect(calendar.viewHolidays, hasLength(1));
      expect(calendar.viewHolidays.single.title, 'Thanksgiving Day');

      await calendar.holidays.setShowHolidays(false);
      expect(calendar.viewHolidays, isEmpty);
    },
  );

  test('CalendarSearchController surfaces matching holidays', () async {
    final search = CalendarSearchController(
      debounce: Duration.zero,
      clock: () => DateTime(2026, 11, 1),
      searchCalendar: (_) async => CalendarSearchResponse(
        results: const [],
        holidays: [
          CalendarHolidaySearchResult(
            title: 'Thanksgiving Day',
            source: 'United States',
            nextOccurrence: DateTime(2026, 11, 26),
          ),
        ],
      ),
    );
    addTearDown(search.dispose);

    await search.searchNow('thanksgiving');
    expect(search.comingUp, isEmpty);
    expect(search.earlier, isEmpty);
    expect(search.holidays, hasLength(1));
    expect(search.holidays.single.title, 'Thanksgiving Day');
    expect(search.holidays.single.primaryDate, DateTime(2026, 11, 26));
  });
}
