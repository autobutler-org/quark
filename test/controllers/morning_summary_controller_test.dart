import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/morning_summary_controller.dart';
import 'package:quark/models/calendar_event.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/services/local_alerts.dart';
import 'package:quark/services/morning_summary_prefs.dart';

// 6:00 AM on Wednesday 16 December 2026, before the 7:30 summary.
final _now = DateTime(2026, 12, 16, 6);
final _today = MorningSummaryController.idFor(DateTime(2026, 12, 16));
final _tomorrow = MorningSummaryController.idFor(DateTime(2026, 12, 17));

CalendarEvent _timed(
  int id,
  String title,
  DateTime localStart, {
  int? reminder = 30,
  int calendarId = 0,
  bool readOnly = false,
  String owner = '',
  List<String> people = const [],
}) => CalendarEvent(
  id: id,
  title: title,
  start: localStart.toUtc(),
  end: localStart.add(const Duration(hours: 1)).toUtc(),
  reminderMinutes: reminder,
  calendarId: calendarId,
  readOnly: readOnly,
  owner: owner,
  people: people,
);

CalendarEvent _allDay(int id, String title, DateTime date) => CalendarEvent(
  id: id,
  title: title,
  start: DateTime.utc(date.year, date.month, date.day),
  end: DateTime.utc(date.year, date.month, date.day + 1),
  allDay: true,
  reminderMinutes: -540,
);

/// The phone's alerts as the fakes leave them: what is scheduled, by id.
class _Phone {
  final Map<int, LocalAlert> scheduled = {};
  bool allowed = true;
  int asked = 0;

  Future<void> schedule(LocalAlert alert) async => scheduled[alert.id] = alert;

  Future<void> cancel(int id) async => scheduled.remove(id);

  Future<bool> request() async {
    asked++;
    return allowed;
  }
}

/// The morning summary (#4852), planned against a fake clock, Quark and
/// phone.
void main() {
  late _Phone phone;
  late List<CalendarEvent> events;
  late MorningSummarySettings stored;
  late bool signedIn;
  late DateTime now;

  setUp(() {
    phone = _Phone();
    events = [];
    stored = (enabled: true, minuteOfDay: 7 * 60 + 30);
    signedIn = true;
    now = _now;
  });

  MorningSummaryController controller({
    Set<int> hidden = const {},
    bool remindEveryone = false,
  }) => MorningSummaryController(
    listEvents: (from, to) async => events,
    loadMySettings: () async => {
      'hiddenCalendars': [...hidden],
      'calendarRemindEveryone': ?(remindEveryone ? true : null),
    },
    username: () => 'ada',
    scheduleAlert: phone.schedule,
    cancelAlert: phone.cancel,
    areAllowed: () async => phone.allowed,
    requestPermission: phone.request,
    loadSettings: () async => stored,
    saveSettings: (settings) async => stored = settings,
    isSignedIn: () => signedIn,
    use24Hour: () => false,
    isSupported: () => true,
    clock: () => now,
  );

  test('a day with no events gets no alert', () async {
    await controller().plan();

    expect(phone.scheduled, isEmpty);
  });

  test('one event: its title and time, at the chosen time', () async {
    events = [_timed(1, 'Dentist', DateTime(2026, 12, 16, 15))];

    await controller().plan();

    final alert = phone.scheduled[_today]!;
    expect(alert.body, 'Today: Dentist at 3:00 PM.');
    expect(alert.at, DateTime(2026, 12, 16, 7, 30));
    expect(alert.link, 'quark://app/calendar/day?date=2026-12-16');
    expect(phone.scheduled.keys, [_today]);
  });

  test('two events read as a sentence', () async {
    events = [
      _timed(2, "Ada's recital", DateTime(2026, 12, 16, 18, 30)),
      _timed(1, 'Dentist', DateTime(2026, 12, 16, 15)),
    ];

    await controller().plan();

    expect(
      phone.scheduled[_today]!.body,
      "Today: Dentist at 3:00 PM and Ada's recital at 6:30 PM.",
    );
  });

  test('four events: a count and the first', () async {
    events = [
      for (var i = 0; i < 4; i++)
        _timed(i + 1, 'Event ${i + 1}', DateTime(2026, 12, 16, 9 + i)),
    ];

    await controller().plan();

    expect(
      phone.scheduled[_today]!.body,
      'Today: 4 things, starting with Event 1 at 9:00 AM.',
    );
  });

  test('an all-day event comes first, without a time', () async {
    events = [
      _timed(1, 'Dentist', DateTime(2026, 12, 16, 15)),
      _allDay(2, "Ada's birthday", DateTime(2026, 12, 16)),
    ];

    await controller().plan();

    expect(
      phone.scheduled[_today]!.body,
      "Today: Ada's birthday and Dentist at 3:00 PM.",
    );
  });

  test('an event deleted after scheduling leaves the next plan', () async {
    events = [
      _timed(1, 'Dentist', DateTime(2026, 12, 16, 15)),
      _timed(2, 'Haircut', DateTime(2026, 12, 17, 10)),
    ];
    final summary = controller();
    await summary.plan();
    expect(phone.scheduled.keys, unorderedEquals([_today, _tomorrow]));

    events = [_timed(2, 'Haircut', DateTime(2026, 12, 17, 10))];
    await summary.plan();

    expect(phone.scheduled.keys, [_tomorrow]);
  });

  test('lists only events with a reminder, less hidden calendars', () async {
    events = [
      _timed(1, 'Dentist', DateTime(2026, 12, 16, 15)),
      _timed(2, 'No reminder', DateTime(2026, 12, 16, 16), reminder: null),
      _timed(
        3,
        'Hidden',
        DateTime(2026, 12, 16, 17),
        calendarId: 9,
        readOnly: true,
      ),
    ];

    await controller(hidden: {9}).plan();

    expect(phone.scheduled[_today]!.body, 'Today: Dentist at 3:00 PM.');
  });

  // #4857: the summary lists what the account is reminded of: not an event
  // it added for someone else, until it asks for everyone's.
  test('lists the events that are for the account', () async {
    events = [
      _timed(1, 'Dentist', DateTime(2026, 12, 16, 15), people: ['ada']),
      _timed(
        2,
        "Sam's practice",
        DateTime(2026, 12, 16, 17),
        owner: 'ada',
        people: ['sam'],
      ),
    ];

    await controller().plan();
    expect(phone.scheduled[_today]!.body, 'Today: Dentist at 3:00 PM.');

    await controller(remindEveryone: true).plan();
    expect(
      phone.scheduled[_today]!.body,
      "Today: Dentist at 3:00 PM and Sam's practice at 5:00 PM.",
    );
  });

  test('a morning already past is not scheduled', () async {
    now = DateTime(2026, 12, 16, 8);
    events = [
      _timed(1, 'Dentist', DateTime(2026, 12, 16, 15)),
      _timed(2, 'Haircut', DateTime(2026, 12, 17, 10)),
    ];

    await controller().plan();

    expect(phone.scheduled.keys, [_tomorrow]);
  });

  test('plans the mornings of the next two weeks only', () async {
    events = [
      _timed(1, 'Day 13', DateTime(2026, 12, 29, 10)),
      _timed(2, 'Day 14', DateTime(2026, 12, 30, 10)),
    ];

    await controller().plan();

    expect(phone.scheduled.keys, [
      MorningSummaryController.idFor(DateTime(2026, 12, 29)),
    ]);
  });

  test('off, or signed out, cancels what was scheduled', () async {
    events = [_timed(1, 'Dentist', DateTime(2026, 12, 16, 15))];
    final summary = controller();
    await summary.plan();
    expect(phone.scheduled, isNotEmpty);

    signedIn = false;
    await summary.plan();
    expect(phone.scheduled, isEmpty);

    signedIn = true;
    await summary.plan();
    expect(phone.scheduled, isNotEmpty);

    await summary.setEnabled(false);
    expect(phone.scheduled, isEmpty);
    expect(stored.enabled, isFalse);
  });

  test('a Quark out of reach leaves the plan as it was', () async {
    events = [_timed(1, 'Dentist', DateTime(2026, 12, 16, 15))];
    var reachable = true;
    final summary = MorningSummaryController(
      listEvents: (from, to) async =>
          reachable ? events : throw Exception('offline'),
      loadMySettings: () async => const {},
      scheduleAlert: phone.schedule,
      cancelAlert: phone.cancel,
      areAllowed: () async => true,
      requestPermission: phone.request,
      loadSettings: () async => stored,
      saveSettings: (settings) async => stored = settings,
      isSignedIn: () => true,
      use24Hour: () => false,
      isSupported: () => true,
      clock: () => now,
    );
    await summary.plan();

    reachable = false;
    await summary.plan();

    expect(phone.scheduled.keys, [_today]);
  });

  test('turning it on asks permission, and a no leaves it off', () async {
    stored = (enabled: false, minuteOfDay: 7 * 60 + 30);
    phone.allowed = false;
    events = [_timed(1, 'Dentist', DateTime(2026, 12, 16, 15))];
    final summary = controller();

    await summary.setEnabled(true);

    expect(phone.asked, 1);
    expect(summary.enabled, isFalse);
    expect(summary.alertsBlocked, isTrue);
    expect(stored.enabled, isFalse);
    expect(phone.scheduled, isEmpty);

    phone.allowed = true;
    await summary.setEnabled(true);

    expect(summary.enabled, isTrue);
    expect(summary.alertsBlocked, isFalse);
    expect(phone.scheduled.keys, [_today]);
  });

  test('a new time moves every planned morning', () async {
    events = [_timed(1, 'Dentist', DateTime(2026, 12, 16, 15))];
    final summary = controller();

    await summary.setMinuteOfDay(6 * 60 + 45);

    expect(stored.minuteOfDay, 6 * 60 + 45);
    expect(phone.scheduled[_today]!.at, DateTime(2026, 12, 16, 6, 45));
  });

  test('three events are listed with commas', () async {
    events = [
      _timed(1, 'A', DateTime(2026, 12, 16, 9)),
      _timed(2, 'B', DateTime(2026, 12, 16, 10)),
      _timed(3, 'C', DateTime(2026, 12, 16, 11)),
    ];

    await controller().plan();

    expect(
      phone.scheduled[_today]!.body,
      'Today: A at 9:00 AM, B at 10:00 AM and C at 11:00 AM.',
    );
  });

  test('replans when a resync event arrives', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final eventStream = StreamController<FileEvent>.broadcast();
    addTearDown(eventStream.close);

    final summary = MorningSummaryController(
      listEvents: (from, to) async => events,
      loadMySettings: () async => const {},
      username: () => 'ada',
      scheduleAlert: phone.schedule,
      cancelAlert: phone.cancel,
      areAllowed: () async => true,
      requestPermission: phone.request,
      loadSettings: () async => stored,
      saveSettings: (settings) async => stored = settings,
      isSignedIn: () => true,
      use24Hour: () => false,
      isSupported: () => true,
      events: () => eventStream.stream,
      clock: () => now,
    );
    addTearDown(summary.dispose);

    summary.start();
    await pumpEventQueue();
    expect(phone.scheduled, isEmpty);

    events = [_timed(1, 'Dentist', DateTime(2026, 12, 16, 15))];
    eventStream.add(const FileEvent(kind: 'resync', path: ''));
    await pumpEventQueue();

    expect(phone.scheduled[_today]?.body, 'Today: Dentist at 3:00 PM.');
  });
}
