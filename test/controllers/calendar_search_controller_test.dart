import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/calendar_search_controller.dart';
import 'package:quark/models/calendar_event.dart';
import 'package:quark/models/calendar_search_result.dart';
import 'package:quark_widgets/quark_widgets.dart';

void main() {
  final now = DateTime(2026, 9, 29, 12);

  CalendarEvent makeEvent({
    required int id,
    required String title,
    required DateTime start,
    required DateTime end,
    bool allDay = false,
    CalendarRepeat repeat = CalendarRepeat.none,
    String location = '',
  }) => CalendarEvent(
    id: id,
    title: title,
    location: location,
    start: allDay
        ? DateTime.utc(start.year, start.month, start.day)
        : start.toUtc(),
    end: allDay ? DateTime.utc(end.year, end.month, end.day) : end.toUtc(),
    allDay: allDay,
    repeat: repeat,
  );

  test(
    'ignores blank and single-character queries without calling service',
    () {
      final queries = <String>[];
      final controller = CalendarSearchController(
        searchEvents: (q) async {
          queries.add(q);
          return const [];
        },
        debounce: Duration.zero,
        clock: () => now,
      );
      addTearDown(controller.dispose);

      controller.setQuery('');
      controller.setQuery('   ');
      controller.setQuery('a');
      controller.setQuery(' a ');

      expect(queries, isEmpty);
      expect(controller.isLoading, isFalse);
      expect(controller.hasSearched, isFalse);
      expect(controller.comingUp, isEmpty);
      expect(controller.earlier, isEmpty);
    },
  );

  test('debounces rapid typing into a single request', () async {
    final queries = <String>[];
    final controller = CalendarSearchController(
      searchEvents: (q) async {
        queries.add(q);
        return const [];
      },
      debounce: const Duration(milliseconds: 50),
      clock: () => now,
    );
    addTearDown(controller.dispose);

    controller.setQuery('bo');
    controller.setQuery('boi');
    controller.setQuery('boil');
    controller.setQuery('boiler');

    expect(queries, isEmpty);
    // A busy machine fires the debounce late, so wait for the search itself.
    for (var i = 0; i < 200 && !controller.hasSearched; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(queries, ['boiler']);
    expect(controller.hasSearched, isTrue);
  });

  test(
    'groups and orders Coming up (soonest first) and Earlier (most recent first)',
    () async {
      final upcomingLate = makeEvent(
        id: 1,
        title: 'Later appointment',
        start: DateTime(2026, 10, 10, 9),
        end: DateTime(2026, 10, 10, 10),
      );
      final upcomingSoon = makeEvent(
        id: 2,
        title: 'Sooner appointment',
        start: DateTime(2026, 9, 30, 14),
        end: DateTime(2026, 9, 30, 15),
      );
      final allDayToday = makeEvent(
        id: 3,
        title: 'Today all day',
        start: DateTime(2026, 9, 29),
        end: DateTime(2026, 9, 30),
        allDay: true,
      );
      final pastOld = makeEvent(
        id: 4,
        title: 'Old service',
        start: DateTime(2025, 11, 1, 10),
        end: DateTime(2025, 11, 1, 11),
      );
      final pastRecent = makeEvent(
        id: 5,
        title: 'Recent service',
        start: DateTime(2026, 9, 20, 10),
        end: DateTime(2026, 9, 20, 11),
      );
      final weeklySeries = makeEvent(
        id: 6,
        title: 'Weekly check',
        start: DateTime(2024, 1, 1, 16),
        end: DateTime(2024, 1, 1, 17),
        repeat: CalendarRepeat.weekly,
        location: 'Clinic',
      );

      final controller = CalendarSearchController(
        searchEvents: (_) async => [
          CalendarSearchResult(event: upcomingLate),
          CalendarSearchResult(event: upcomingSoon),
          CalendarSearchResult(event: allDayToday),
          CalendarSearchResult(event: pastOld),
          CalendarSearchResult(event: pastRecent),
          CalendarSearchResult(
            event: weeklySeries,
            nextOccurrence: DateTime(2026, 10, 5, 16).toUtc(),
            previousOccurrence: DateTime(2026, 9, 28, 16).toUtc(),
          ),
        ],
        debounce: Duration.zero,
        clock: () => now,
      );
      addTearDown(controller.dispose);

      await controller.searchNow('check');

      expect(controller.comingUp.map((e) => e.eventId), [3, 2, 6, 1]);
      expect(controller.earlier.map((e) => e.eventId), [6, 5, 4]);
      expect(
        controller.comingUp.firstWhere((e) => e.eventId == 6).start,
        DateTime(2026, 10, 5, 16),
      );
      expect(
        controller.earlier.firstWhere((e) => e.eventId == 6).start,
        DateTime(2026, 9, 28, 16),
      );
    },
  );

  test('drops out-of-order responses from earlier queries', () async {
    final first = Completer<List<CalendarSearchResult>>();
    final second = Completer<List<CalendarSearchResult>>();
    var call = 0;

    final controller = CalendarSearchController(
      searchEvents: (_) => (++call == 1 ? first : second).future,
      debounce: Duration.zero,
      clock: () => now,
    );
    addTearDown(controller.dispose);

    final f1 = controller.searchNow('first');
    final f2 = controller.searchNow('second');

    second.complete([
      CalendarSearchResult(
        event: makeEvent(
          id: 2,
          title: 'Second match',
          start: DateTime(2026, 10, 2, 9),
          end: DateTime(2026, 10, 2, 10),
        ),
      ),
    ]);
    await f2;

    first.complete([
      CalendarSearchResult(
        event: makeEvent(
          id: 1,
          title: 'Stale match',
          start: DateTime(2026, 10, 1, 9),
          end: DateTime(2026, 10, 1, 10),
        ),
      ),
    ]);
    await f1;

    expect(controller.comingUp.map((e) => e.title), ['Second match']);
  });

  test('captures errors and recovers on retry', () async {
    var shouldFail = true;
    final controller = CalendarSearchController(
      searchEvents: (_) async {
        if (shouldFail) throw Exception('boom');
        return [
          CalendarSearchResult(
            event: makeEvent(
              id: 7,
              title: 'Recovered',
              start: DateTime(2026, 10, 3, 9),
              end: DateTime(2026, 10, 3, 10),
            ),
          ),
        ];
      },
      debounce: Duration.zero,
      clock: () => now,
    );
    addTearDown(controller.dispose);

    await controller.searchNow('rec');
    expect(controller.error, isNotNull);
    expect(controller.comingUp, isEmpty);

    shouldFail = false;
    await controller.retry();
    expect(controller.error, isNull);
    expect(controller.comingUp.map((e) => e.title), ['Recovered']);
  });
}
