import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/models/calendar_event.dart';
import 'package:quark/utils/calendar_recurrence.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Expanding the simple repeat presets into local occurrences (#2491).
CalendarEvent _timed(
  int id,
  DateTime localStart,
  Duration length, {
  CalendarRepeat repeat = CalendarRepeat.none,
  DateTime? until,
}) => CalendarEvent(
  id: id,
  title: 'Event $id',
  start: localStart.toUtc(),
  end: localStart.add(length).toUtc(),
  repeat: repeat,
  repeatUntil: until,
);

CalendarEvent _allDay(
  int id,
  DateTime date, {
  int days = 1,
  CalendarRepeat repeat = CalendarRepeat.none,
  DateTime? until,
}) => CalendarEvent(
  id: id,
  title: 'All day $id',
  start: DateTime.utc(date.year, date.month, date.day),
  end: DateTime.utc(date.year, date.month, date.day + days),
  allDay: true,
  repeat: repeat,
  repeatUntil: until,
);

void main() {
  final september = (DateTime(2026, 8, 30), DateTime(2026, 10, 4));

  test('a one-off event shows once, only when it overlaps', () {
    final event = _timed(1, DateTime(2026, 9, 29, 9), const Duration(hours: 1));
    expect(
      expandOccurrences([event], september.$1, september.$2),
      hasLength(1),
    );
    expect(
      expandOccurrences([event], DateTime(2026, 10, 4), DateTime(2026, 10, 11)),
      isEmpty,
    );
  });

  test('a skipped start is left out (#3215)', () {
    final practice = CalendarEvent(
      id: 4,
      title: 'Practice',
      start: DateTime(2026, 9, 1, 15).toUtc(),
      end: DateTime(2026, 9, 1, 16).toUtc(),
      repeat: CalendarRepeat.weekly,
      excludedStarts: [DateTime(2026, 9, 15, 15).toUtc()],
    );
    final items = expandOccurrences(
      [practice],
      DateTime(2026, 9, 1),
      DateTime(2026, 9, 30),
    );
    expect(items.map((i) => i.start.day), [1, 8, 22, 29]);
  });

  test('weekly lands on the same weekday every week', () {
    // A Monday in August: every Monday of the September grid, and not before
    // its first.
    final trash = _timed(
      2,
      DateTime(2026, 8, 3, 19),
      const Duration(minutes: 15),
      repeat: CalendarRepeat.weekly,
    );
    final items = expandOccurrences([trash], september.$1, september.$2);
    expect(items.map((i) => i.start.day), [31, 7, 14, 21, 28]);
    expect(items.every((i) => i.start.weekday == DateTime.monday), isTrue);
    expect(items.every((i) => i.start.hour == 19), isTrue);
  });

  test('a repeating event keeps its clock time across daylight saving', () {
    // Whatever zone this runs in, 9 AM stays 9 AM for a year of weeks.
    final standup = _timed(
      3,
      DateTime(2026, 1, 5, 9),
      const Duration(minutes: 30),
      repeat: CalendarRepeat.weekly,
    );
    final items = expandOccurrences(
      [standup],
      DateTime(2026, 1, 1),
      DateTime(2027, 1, 1),
    );
    expect(items, hasLength(52));
    expect(
      items.every((i) => i.start.hour == 9 && i.start.minute == 0),
      isTrue,
    );
    expect(
      items.every(
        (i) => i.end.difference(i.start) == const Duration(minutes: 30),
      ),
      isTrue,
    );
  });

  test('daily repeats every date, from the first one on', () {
    final walk = _timed(
      4,
      DateTime(2026, 9, 27, 7),
      const Duration(minutes: 30),
      repeat: CalendarRepeat.daily,
    );
    final items = expandOccurrences([walk], september.$1, september.$2);
    expect(items.first.start, DateTime(2026, 9, 27, 7));
    expect(items, hasLength(7));
  });

  test('monthly skips months without the date', () {
    final bill = _allDay(
      5,
      DateTime(2026, 1, 31),
      repeat: CalendarRepeat.monthly,
    );
    final items = expandOccurrences(
      [bill],
      DateTime(2026, 1, 1),
      DateTime(2026, 8, 1),
    );
    expect(items.map((i) => i.start.month), [1, 3, 5, 7]);
    expect(items.every((i) => i.start.day == 31 && i.allDay), isTrue);
  });

  test('an old series jumps straight to the range', () {
    final daily = _timed(
      6,
      DateTime(2020, 1, 1, 8),
      const Duration(hours: 1),
      repeat: CalendarRepeat.daily,
    );
    final items = expandOccurrences([daily], september.$1, september.$2);
    expect(items, hasLength(35));
    expect(items.first.start, DateTime(2026, 8, 30, 8));
  });

  test('a multi-day occurrence that began before the range still shows', () {
    final weekend = _allDay(
      7,
      DateTime(2026, 8, 29),
      days: 2,
      repeat: CalendarRepeat.weekly,
    );
    final items = expandOccurrences([weekend], september.$1, september.$2);
    expect(items.first.start, DateTime(2026, 8, 29));
    expect(items.first.end, DateTime(2026, 8, 31));
  });

  test('all-day dates stay dates in the local zone', () {
    final rent = _allDay(8, DateTime(2026, 10, 1));
    final item = expandOccurrences([rent], september.$1, september.$2).single;
    expect(item.start, DateTime(2026, 10, 1));
    expect(item.end, DateTime(2026, 10, 2));
    expect(item.key, '8_2026-10-01');
  });

  test('occurrences come back by start', () {
    final items = expandOccurrences(
      [
        _timed(9, DateTime(2026, 9, 29, 16), const Duration(hours: 1)),
        _timed(10, DateTime(2026, 9, 29, 9), const Duration(hours: 1)),
      ],
      september.$1,
      september.$2,
    );
    expect(items.map((i) => i.eventId), [10, 9]);
  });

  test('a series stops after its last date, inclusive (#2524)', () {
    // Daily at 11 PM, so a viewer west of UTC sees the UTC date after.
    final late = _timed(
      1,
      DateTime(2026, 9, 1, 23),
      const Duration(minutes: 30),
      repeat: CalendarRepeat.daily,
      until: DateTime.utc(2026, 9, 10),
    );
    final items = expandOccurrences([late], september.$1, september.$2);
    expect(items.map((i) => i.start.day), [for (var d = 1; d <= 10; d++) d]);
    expect(items.last.repeatUntil, DateTime(2026, 9, 10));

    final weekly = _allDay(
      2,
      DateTime(2026, 9, 1),
      repeat: CalendarRepeat.weekly,
      until: DateTime.utc(2026, 9, 22),
    );
    expect(
      expandOccurrences(
        [weekly],
        september.$1,
        september.$2,
      ).map((i) => i.start.day),
      [1, 8, 15, 22],
    );
    final monthly = _timed(
      3,
      DateTime(2026, 1, 15, 9),
      const Duration(hours: 1),
      repeat: CalendarRepeat.monthly,
      until: DateTime.utc(2026, 9, 14),
    );
    expect(expandOccurrences([monthly], september.$1, september.$2), isEmpty);
    // With no end it carries on.
    final forever = _timed(
      4,
      DateTime(2026, 1, 15, 9),
      const Duration(hours: 1),
      repeat: CalendarRepeat.monthly,
    );
    expect(
      expandOccurrences([forever], september.$1, september.$2).single.start,
      DateTime(2026, 9, 15, 9),
    );
  });

  test('an unknown repeat still shows on its first date alone (#4815)', () {
    final unknown = _timed(
      99,
      DateTime(2026, 9, 10, 9),
      const Duration(hours: 1),
      repeat: CalendarRepeat.unknown,
    );
    final items = expandOccurrences([unknown], september.$1, september.$2);
    expect(items, hasLength(1));
    expect(items.single.start, DateTime(2026, 9, 10, 9));
    expect(items.single.repeat, CalendarRepeat.unknown);
  });

  test('birthdays and anniversaries format age and handle Feb 29 (#4820)', () {
    final events = [
      CalendarEvent(
        id: 1,
        title: "Ada's birthday",
        start: DateTime.utc(2018, 2, 28),
        end: DateTime.utc(2018, 3, 1),
        allDay: true,
        repeat: CalendarRepeat.yearly,
        kind: CalendarEventKind.birthday,
      ),
      CalendarEvent(
        id: 2,
        title: "Robin's birthday",
        start: DateTime.utc(CalendarEventKind.noYear, 2, 29),
        end: DateTime.utc(CalendarEventKind.noYear, 3, 1),
        allDay: true,
        repeat: CalendarRepeat.yearly,
        kind: CalendarEventKind.birthday,
      ),
      CalendarEvent(
        id: 3,
        title: "Leap's birthday",
        start: DateTime.utc(2020, 2, 29),
        end: DateTime.utc(2020, 3, 1),
        allDay: true,
        repeat: CalendarRepeat.yearly,
        kind: CalendarEventKind.birthday,
      ),
      CalendarEvent(
        id: 4,
        title: "Sam and Lee's anniversary",
        start: DateTime.utc(1986, 2, 28),
        end: DateTime.utc(1986, 3, 1),
        allDay: true,
        repeat: CalendarRepeat.yearly,
        kind: CalendarEventKind.anniversary,
      ),
      CalendarEvent(
        id: 5,
        title: "Jo and Pat's anniversary",
        start: DateTime.utc(2025, 2, 28),
        end: DateTime.utc(2025, 3, 1),
        allDay: true,
        repeat: CalendarRepeat.yearly,
        kind: CalendarEventKind.anniversary,
      ),
      // Imported/ordinary yearly all-day event stays plain title.
      CalendarEvent(
        id: 6,
        title: "Ada's birthday",
        start: DateTime.utc(2018, 2, 28),
        end: DateTime.utc(2018, 3, 1),
        allDay: true,
        repeat: CalendarRepeat.yearly,
        kind: CalendarEventKind.event,
      ),
    ];

    final feb2026 = expandOccurrences(
      events,
      DateTime(2026, 2, 28),
      DateTime(2026, 3, 1),
    );
    expect(feb2026.map((i) => i.title), [
      'Ada turns 8',
      "Robin's birthday",
      'Leap turns 6',
      'Sam and Lee, 40 years',
      'Jo and Pat, 1 year',
      "Ada's birthday",
    ]);
    expect(feb2026.every((i) => i.start == DateTime(2026, 2, 28)), isTrue);

    // Leap year 2028 puts Feb 29 birthdays on Feb 29.
    final leap2028 = expandOccurrences(
      [events[1], events[2]],
      DateTime(2028, 2, 28),
      DateTime(2028, 3, 1),
    );
    expect(leap2028.map((i) => (i.title, i.start)), [
      ("Robin's birthday", DateTime(2028, 2, 29)),
      ('Leap turns 8', DateTime(2028, 2, 29)),
    ]);
  });

  group('shared recurrence cases', () {
    final raw = File(
      'internal/calendar/testdata/recurrence_cases.json',
    ).readAsStringSync();
    final fixture = json.decode(raw) as Map<String, dynamic>;
    final cases = (fixture['cases'] as List<dynamic>)
        .cast<Map<String, dynamic>>();
    const validSuites = {'go', 'dart', 'frame'};
    final seenNames = <String>{};
    var dartCaseCount = 0;

    for (final c in cases) {
      final name = c['name'] as String;
      final suites = (c['suites'] as List<dynamic>).cast<String>();

      if (name.isEmpty || !seenNames.add(name)) {
        fail('duplicate or empty case name "$name"');
      }
      for (final suite in suites) {
        if (!validSuites.contains(suite)) {
          fail('case "$name" names unknown suite "$suite"');
        }
      }
      if (!suites.contains('dart')) continue;
      dartCaseCount++;

      test(name, () {
        final rawEvent = c['event'] as Map<String, dynamic>;
        final timeZone = rawEvent['timeZone'] as String? ?? '';
        expect(
          timeZone == '' || timeZone == 'UTC',
          isTrue,
          reason:
              'Dart expands in the host process zone and cannot pin "$timeZone"',
        );
        final allDay = rawEvent['allDay'] as bool;
        final rawUntil = rawEvent['repeatUntil'] as String?;
        final rawExcluded =
            (rawEvent['excludedStarts'] as List<dynamic>? ?? const [])
                .cast<String>();
        final rawWeekdays =
            (rawEvent['repeatWeekdays'] as List<dynamic>? ?? const [])
                .cast<String>();
        final event = CalendarEvent(
          id: 1,
          title: name,
          start: allDay
              ? DateTime.parse(rawEvent['start'] as String).toUtc()
              : _wallLocal(rawEvent['start'] as String).toUtc(),
          end: allDay
              ? DateTime.parse(rawEvent['end'] as String).toUtc()
              : _wallLocal(rawEvent['end'] as String).toUtc(),
          allDay: allDay,
          timeZone: timeZone,
          repeat: CalendarEvent.repeatFromWire(rawEvent['repeat'] as String?),
          repeatInterval: rawEvent['repeatInterval'] as int? ?? 1,
          repeatWeekdays: [
            for (final wd in rawWeekdays) CalendarEvent.weekdayFromWire(wd)!,
          ],
          repeatMonthlyBy:
              CalendarEvent.monthlyByFromWire(
                rawEvent['repeatMonthlyBy'] as String?,
              ) ??
              CalendarMonthlyBy.date,
          repeatUntil: rawUntil == null
              ? null
              : DateTime.parse(rawUntil).toUtc(),
          excludedStarts: [
            for (final s in rawExcluded)
              allDay ? DateTime.parse(s).toUtc() : _wallLocal(s).toUtc(),
          ],
        );
        final range = c['range'] as Map<String, dynamic>;
        final items = expandOccurrences(
          [event],
          _wallLocal(range['from'] as String),
          _wallLocal(range['to'] as String),
        );
        final got = [for (final item in items) _formatWallUtc(item.start)];
        final want = (c['expectedStarts'] as List<dynamic>).cast<String>();
        expect(got, want);
      });
    }

    test('fixture defines cases for dart', () {
      expect(dartCaseCount, greaterThan(0));
    });
  });
}

/// Reads a UTC ISO-8601 wall-clock timestamp as the same date and time in the
/// host process's local zone so zone-neutral fixture cases do not depend on TZ.
DateTime _wallLocal(String iso) {
  final utc = DateTime.parse(iso).toUtc();
  return DateTime(
    utc.year,
    utc.month,
    utc.day,
    utc.hour,
    utc.minute,
    utc.second,
  );
}

/// Formats a local wall-clock [DateTime] back to RFC 3339 UTC.
String _formatWallUtc(DateTime local) {
  final utc = DateTime.utc(
    local.year,
    local.month,
    local.day,
    local.hour,
    local.minute,
    local.second,
  );
  return utc.toIso8601String().replaceFirst('.000Z', 'Z');
}
