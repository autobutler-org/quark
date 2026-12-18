import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/widgets.dart' show Locale;
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/calendar_controller.dart';
import 'package:quark/controllers/followed_calendars_controller.dart';
import 'package:quark/models/calendar_event.dart';
import 'package:quark/models/calendar_person.dart';
import 'package:quark/models/calendar_move.dart';
import 'package:quark/models/calendar_view.dart';
import 'package:quark/models/followed_calendar.dart';
import 'package:quark/models/ical_import_result.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/fake_followed_calendars.dart';
import '../support/fake_new_event_reminders.dart';

/// The Calendar page's state: spans, loads, upcoming days, due reminders, and
/// the #320 regression.
final _now = DateTime(2026, 9, 29, 15, 40);

CalendarEvent _event(
  int id,
  DateTime localStart,
  Duration length, {
  CalendarRepeat repeat = CalendarRepeat.none,
  int? reminder,
  String owner = '',
  bool mine = false,
  List<String> people = const [],
  bool household = false,
  bool? forMe,
}) => CalendarEvent(
  id: id,
  title: 'Event $id',
  start: localStart.toUtc(),
  end: localStart.add(length).toUtc(),
  repeat: repeat,
  reminderMinutes: reminder,
  owner: owner,
  mine: mine,
  people: people,
  household: household,
  forMe: forMe ?? mine,
);

class _Server {
  _Server(this.events);

  List<CalendarEvent> events;
  final ranges = <(DateTime, DateTime)>[];
  final saved = <(CalendarEventDraft, int?)>[];
  final excluded = <List<DateTime>>[];
  final deleted = <int>[];
  Object? failWith;

  Future<List<CalendarEvent>> list(DateTime from, DateTime to) async {
    ranges.add((from, to));
    if (failWith != null) throw failWith!;
    return [
      for (final e in events)
        if (e.repeat != CalendarRepeat.none ||
            (e.localEnd.isAfter(from) && e.localStart.isBefore(to)))
          e,
    ];
  }

  Future<CalendarEvent> save(
    CalendarEventDraft draft, {
    int? id,
    List<DateTime> excludedStarts = const [],
  }) async {
    saved.add((draft, id));
    excluded.add(excludedStarts);
    return _event(99, draft.start, draft.end.difference(draft.start));
  }

  Future<void> delete(int id) async => deleted.add(id);

  CalendarController controller({
    List<CalendarPerson> household = const [],
    Map<String, dynamic> settings = const {},
  }) => CalendarController(
    listEvents: list,
    saveEvent: save,
    deleteEvent: delete,
    listPeople: () async => household,
    canListPeople: () => household.isNotEmpty,
    currentUsername: () => 'maya',
    clock: () => _now,
    newEventReminders: fakeNewEventReminders(settings),
    followed: noFollowedCalendars(),
  );
}

void main() {
  final vet = _event(
    14,
    DateTime(2026, 9, 29, 16),
    const Duration(minutes: 45),
    reminder: 30,
  );
  final soccer = _event(
    7,
    DateTime(2026, 9, 3, 17, 30),
    const Duration(minutes: 90),
    repeat: CalendarRepeat.weekly,
  );

  test('opens on the week holding today', () {
    final c = _Server([]).controller();
    expect(c.view, CalendarView.week);
    expect(c.days.first, DateTime(2026, 9, 27));
    expect(c.days.last, DateTime(2026, 10, 3));
    expect(c.isInitialLoad, isTrue);
  });

  test('loads the view span and the next seven days', () async {
    final server = _Server([vet, soccer]);
    final c = server.controller();
    await c.show(CalendarView.month, DateTime(2026, 9, 17));
    await c.refresh();

    expect(
      server.ranges,
      contains((DateTime(2026, 8, 30), DateTime(2026, 10, 4))),
    );
    expect(
      server.ranges,
      contains((DateTime(2026, 9, 29), DateTime(2026, 10, 6))),
    );
    expect(c.isInitialLoad, isFalse);
    expect(c.error, isNull);
  });

  // #4845: the phone's own alerts follow every load and refresh.
  test('a refresh brings the phone alerts in step', () async {
    var syncs = 0;
    final c = CalendarController(
      listEvents: _Server([vet]).list,
      canListPeople: () => false,
      clock: () => _now,
      followed: noFollowedCalendars(),
      syncAlerts: () async => syncs++,
    );
    await c.refresh();
    expect(syncs, 1);
  });

  test('the weekly preset shows on the right days of the month', () async {
    final c = _Server([soccer]).controller();
    await c.show(CalendarView.month, DateTime(2026, 9));
    expect(c.occurrences.map((o) => CalendarDates.key(o.start)), [
      '2026-09-03',
      '2026-09-10',
      '2026-09-17',
      '2026-09-24',
      '2026-10-01',
    ]);
  });

  test('moving within the same span does not load again', () async {
    final server = _Server([]);
    final c = server.controller();
    await c.show(CalendarView.week, DateTime(2026, 9, 28));
    final loads = server.ranges.length;
    await c.show(CalendarView.week, DateTime(2026, 10, 1));
    expect(server.ranges, hasLength(loads));
    await c.show(CalendarView.week, DateTime(2026, 10, 5));
    expect(server.ranges, hasLength(loads + 1));
  });

  test('steps by the view: a day, a week, a month on the same date', () async {
    final c = _Server([]).controller();
    await c.show(CalendarView.day, DateTime(2026, 9, 29));
    expect(c.nextAnchor, DateTime(2026, 9, 30));
    await c.show(CalendarView.week, DateTime(2026, 9, 29));
    expect(c.previousAnchor, DateTime(2026, 9, 22));
    // #4862: the selected date keeps its day, or the month's last.
    await c.show(CalendarView.month, DateTime(2026, 1, 31));
    expect(c.nextAnchor, DateTime(2026, 2, 28));
    expect(c.previousAnchor, DateTime(2025, 12, 31));
    await c.show(CalendarView.month, DateTime(2026, 3, 15));
    expect(c.nextAnchor, DateTime(2026, 4, 15));
  });

  // #4231: List is a week, stepped a week at a time, grouped by date.
  test('List spans the week and groups its events by date', () async {
    final c = _Server([vet, soccer]).controller();
    await c.show(CalendarView.list, DateTime(2026, 9, 29));
    expect(c.days.first, DateTime(2026, 9, 27));
    expect(c.days.last, DateTime(2026, 10, 3));
    expect(c.nextAnchor, DateTime(2026, 10, 6));

    final agenda = c.agenda;
    expect([for (final d in agenda) d.day], c.days);
    String titles(DateTime day) => [
      for (final item in agenda.firstWhere((d) => d.day == day).events)
        item.title,
    ].join(',');
    expect(titles(DateTime(2026, 9, 29)), 'Event 14');
    expect(titles(DateTime(2026, 10, 1)), 'Event 7');
    expect(titles(DateTime(2026, 9, 30)), '');
  });

  test(
    'saving an event in another month keeps that month on screen (#320)',
    () async {
      final server = _Server([]);
      final c = server.controller();
      await c.show(CalendarView.month, DateTime(2026, 11, 12));

      await c.save(
        CalendarEventDraft.at(
          DateTime(2026, 11, 20, 10),
        ).copyWith(title: 'Dentist'),
      );

      expect(server.saved.single.$2, isNull);
      expect(c.view, CalendarView.month);
      expect(c.anchor, DateTime(2026, 11, 12));
      // The reload after the save asked for November again, not today's month.
      expect(
        server.ranges.where(
          (r) => r == (DateTime(2026, 11, 1), DateTime(2026, 12, 6)),
        ),
        hasLength(2),
      );
      expect(c.days.first, DateTime(2026, 11, 1));
    },
  );

  test('deleting reloads without moving', () async {
    final server = _Server([vet]);
    final c = server.controller();
    await c.show(CalendarView.day, DateTime(2026, 10, 7));
    await c.delete(14);
    expect(server.deleted, [14]);
    expect(c.anchor, DateTime(2026, 10, 7));
  });

  test('importing an .ics file reloads and returns the counts', () async {
    const answer = ICalImportResult(imported: 2, updated: 1, unchanged: 4);
    final server = _Server([vet]);
    final sent = <Uint8List>[];
    final c = CalendarController(
      listEvents: server.list,
      importICalFile: (bytes) async {
        sent.add(bytes);
        return answer;
      },
      canListPeople: () => false,
      clock: () => _now,
      newEventReminders: fakeNewEventReminders(),
      followed: noFollowedCalendars(),
    );
    await c.refresh();
    final loads = server.ranges.length;
    final bytes = Uint8List.fromList([1, 2, 3]);
    expect(await c.importICal(bytes), same(answer));
    expect(sent, [bytes]);
    expect(server.ranges.length, greaterThan(loads));
  });

  test('downloadICal hands back the file (#1151)', () async {
    final bytes = Uint8List.fromList([66, 69, 71]);
    final c = CalendarController(
      listEvents: _Server([]).list,
      downloadICalFile: () async => bytes,
      canListPeople: () => false,
      clock: () => _now,
      newEventReminders: fakeNewEventReminders(),
      followed: noFollowedCalendars(),
    );
    expect(await c.downloadICal(), bytes);
  });

  // #4860: Upcoming is the next events, however far ahead, not a week.
  group('Upcoming', () {
    List<CalendarEventItem> items(CalendarController c) => [
      for (final day in c.upcoming) ...day.events,
    ];

    test('lists what is next, dropping what is over and empty dates', () async {
      final lunch = _event(
        13,
        DateTime(2026, 9, 29, 12, 30),
        const Duration(hours: 1),
      );
      final c = _Server([vet, lunch, soccer]).controller();
      await c.show(CalendarView.upcoming, _now);

      final days = c.upcoming;
      expect(days.first.day, DateTime(2026, 9, 29));
      expect(days.first.events.map((e) => e.eventId), [14]);
      expect(days[1].day, DateTime(2026, 10, 1));
      expect(days[1].events.map((e) => e.eventId), [7]);
      expect(days.every((d) => d.events.isNotEmpty), isTrue);
    });

    test('shows 20 occurrences, and Show more 20 more', () async {
      final server = _Server([vet, soccer]);
      final c = server.controller();
      await c.show(CalendarView.upcoming, _now);

      expect(items(c), hasLength(CalendarController.upcomingPageSize));
      expect(items(c).first.eventId, 14);
      expect(items(c).skip(1).every((i) => i.eventId == 7), isTrue);
      expect(c.hasMoreUpcoming, isTrue);
      // It stopped once it had a page and one over, not at the year's end.
      expect(server.ranges.last.$2.isBefore(DateTime(2027, 9, 29)), isTrue);

      await c.showMoreUpcoming();
      expect(items(c), hasLength(2 * CalendarController.upcomingPageSize));
      expect(c.isLoadingMoreUpcoming, isFalse);
      expect(c.hasMoreUpcoming, isTrue);
    });

    test('a daily series shows only its next occurrence', () async {
      final walk = _event(
        20,
        DateTime(2026, 9, 1, 7),
        const Duration(minutes: 30),
        repeat: CalendarRepeat.daily,
      );
      final c = _Server([walk, vet]).controller();
      await c.show(CalendarView.upcoming, _now);

      final walks = items(c).where((i) => i.eventId == 20).toList();
      expect(walks, hasLength(1));
      // Today's walk is over, so the next one is tomorrow's.
      expect(walks.single.start, DateTime(2026, 9, 30, 7));
      expect(c.hasMoreUpcoming, isFalse);
    });

    test('an empty year is looked through in chunks under 400 days', () async {
      final server = _Server([]);
      final c = server.controller();
      await c.show(CalendarView.upcoming, _now);

      expect(c.upcoming, isEmpty);
      expect(c.hasMoreUpcoming, isFalse);
      expect(c.isInitialLoad, isFalse);
      final upcoming = server.ranges.where(
        (r) => r.$1 != r.$2 && !r.$1.isBefore(DateTime(2026, 9, 29)),
      );
      expect(upcoming.first.$1, DateTime(2026, 9, 29));
      expect(upcoming.last.$2, DateTime(2027, 9, 29));
      for (final (from, to) in upcoming) {
        expect(to.difference(from).inDays, lessThanOrEqualTo(400));
      }
      expect(upcoming.length, lessThanOrEqualTo(5));
    });

    test('an event far ahead is found', () async {
      final party = _event(
        30,
        DateTime(2027, 3, 14, 18),
        const Duration(hours: 3),
      );
      final c = _Server([party]).controller();
      await c.show(CalendarView.upcoming, _now);
      expect(c.upcoming.single.day, DateTime(2027, 3, 14));
      expect(items(c).single.eventId, 30);
    });

    test(
      'the reminder bar looks a week ahead whatever Upcoming loaded',
      () async {
        final server = _Server([vet]);
        final c = server.controller();
        await c.refresh();
        expect(
          server.ranges,
          contains((DateTime(2026, 9, 29), DateTime(2026, 10, 6))),
        );
        expect(c.upcoming, isEmpty);
        expect(c.dueReminder?.eventId, 14);
      },
    );
  });

  // #4860: an empty List week points at the next event.
  group('next after an empty List week', () {
    final dentist = _event(
      40,
      DateTime(2026, 11, 10, 9),
      const Duration(hours: 1),
    );

    test('names the first event after the week', () async {
      final c = _Server([dentist]).controller();
      await c.show(CalendarView.list, DateTime(2026, 10, 5));
      await pumpEventQueue();
      expect(c.nextAfterWeek?.eventId, 40);
      expect(c.nextAfterWeek?.start, DateTime(2026, 11, 10, 9));
    });

    test('is null for a week with events, or nothing later', () async {
      final c = _Server([dentist]).controller();
      await c.show(CalendarView.list, DateTime(2026, 11, 10));
      await pumpEventQueue();
      expect(c.nextAfterWeek, isNull);

      await c.show(CalendarView.list, DateTime(2026, 11, 20));
      await pumpEventQueue();
      expect(c.nextAfterWeek, isNull);
    });
  });

  test('a due reminder shows until dismissed', () async {
    final c = _Server([vet]).controller();
    await c.refresh();
    final due = c.dueReminder;
    expect(due?.eventId, 14);
    c.dismissReminder(due!);
    expect(c.dueReminder, isNull);
  });

  // #4857: the bar shows the reminders of the events that are for the
  // account, not one it added for someone else, until it asks for everyone's.
  test('a due reminder is for the people its event is for', () async {
    final forSam = _event(
      14,
      DateTime(2026, 9, 29, 16),
      const Duration(minutes: 45),
      reminder: 30,
      owner: 'maya',
      mine: true,
      people: ['sam'],
      forMe: false,
    );
    final c = _Server([forSam]).controller();
    await c.refresh();
    expect(c.dueReminder, isNull);

    final everyone = _Server([
      forSam,
    ]).controller(settings: {'calendarRemindEveryone': true});
    await everyone.refresh();
    expect(everyone.dueReminder?.eventId, 14);
  });

  test('a failed load keeps the error for the page to word', () async {
    final server = _Server([])..failWith = ApiException(500, 'load');
    final c = server.controller();
    await c.show(CalendarView.week, DateTime(2026, 9, 29));
    expect(c.error, isA<ApiException>());
    expect(c.isLoading, isFalse);
  });

  // #2540: a failed refresh after a load keeps what was on show, so the page
  // can show it under the error, and a retry that works clears the error.
  test('a later failed load keeps the events, and a retry clears it', () async {
    final server = _Server([vet]);
    final c = server.controller();
    await c.refresh();
    expect(c.occurrences.map((e) => e.eventId), [14]);

    server.failWith = ApiException(500, 'load');
    await c.refresh();
    expect(c.error, isA<ApiException>());
    expect(c.isInitialLoad, isFalse);
    expect(c.occurrences.map((e) => e.eventId), [14]);
    expect(c.dueReminder?.eventId, 14);

    server.failWith = null;
    await c.refresh();
    expect(c.error, isNull);
    expect(c.occurrences.map((e) => e.eventId), [14]);
  });

  test('another client changing the calendar reloads it', () async {
    final server = _Server([]);
    final c = server.controller();
    await c.refresh();
    final loads = server.ranges.length;
    c.onServerEvent('upload');
    c.onServerEvent('calendar_changed');
    await Future<void>.delayed(Duration.zero);
    expect(server.ranges.length, loads + 2);
  });

  test('finds an event by id in either range', () async {
    final c = _Server([vet]).controller();
    await c.refresh();
    expect(c.eventById(14)?.title, 'Event 14');
    expect(c.eventById(1), isNull);
  });

  group('reschedule (#2526)', () {
    late _Server server;
    // One per save the controller has started; completing it lets the save
    // through, and failing it fails the save.
    late List<Completer<void>> gates;

    CalendarController held() => CalendarController(
      listEvents: server.list,
      saveEvent: (draft, {id, excludedStarts = const []}) async {
        final gate = Completer<void>();
        gates.add(gate);
        server.saved.add((draft, id));
        server.excluded.add(excludedStarts);
        await gate.future;
        final saved = server.events
            .firstWhere((e) => e.id == id)
            .movedTo(draft.start, draft.end);
        server.events = [for (final e in server.events) e.id == id ? saved : e];
        return saved;
      },
      deleteEvent: server.delete,
      canListPeople: () => false,
      clock: () => _now,
      newEventReminders: fakeNewEventReminders(),
      followed: noFollowedCalendars(),
    );

    CalendarEventItem shown(CalendarController calendar, int id) =>
        calendar.occurrences.singleWhere((o) => o.eventId == id);

    setUp(() {
      server = _Server([vet, soccer]);
      gates = [];
    });

    test("shows the move at once and saves it under the event's id", () async {
      final calendar = held();
      await calendar.refresh();
      final start = DateTime(2026, 9, 30, 9);
      final end = DateTime(2026, 9, 30, 9, 45);

      final moving = calendar.reschedule(shown(calendar, 14), start, end);
      expect(shown(calendar, 14).start, start);
      expect(shown(calendar, 14).end, end);

      await pumpEventQueue();
      final (draft, id) = server.saved.single;
      expect(id, 14);
      expect(draft.start, start);
      expect(draft.end, end);
      expect(draft.title, 'Event 14');
      expect(draft.reminderMinutes, 30);

      gates.single.complete();
      await moving;
      expect(shown(calendar, 14).start, start);
      expect(calendar.anchor, DateTime(2026, 9, 29));
    });

    test('moves a repeating event as a whole series', () async {
      final calendar = held();
      await calendar.refresh();
      // This week's practice, the fifth of the series.
      final practice = shown(calendar, 7);
      expect(practice.start, DateTime(2026, 10, 1, 17, 30));

      final moving = calendar.reschedule(
        practice,
        DateTime(2026, 10, 2, 18),
        DateTime(2026, 10, 2, 19),
      );
      expect(shown(calendar, 7).start, DateTime(2026, 10, 2, 18));
      await pumpEventQueue();
      gates.single.complete();
      await moving;

      // The series' first date moved a day and half an hour too, and it is
      // half an hour shorter.
      final (draft, id) = server.saved.single;
      expect(id, 7);
      expect(draft.start, DateTime(2026, 9, 4, 18));
      expect(draft.end, DateTime(2026, 9, 4, 19));
      expect(draft.repeat, CalendarRepeat.weekly);
      expect(shown(calendar, 7).end, DateTime(2026, 10, 2, 19));
    });

    test('a failed save rethrows and puts the event back', () async {
      final calendar = held();
      await calendar.refresh();
      final failure = const ApiException(500, 'save calendar event');

      final moving = calendar.reschedule(
        shown(calendar, 14),
        DateTime(2026, 9, 29, 10),
        DateTime(2026, 9, 29, 10, 45),
      );
      expect(shown(calendar, 14).start, DateTime(2026, 9, 29, 10));
      await pumpEventQueue();
      gates.single.completeError(failure);

      await expectLater(moving, throwsA(failure));
      expect(shown(calendar, 14).start, DateTime(2026, 9, 29, 16));
    });

    test('two quick moves of one event compound and save in order', () async {
      final calendar = held();
      await calendar.refresh();
      DateTime at(int minute) => DateTime(2026, 9, 29, 16, minute);

      final first = calendar.reschedule(shown(calendar, 14), at(15), at(60));
      // The second press sees the event where the first put it.
      expect(shown(calendar, 14).start, at(15));
      final second = calendar.reschedule(shown(calendar, 14), at(30), at(75));
      expect(shown(calendar, 14).start, at(30));

      // The second save waits for the first.
      await pumpEventQueue();
      expect([for (final (draft, _) in server.saved) draft.start], [at(15)]);
      gates[0].complete();
      await first;
      expect(shown(calendar, 14).start, at(30));

      await pumpEventQueue();
      expect(
        [for (final (draft, _) in server.saved) draft.start],
        [at(15), at(30)],
      );
      gates[1].complete();
      await second;
      expect(shown(calendar, 14).start, at(30));
      expect(shown(calendar, 14).end, at(75));
    });

    test('an event that is gone moves nothing', () async {
      final calendar = held();
      await calendar.refresh();
      final gone = CalendarEventItem(
        eventId: 404,
        title: 'Gone',
        start: _now,
        end: _now.add(const Duration(hours: 1)),
      );
      await calendar.reschedule(gone, _now, _now);
      expect(server.saved, isEmpty);
    });
  });

  group('move one occurrence (#3215)', () {
    late _Server server;
    late List<Completer<CalendarMoveResult>> gates;
    final moves = <CalendarMoveScope>[];

    CalendarController opened() => CalendarController(
      listEvents: server.list,
      saveEvent: server.save,
      deleteEvent: server.delete,
      moveEvent:
          ({
            required id,
            required scope,
            required occurrenceStart,
            required start,
            required end,
          }) async {
            moves.add(scope);
            final gate = Completer<CalendarMoveResult>();
            gates.add(gate);
            return gate.future;
          },
      canListPeople: () => false,
      clock: () => _now,
      newEventReminders: fakeNewEventReminders(),
      followed: noFollowedCalendars(),
    );

    setUp(() {
      server = _Server([soccer]);
      gates = [];
      moves.clear();
    });

    test('moving one occurrence hides it and shows a one-off', () async {
      final calendar = opened();
      await calendar.refresh();
      final practice = calendar.occurrences.singleWhere((o) => o.eventId == 7);
      expect(practice.start, DateTime(2026, 10, 1, 17, 30));
      final dropped = DateTime(2026, 10, 2, 18);
      final moving = calendar.move(
        practice,
        dropped,
        DateTime(2026, 10, 2, 19),
        CalendarMoveScope.one,
      );
      expect(calendar.occurrences.where((o) => o.eventId == 7), isEmpty);
      expect(calendar.occurrences.map((o) => o.start), contains(dropped));

      await pumpEventQueue();
      expect(moves, [CalendarMoveScope.one]);
      gates.single.complete(
        CalendarMoveResult(
          series: soccer,
          created: _event(50, dropped, const Duration(hours: 1)),
        ),
      );
      await moving;

      await calendar.undo();
      expect(server.deleted, [50]);
      expect(server.saved.single.$2, 7);
      expect(server.saved.single.$1.start, DateTime(2026, 9, 3, 17, 30));
    });

    test('this and following ends the series the day before', () async {
      final calendar = opened();
      await calendar.refresh();
      final practice = calendar.occurrences.singleWhere((o) => o.eventId == 7);
      final moving = calendar.move(
        practice,
        DateTime(2026, 10, 2, 18),
        DateTime(2026, 10, 2, 19, 30),
        CalendarMoveScope.following,
      );
      expect(calendar.occurrences.where((o) => o.eventId == 7), isEmpty);
      final created = calendar.occurrences.single;
      expect(created.start, DateTime(2026, 10, 2, 18));
      expect(created.repeat, CalendarRepeat.weekly);

      await pumpEventQueue();
      gates.single.complete(CalendarMoveResult(series: soccer));
      await moving;
    });

    test(
      'the first occurrence and the ones after it move the series',
      () async {
        final calendar = opened();
        await calendar.show(CalendarView.month, DateTime(2026, 9, 3));
        final first = calendar.occurrences.firstWhere(
          (o) => o.start == DateTime(2026, 9, 3, 17, 30),
        );
        final moving = calendar.move(
          first,
          DateTime(2026, 9, 4, 18),
          DateTime(2026, 9, 4, 19, 30),
          CalendarMoveScope.following,
        );
        expect(
          calendar.occurrences.where((o) => o.eventId == 7).first.start,
          DateTime(2026, 9, 4, 18),
        );
        expect(calendar.occurrences.where((o) => o.eventId < 0), isEmpty);
        await pumpEventQueue();
        expect(moves, [CalendarMoveScope.following]);
        gates.single.complete(CalendarMoveResult(series: soccer));
        await moving;
      },
    );

    test('a failed move puts the occurrence back', () async {
      final calendar = opened();
      await calendar.refresh();
      final practice = calendar.occurrences.single;
      final failure = const ApiException(500, 'move calendar event');
      final moving = calendar.move(
        practice,
        DateTime(2026, 10, 2, 18),
        DateTime(2026, 10, 2, 19),
        CalendarMoveScope.one,
      );
      expect(calendar.occurrences.where((o) => o.eventId == 7), isEmpty);
      await pumpEventQueue();
      gates.single.completeError(failure);
      await expectLater(moving, throwsA(failure));
      expect(calendar.occurrences.where((o) => o.eventId == 7), isNotEmpty);
    });

    test('saving a series keeps the starts it skips', () async {
      final skipped = DateTime(2026, 10, 8, 17, 30).toUtc();
      final practice = CalendarEvent(
        id: 7,
        title: 'Event 7',
        start: DateTime(2026, 9, 3, 17, 30).toUtc(),
        end: DateTime(2026, 9, 3, 19).toUtc(),
        repeat: CalendarRepeat.weekly,
        excludedStarts: [skipped],
      );
      server = _Server([practice]);
      final calendar = server.controller();
      await calendar.refresh();
      await calendar.save(practice.toDraft(), id: 7);
      expect(server.excluded.single, [skipped]);

      await calendar.save(
        practice.toDraft().copyWith(repeat: CalendarRepeat.none),
        id: 7,
      );
      expect(server.excluded.last, isEmpty);
    });
  });

  group('person filter (#2544, #4835)', () {
    const household = [
      CalendarPerson(id: 1, username: 'maya', colorIndex: 2),
      CalendarPerson(id: 2, username: 'sam', colorIndex: 4),
    ];
    // Maya added it and it names nobody, so it is hers.
    final mayaVet = _event(
      14,
      DateTime(2026, 9, 29, 16),
      const Duration(minutes: 45),
      reminder: 30,
      owner: 'maya',
      mine: true,
    );
    // Sam added it and it names nobody, so it is Sam's.
    final samLunch = _event(
      15,
      DateTime(2026, 9, 29, 17),
      const Duration(hours: 1),
      reminder: 60,
      owner: 'sam',
    );
    final unowned = _event(
      16,
      DateTime(2026, 9, 30, 9),
      const Duration(hours: 1),
    );
    // Maya added Sam's practice: it is Sam's, not hers.
    final samPractice = _event(
      17,
      DateTime(2026, 9, 30, 15),
      const Duration(hours: 1),
      owner: 'maya',
      mine: true,
      people: ['sam'],
      forMe: false,
    );
    // Sam added dinner for everyone: it is both of theirs.
    final dinner = _event(
      18,
      DateTime(2026, 10, 1, 18),
      const Duration(hours: 1),
      owner: 'sam',
      household: true,
      forMe: true,
    );
    final events = [mayaVet, samLunch, unowned, samPractice, dinner];

    Set<int> shown(CalendarController c) => {
      for (final o in c.occurrences) o.eventId,
    };
    Set<int> upcoming(CalendarController c) => {
      for (final day in c.upcoming)
        for (final o in day.events) o.eventId,
    };

    test('everyone is the default', () async {
      final c = _Server(events).controller();
      await c.show(CalendarView.week, DateTime(2026, 9, 29));
      await c.refresh();
      expect(shown(c), {14, 15, 16, 17, 18});
      expect(c.mineOnly, isFalse);
      expect(c.person, isNull);
    });

    test('My events is what is for me, not what I typed', () async {
      final c = _Server(events).controller();
      await c.show(CalendarView.week, DateTime(2026, 9, 29), mineOnly: true);
      await c.refresh();
      expect(shown(c), {14, 18});
      await c.show(CalendarView.upcoming, _now, mineOnly: true);
      expect(upcoming(c), {14, 18});
      expect(c.dueReminder?.eventId, 14);
    });

    test('one person shows what is for them, and their reminders', () async {
      final c = _Server(events).controller();
      await c.show(CalendarView.week, DateTime(2026, 9, 29), person: 'sam');
      await c.refresh();
      expect(shown(c), {15, 17, 18});
      await c.show(CalendarView.upcoming, _now, person: 'sam');
      expect(upcoming(c), {15, 17, 18});
      // Maya's reminder is due, but Sam's calendar is on show.
      expect(c.dueReminder, isNull);
    });

    test('changing only the filter loads nothing', () async {
      final server = _Server(events);
      final c = server.controller();
      await c.show(CalendarView.week, DateTime(2026, 9, 29));
      final loads = server.ranges.length;
      await c.show(CalendarView.week, DateTime(2026, 9, 29), mineOnly: true);
      expect(server.ranges.length, loads);
      expect(shown(c), {14, 18});
    });

    test('My events wins over a person', () async {
      final c = _Server(events).controller();
      await c.show(
        CalendarView.week,
        DateTime(2026, 9, 29),
        mineOnly: true,
        person: 'sam',
      );
      expect(c.person, isNull);
      expect(shown(c), {14, 18});
    });

    test('every account gets the household to pick from', () async {
      final c = _Server(events).controller(household: household);
      expect(c.hasHousehold, isFalse);
      await c.refresh();
      expect(c.people, ['maya', 'sam']);
      expect(c.hasHousehold, isTrue);
    });

    test('one account has nobody to choose between', () async {
      final c = _Server(events).controller(household: [household.first]);
      await c.refresh();
      expect(c.people, ['maya']);
      expect(c.hasHousehold, isFalse);
    });

    test('a household that cannot load leaves the filter out', () async {
      final c = CalendarController(
        listEvents: _Server(events).list,
        listPeople: () async => throw const ApiException(500, 'people'),
        canListPeople: () => true,
        clock: () => _now,
        newEventReminders: fakeNewEventReminders(),
        followed: noFollowedCalendars(),
      );
      await c.refresh();
      expect(c.people, isEmpty);
      expect(c.hasHousehold, isFalse);
    });

    // #4838: every account gets the legend's colors.
    test('every account gets each person\'s color', () async {
      final c = CalendarController(
        listEvents: _Server(events).list,
        listPeople: () async => household,
        canListPeople: () => true,
        currentUsername: () => 'sam',
        clock: () => _now,
        followed: noFollowedCalendars(),
      );
      expect(c.myColor, isNull);
      await c.refresh();
      expect(c.personColors, {'maya': 2, 'sam': 4});
      expect(c.myColor, 4);
    });

    test('events show whose they are once there is a household', () async {
      final alone = _Server(events).controller(household: [household.first]);
      await alone.show(CalendarView.week, DateTime(2026, 9, 29));
      await alone.refresh();
      expect(alone.occurrences.every((o) => o.people.isEmpty), isTrue);

      final c = _Server(events).controller(household: household);
      await c.show(CalendarView.week, DateTime(2026, 9, 29));
      await c.refresh();
      final byId = {for (final o in c.occurrences) o.eventId: o};
      expect(byId[14]!.people, ['maya']);
      expect(byId[16]!.people, isEmpty);
      expect(byId[17]!.people, ['sam']);
      expect(byId[18]!.people, isEmpty);
      expect(byId[18]!.household, isTrue);
    });

    test('a new event starts out for the person making it', () {
      final c = _Server(events).controller();
      expect(c.newEventAt(DateTime(2026, 10, 1, 10)).people, ['maya']);
      expect(c.newAllDayEventOn(DateTime(2026, 10, 1)).people, ['maya']);
      expect(c.newEvent().household, isFalse);
    });

    test('a drag keeps who the event is for', () async {
      final server = _Server(events);
      final c = server.controller();
      await c.show(CalendarView.week, DateTime(2026, 9, 29));
      await c.refresh();
      final item = c.occurrences.firstWhere((o) => o.eventId == 17);
      await c.reschedule(
        item,
        item.start.add(const Duration(hours: 1)),
        item.end.add(const Duration(hours: 1)),
      );
      expect(server.saved.last.$1.people, ['sam']);
      expect(server.saved.last.$1.household, isFalse);
    });
  });

  group('week start (#2539)', () {
    test('follows the locale', () {
      expect(firstWeekdayForLocale(const Locale('en', 'US')), DateTime.sunday);
      expect(firstWeekdayForLocale(const Locale('de', 'DE')), DateTime.monday);
      expect(firstWeekdayForLocale(const Locale('en', 'GB')), DateTime.monday);
      expect(
        firstWeekdayForLocale(const Locale('fa', 'IR')),
        DateTime.saturday,
      );
    });

    test('a script code or an unknown language falls back safely', () {
      expect(
        firstWeekdayForLocale(
          const Locale.fromSubtags(
            languageCode: 'sr',
            scriptCode: 'Latn',
            countryCode: 'RS',
          ),
        ),
        DateTime.monday,
      );
      expect(
        firstWeekdayForLocale(const Locale('xx')),
        CalendarDates.defaultFirstWeekday,
      );
    });

    test('the fetch and the grid share it', () async {
      final server = _Server([vet]);
      final c = server.controller();
      await c.show(
        CalendarView.month,
        DateTime(2026, 9, 29),
        firstWeekday: DateTime.monday,
      );
      expect(c.firstWeekday, DateTime.monday);
      expect(c.days.first, DateTime(2026, 8, 31));
      expect(server.ranges.last.$1, DateTime(2026, 8, 31));
      expect(server.ranges.last.$2, DateTime(2026, 10, 5));

      await c.show(
        CalendarView.week,
        DateTime(2026, 9, 29),
        firstWeekday: DateTime.saturday,
      );
      expect(c.days.first, DateTime(2026, 9, 26));
      expect(server.ranges.last.$1, DateTime(2026, 9, 26));
    });

    test('a new week start alone reloads the span', () async {
      final server = _Server([vet]);
      final c = server.controller();
      await c.show(CalendarView.week, DateTime(2026, 9, 29));
      final loads = server.ranges.length;
      await c.show(
        CalendarView.week,
        DateTime(2026, 9, 29),
        firstWeekday: DateTime.monday,
      );
      expect(server.ranges.length, loads + 1);
      expect(server.ranges.last.$1, DateTime(2026, 9, 28));
    });
  });

  group('followed calendars (#4885)', () {
    CalendarEvent followed(int id, int calendarId) => CalendarEvent(
      id: id,
      title: 'Followed $id',
      start: DateTime(2026, 9, 29, 9).toUtc(),
      end: DateTime(2026, 9, 29, 10).toUtc(),
      calendarId: calendarId,
      readOnly: true,
      reminderMinutes: 10,
    );

    CalendarController withFollowed(
      _Server server, {
      List<int> hidden = const [],
    }) => CalendarController(
      listEvents: server.list,
      saveEvent: server.save,
      canListPeople: () => false,
      clock: () => _now,
      newEventReminders: fakeNewEventReminders(),
      followed: FollowedCalendarsController(
        listFollowed: () async => const [
          FollowedCalendar(id: 3, name: 'School terms'),
          FollowedCalendar(id: 4, name: 'Swim club'),
        ],
        loadMySettings: () async => {'hiddenCalendars': hidden},
        updateMySettings: (change) async => change(const {}),
      ),
    );

    test("a hidden calendar's events leave every view", () async {
      final server = _Server([vet, followed(20, 3), followed(21, 4)]);
      final c = withFollowed(server, hidden: [4]);
      await c.refresh();
      expect(c.occurrences.map((o) => o.eventId), [20, 14]);

      await c.followed.setVisible(4, true);
      expect(c.occurrences.map((o) => o.eventId), [20, 21, 14]);
      await c.followed.setVisible(3, false);
      expect(c.occurrences.map((o) => o.eventId), [21, 14]);
    });

    test('their occurrences are read-only and carry no reminder', () async {
      final c = withFollowed(_Server([followed(20, 3)]));
      await c.refresh();
      final item = c.occurrences.single;
      expect(item.readOnly, isTrue);
      expect(item.reminderMinutes, isNull);
      expect(
        c.followed.byId(c.eventById(20)!.calendarId)?.name,
        'School terms',
      );
    });

    test('a drag or a key press leaves them where they are', () async {
      final server = _Server([followed(20, 3)]);
      final c = withFollowed(server);
      await c.refresh();
      final item = c.occurrences.single;
      await c.reschedule(
        item,
        item.start.add(const Duration(hours: 1)),
        item.end.add(const Duration(hours: 1)),
      );
      await c.move(
        item,
        item.start.add(const Duration(hours: 1)),
        item.end.add(const Duration(hours: 1)),
        CalendarMoveScope.all,
      );
      expect(server.saved, isEmpty);
      expect(c.occurrences.single.start, item.start);
    });

    test('a recolor reloads the events', () async {
      final server = _Server([followed(20, 3)]);
      final c = CalendarController(
        listEvents: server.list,
        canListPeople: () => false,
        clock: () => _now,
        newEventReminders: fakeNewEventReminders(),
        followed: FollowedCalendarsController(
          listFollowed: () async => const [
            FollowedCalendar(id: 3, name: 'School terms'),
          ],
          loadMySettings: () async => const {},
          updateFollowed: (id, {name, colorIndex}) async =>
              FollowedCalendar(id: id, name: 'School terms', colorIndex: 4),
        ),
      );
      await c.refresh();
      final loads = server.ranges.length;
      await c.followed.recolor(3, 4);
      expect(server.ranges.length, loads + 2);
    });
  });

  group('a new event starts with the account reminder (#4850)', () {
    CalendarController withReminders(Map<String, dynamic> settings) =>
        CalendarController(
          listEvents: _Server([]).list,
          canListPeople: () => false,
          clock: () => _now,
          newEventReminders: fakeNewEventReminders(settings),
          followed: noFollowedCalendars(),
        );

    test('until the account chooses: an hour, and none all day', () async {
      final c = withReminders(const {});
      await c.refresh();
      final timed = c.newEventAt(DateTime(2026, 10, 1, 10));
      expect(timed.start, DateTime(2026, 10, 1, 10));
      expect(timed.reminderMinutes, 60);
      final allDay = c.newAllDayEventOn(DateTime(2026, 10, 1));
      expect(allDay.allDay, isTrue);
      expect(allDay.reminderMinutes, isNull);
    });

    test('the account choice fills in both kinds', () async {
      final c = withReminders({
        'newEventReminders': {'timed': 15, 'allDay': -540},
      });
      await c.refresh();
      expect(c.newEventAt(DateTime(2026, 10, 1, 10)).reminderMinutes, 15);
      expect(c.newAllDayEventOn(DateTime(2026, 10, 1)).reminderMinutes, -540);
    });

    test('none is kept as none', () async {
      final c = withReminders({
        'newEventReminders': {'timed': null, 'allDay': null},
      });
      await c.refresh();
      expect(c.newEventAt(DateTime(2026, 10, 1, 10)).reminderMinutes, isNull);
    });

    test("the bar's button: the next hour today, 9 AM another day", () async {
      final c = withReminders({
        'newEventReminders': {'timed': 0, 'allDay': null},
      });
      await c.refresh();
      final today = c.newEvent();
      expect(today.start, DateTime(2026, 9, 29, 16));
      expect(today.reminderMinutes, 0);

      await c.show(CalendarView.day, DateTime(2026, 10, 3));
      final later = c.newEvent();
      expect(later.start, DateTime(2026, 10, 3, 9));
      expect(later.reminderMinutes, 0);
    });
  });

  group('scoped edit and delete (#4818)', () {
    late _Server server;
    late List<Completer<CalendarOccurrenceChange>> updateGates;
    late List<Completer<CalendarOccurrenceChange>> deleteGates;
    final updates =
        <
          ({
            int id,
            CalendarSeriesScope scope,
            DateTime occurrenceStart,
            CalendarEventDraft draft,
            bool occurrenceAllDay,
            List<DateTime> excludedStarts,
          })
        >[];
    final deletes =
        <
          ({
            int id,
            CalendarSeriesScope scope,
            DateTime occurrenceStart,
            bool occurrenceAllDay,
          })
        >[];

    CalendarController opened(List<CalendarEvent> events) {
      server = _Server(events);
      return CalendarController(
        listEvents: server.list,
        saveEvent: server.save,
        deleteEvent: server.delete,
        updateEventOccurrence:
            ({
              required id,
              required scope,
              required occurrenceStart,
              required draft,
              occurrenceAllDay = false,
              excludedStarts = const [],
            }) {
              updates.add((
                id: id,
                scope: scope,
                occurrenceStart: occurrenceStart,
                draft: draft,
                occurrenceAllDay: occurrenceAllDay,
                excludedStarts: excludedStarts,
              ));
              final gate = Completer<CalendarOccurrenceChange>();
              updateGates.add(gate);
              return gate.future;
            },
        deleteEventOccurrence:
            ({
              required id,
              required scope,
              required occurrenceStart,
              occurrenceAllDay = false,
            }) {
              deletes.add((
                id: id,
                scope: scope,
                occurrenceStart: occurrenceStart,
                occurrenceAllDay: occurrenceAllDay,
              ));
              final gate = Completer<CalendarOccurrenceChange>();
              deleteGates.add(gate);
              return gate.future;
            },
        canListPeople: () => false,
        clock: () => _now,
        newEventReminders: fakeNewEventReminders(),
        followed: noFollowedCalendars(),
      );
    }

    setUp(() {
      updateGates = [];
      deleteGates = [];
      updates.clear();
      deletes.clear();
    });

    test('saveOccurrence(one) shows the edited one-off immediately and '
        'reverts on failure', () async {
      final calendar = opened([soccer]);
      await calendar.refresh();
      final practice = calendar.occurrences.singleWhere((o) => o.eventId == 7);
      final edited = soccer
          .toDraft(occurrence: practice)
          .copyWith(title: 'Indoor practice')
          .withStartTime(18, 0);

      final saving = calendar.saveOccurrence(
        practice,
        edited,
        CalendarSeriesScope.one,
      );
      expect(calendar.occurrences.where((o) => o.eventId == 7), isEmpty);
      expect(calendar.occurrences.single.title, 'Indoor practice');
      expect(calendar.occurrences.single.start, DateTime(2026, 10, 1, 18));
      expect(updates.single.scope, CalendarSeriesScope.one);
      expect(updates.single.occurrenceStart, practice.start);
      expect(updates.single.draft.start, DateTime(2026, 10, 1, 18));

      final failure = const ApiException(500, 'save calendar event');
      updateGates.single.completeError(failure);
      await expectLater(saving, throwsA(failure));
      expect(calendar.occurrences.single.eventId, 7);
      expect(calendar.occurrences.single.title, soccer.title);
    });

    test('saveOccurrence(following) splits a later occurrence immediately '
        'without resending old exclusions', () async {
      final skippedBefore = DateTime(2026, 9, 10, 17, 30).toUtc();
      final skippedAfter = DateTime(2026, 10, 15, 17, 30).toUtc();
      final series = soccer.copyWith(
        excludedStarts: [skippedBefore, skippedAfter],
      );
      final calendar = opened([series]);
      await calendar.show(CalendarView.month, DateTime(2026, 10, 1));
      final oct8 = calendar.occurrences.firstWhere(
        (o) => o.start == DateTime(2026, 10, 8, 17, 30),
      );
      final edited = series
          .toDraft(occurrence: oct8)
          .copyWith(title: 'Fall practice');

      final saving = calendar.saveOccurrence(
        oct8,
        edited,
        CalendarSeriesScope.following,
      );
      expect(
        calendar.occurrences
            .where((o) => o.start == DateTime(2026, 10, 8, 17, 30))
            .single
            .title,
        'Fall practice',
      );
      // Earlier occurrence keeps the original title.
      expect(
        calendar.occurrences
            .where((o) => o.start == DateTime(2026, 10, 1, 17, 30))
            .single
            .title,
        series.title,
      );
      // Backend shifts later exclusions only when excludedStarts is empty.
      expect(updates.single.excludedStarts, isEmpty);
      expect(updates.single.draft.start, DateTime(2026, 10, 8, 17, 30));

      updateGates.single.complete(CalendarOccurrenceChange(series: series));
      await saving;
    });

    test('saveOccurrence(all) from a later occurrence preserves the series '
        'first date and shifts exclusions', () async {
      final skipped = DateTime(2026, 10, 8, 17, 30).toUtc();
      final series = soccer.copyWith(excludedStarts: [skipped]);
      final calendar = opened([series]);
      await calendar.refresh();
      final oct1 = calendar.occurrences.singleWhere((o) => o.eventId == 7);
      // Move Oct 1 (Thu) 17:30 -> Oct 2 (Fri) 18:00 and rename.
      final edited = series
          .toDraft(occurrence: oct1)
          .copyWith(title: 'Friday soccer')
          .withStartDate(DateTime(2026, 10, 2))
          .withStartTime(18, 0);

      final saving = calendar.saveOccurrence(
        oct1,
        edited,
        CalendarSeriesScope.all,
      );
      expect(calendar.occurrences.single.title, 'Friday soccer');
      expect(calendar.occurrences.single.start, DateTime(2026, 10, 2, 18));

      // Wire draft carries back onto the series's Sep 3 start (+1 day -> Sep 4).
      expect(updates.single.draft.start, DateTime(2026, 9, 4, 18));
      expect(updates.single.draft.end, DateTime(2026, 9, 4, 19, 30));
      expect(updates.single.excludedStarts, [
        DateTime(2026, 10, 9, 18).toUtc(),
      ]);

      updateGates.single.complete(CalendarOccurrenceChange(series: series));
      await saving;
    });

    test('deleteOccurrence(one, following, all) updates immediately and '
        'reverts on failure', () async {
      final calendar = opened([soccer]);
      await calendar.show(CalendarView.month, DateTime(2026, 10, 1));
      final oct8 = calendar.occurrences.firstWhere(
        (o) => o.start == DateTime(2026, 10, 8, 17, 30),
      );

      // Scope one: hides only Oct 8, then reverts on failure.
      final delOne = calendar.deleteOccurrence(oct8, CalendarSeriesScope.one);
      expect(
        calendar.occurrences.where(
          (o) => o.start == DateTime(2026, 10, 8, 17, 30),
        ),
        isEmpty,
      );
      expect(
        calendar.occurrences.where(
          (o) => o.start == DateTime(2026, 10, 15, 17, 30),
        ),
        isNotEmpty,
      );
      final failure = const ApiException(500, 'delete calendar event');
      deleteGates.last.completeError(failure);
      await expectLater(delOne, throwsA(failure));
      expect(
        calendar.occurrences.where(
          (o) => o.start == DateTime(2026, 10, 8, 17, 30),
        ),
        isNotEmpty,
      );

      // Scope following: keeps earlier occurrences, hides Oct 8 and after.
      final delFollowing = calendar.deleteOccurrence(
        oct8,
        CalendarSeriesScope.following,
      );
      expect(
        calendar.occurrences.where((o) => !o.start.isBefore(oct8.start)),
        isEmpty,
      );
      expect(
        calendar.occurrences.where((o) => o.start.isBefore(oct8.start)),
        isNotEmpty,
      );
      deleteGates.last.complete(CalendarOccurrenceChange(series: soccer));
      await delFollowing;

      // Scope all: hides the whole series immediately.
      final delAll = calendar.deleteOccurrence(oct8, CalendarSeriesScope.all);
      expect(calendar.occurrences.where((o) => o.eventId == 7), isEmpty);
      expect(deletes.last.scope, CalendarSeriesScope.all);
      deleteGates.last.complete(const CalendarOccurrenceChange());
      await delAll;
    });

    test('handles all-day repeating occurrence save and delete', () async {
      final allDayWeekly = CalendarEvent(
        id: 12,
        title: 'Trash day',
        start: DateTime.utc(2026, 9, 3),
        end: DateTime.utc(2026, 9, 4),
        allDay: true,
        repeat: CalendarRepeat.weekly,
      );
      final calendar = opened([allDayWeekly]);
      await calendar.refresh();
      final oct1 = calendar.occurrences.singleWhere((o) => o.eventId == 12);
      expect(oct1.start, DateTime(2026, 10, 1));

      final del = calendar.deleteOccurrence(oct1, CalendarSeriesScope.one);
      expect(calendar.occurrences.where((o) => o.eventId == 12), isEmpty);
      expect(deletes.single.occurrenceAllDay, isTrue);
      deleteGates.single.complete(
        CalendarOccurrenceChange(series: allDayWeekly),
      );
      await del;
    });
  });

  group('undo a delete (#4828)', () {
    test('delete records an undo step and undo restores the event', () async {
      final server = _Server([vet]);
      final restored = <int>[];
      final c = CalendarController(
        listEvents: server.list,
        saveEvent: server.save,
        deleteEvent: (id) async => server.delete(id),
        restoreEvent: (id) async {
          restored.add(id);
          return vet;
        },
        canListPeople: () => false,
        clock: () => _now,
        newEventReminders: fakeNewEventReminders(),
        followed: noFollowedCalendars(),
      );
      await c.refresh();
      expect(c.isDeleteUndo, isFalse);

      await c.delete(vet.id);
      expect(server.deleted, [vet.id]);
      expect(c.isDeleteUndo, isTrue);

      final loadsBeforeUndo = server.ranges.length;
      await c.undo();
      expect(restored, [vet.id]);
      expect(c.isDeleteUndo, isFalse);
      expect(server.ranges.length, greaterThan(loadsBeforeUndo));

      // A second undo does nothing.
      await c.undo();
      expect(restored, [vet.id]);
    });

    test('failed delete undo keeps the step so the user can retry', () async {
      final server = _Server([vet]);
      var shouldFail = true;
      final restored = <int>[];
      final c = CalendarController(
        listEvents: server.list,
        deleteEvent: (id) async => server.delete(id),
        restoreEvent: (id) async {
          if (shouldFail) throw const ApiException(500, 'restore');
          restored.add(id);
          return vet;
        },
        canListPeople: () => false,
        clock: () => _now,
        newEventReminders: fakeNewEventReminders(),
        followed: noFollowedCalendars(),
      );
      await c.delete(vet.id);
      await expectLater(c.undo(), throwsA(isA<ApiException>()));
      expect(c.isDeleteUndo, isTrue);

      shouldFail = false;
      await c.undo();
      expect(restored, [vet.id]);
      expect(c.isDeleteUndo, isFalse);
    });

    test('onEventRestored clears a matching pending delete undo', () async {
      final server = _Server([vet]);
      final restored = <int>[];
      final c = CalendarController(
        listEvents: server.list,
        deleteEvent: (id) async => server.delete(id),
        restoreEvent: (id) async {
          restored.add(id);
          return vet;
        },
        canListPeople: () => false,
        clock: () => _now,
        newEventReminders: fakeNewEventReminders(),
        followed: noFollowedCalendars(),
      );
      await c.delete(vet.id);
      expect(c.isDeleteUndo, isTrue);

      await c.onEventRestored(vet.id);
      expect(c.isDeleteUndo, isFalse);
      await c.undo();
      expect(restored, isEmpty);
    });
  });
}
