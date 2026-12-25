import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/calendar_alerts_controller.dart';
import 'package:quark/models/calendar_event.dart';
import 'package:quark/services/calendar_alerts_prefs.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/services/local_alerts.dart';
import 'package:quark_widgets/quark_widgets.dart';

// Wednesday, December 16th 2026, 8 AM on the test machine's clock.
final _now = DateTime(2026, 12, 16, 8);

CalendarEvent _timed(
  int id,
  DateTime localStart, {
  String title = 'Dentist',
  int? reminder = 15,
  String location = '',
  bool readOnly = false,
}) => CalendarEvent(
  id: id,
  title: title,
  location: location,
  start: localStart.toUtc(),
  end: localStart.add(const Duration(hours: 1)).toUtc(),
  reminderMinutes: reminder,
  readOnly: readOnly,
);

CalendarEvent _allDay(int id, DateTime date, {required int reminder}) =>
    CalendarEvent(
      id: id,
      title: "Ada's recital",
      start: DateTime.utc(date.year, date.month, date.day),
      end: DateTime.utc(date.year, date.month, date.day + 1),
      allDay: true,
      reminderMinutes: reminder,
    );

FileEvent _event(String kind) => FileEvent(kind: kind, path: '');

/// #4845: the phone's own alerts for calendar reminders.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('alertsFor', () {
    // #4857: a reminder goes to the people its event is for, not to whoever
    // added it, unless that account asked for everyone's.
    test('alerts the people an event is for', () {
      final forSam = CalendarEvent(
        id: 7,
        title: "Sam's dentist",
        start: DateTime(2026, 12, 16, 15).toUtc(),
        end: DateTime(2026, 12, 16, 16).toUtc(),
        reminderMinutes: 15,
        owner: 'ada',
        people: const ['sam'],
      );
      List<String> titles(String account, {bool everyone = false}) => [
        for (final a in CalendarAlertsController.alertsFor(
          [forSam],
          _now,
          account: account,
          everyone: everyone,
        ))
          a.title,
      ];
      expect(titles('sam'), hasLength(1));
      expect(titles('ada'), isEmpty);
      expect(titles('ada', everyone: true), hasLength(1));
    });

    test('words a timed reminder and opens its day', () {
      final start = DateTime(2026, 12, 16, 15);
      final alerts = CalendarAlertsController.alertsFor([
        _timed(1, start, location: ' Main St '),
      ], _now);

      final alert = alerts.single;
      expect(alert.at, DateTime(2026, 12, 16, 14, 45));
      expect(alert.title, 'Dentist · 3:00 PM');
      expect(alert.body, 'Main St');
      expect(alert.link, 'quark://app/calendar/day?date=2026-12-16');
    });

    test('says tomorrow for an all-day event the day before', () {
      final alerts = CalendarAlertsController.alertsFor([
        _allDay(
          1,
          DateTime(2026, 12, 17),
          reminder: CalendarReminders.allDayMinutes(
            daysBefore: 1,
            minuteOfDay: 9 * 60,
          ),
        ),
      ], _now);

      expect(alerts.single.title, "Ada's recital · tomorrow");
      expect(alerts.single.at, DateTime(2026, 12, 16, 9));
      expect(alerts.single.link, 'quark://app/calendar/day?date=2026-12-17');
    });

    test('names the date of an event further off', () {
      final alerts = CalendarAlertsController.alertsFor(
        [
          _timed(1, DateTime(2026, 12, 18, 15), reminder: 2 * 24 * 60 + 60),
          _timed(2, DateTime(2026, 12, 17, 15), reminder: 24 * 60),
        ],
        _now,
        use24Hour: true,
      );

      expect(alerts.map((a) => a.title), [
        'Dentist · Fri, Dec 18, 15:00',
        'Dentist · tomorrow, 15:00',
      ]);
    });

    test('leaves out what is past, too far off, followed or unset', () {
      final alerts = CalendarAlertsController.alertsFor([
        // Its reminder was at 7:45, before now.
        _timed(1, DateTime(2026, 12, 16, 8)),
        // Due 15 days from now.
        _timed(2, DateTime(2026, 12, 31, 9)),
        // A followed calendar's.
        _timed(3, DateTime(2026, 12, 16, 15), readOnly: true),
        _timed(4, DateTime(2026, 12, 16, 15), reminder: null),
        _timed(5, DateTime(2026, 12, 29, 9), title: 'Kept'),
      ], _now);

      expect(alerts.map((a) => a.title), ['Kept · 9:00 AM']);
    });

    test('keeps the soonest when there are more than the phone holds', () {
      const count = CalendarAlertsController.maxAlerts + 10;
      final events = [
        for (var i = 0; i < count; i++)
          _timed(
            i,
            DateTime(2026, 12, 16, 12).add(Duration(hours: 4 * (count - i))),
            title: 'E$i',
          ),
      ];
      final alerts = CalendarAlertsController.alertsFor(events, _now);

      expect(alerts, hasLength(CalendarAlertsController.maxAlerts));
      expect(alerts.first.title, startsWith('E${count - 1} '));
      expect(alerts.map((a) => a.id).toSet(), hasLength(alerts.length));
      for (var i = 1; i < alerts.length; i++) {
        expect(alerts[i].at.isAfter(alerts[i - 1].at), isTrue);
      }
    });

    test('gives an occurrence the same id on every sync', () {
      final event = _timed(42, DateTime(2026, 12, 20, 15));
      final first = CalendarAlertsController.alertsFor([event], _now);
      final again = CalendarAlertsController.alertsFor([
        _timed(7, DateTime(2026, 12, 19, 15)),
        event,
      ], _now);

      expect(again.last.id, first.single.id);
      expect(again.first.id, isNot(first.single.id));
      // Under the morning summary's ids (#4852).
      expect(first.single.id, lessThan(1000000000));
    });
  });

  group('controller', () {
    late StreamController<FileEvent> events;
    late ValueNotifier<String?> session;
    late ValueNotifier<String?> activeHost;
    late List<CalendarEvent> served;
    // What the phone holds, by id.
    late Map<int, LocalAlert> pending;
    late int schedules;
    late int listCalls;
    late bool allowed;
    late bool allowAfterAsking;
    late int asks;
    late CalendarAlertsState stored;
    Object? listError;
    var remindEveryone = false;
    var phoneSyncHealthy = false;
    late ValueNotifier<bool> phoneSyncNotifier;
    final built = <CalendarAlertsController>[];

    CalendarAlertsController build({bool supported = true}) {
      final controller = CalendarAlertsController(
        isSupported: () => supported,
        listEvents: (from, to) async {
          listCalls++;
          if (listError != null) throw listError!;
          return served;
        },
        areAllowed: () async => allowed,
        askPermission: () async {
          asks++;
          allowed = allowAfterAsking;
          return allowed;
        },
        scheduleAlert: (alert) async {
          schedules++;
          pending[alert.id] = alert;
        },
        cancelAlert: (id) async => pending.remove(id),
        loadState: () async => stored,
        saveState: (state) async => stored = state,
        events: () => events.stream,
        session: () => session,
        activeHost: () => activeHost,
        use24Hour: () => false,
        username: () => 'ada',
        loadRemindEveryone: () async => remindEveryone,
        clock: () => _now,
        isPhoneSyncHealthy: () => phoneSyncHealthy,
        phoneSyncListenable: phoneSyncNotifier,
      );
      built.add(controller);
      return controller;
    }

    List<String> titles() => [for (final a in pending.values) a.title];

    setUp(() {
      events = StreamController<FileEvent>.broadcast();
      session = ValueNotifier('token');
      activeHost = ValueNotifier('https://quark.local');
      served = [_timed(1, DateTime(2026, 12, 16, 15))];
      pending = {};
      schedules = 0;
      listCalls = 0;
      remindEveryone = false;
      phoneSyncHealthy = false;
      phoneSyncNotifier = ValueNotifier<bool>(false);
      allowed = true;
      allowAfterAsking = true;
      asks = 0;
      stored = CalendarAlertsPrefs.initial;
      listError = null;
    });

    tearDown(() async {
      for (final controller in built) {
        controller.dispose();
      }
      built.clear();
      await events.close();
    });

    test('schedules on start and keeps the ids', () async {
      final alerts = build();
      await alerts.start();

      expect(titles(), ['Dentist · 3:00 PM']);
      expect(stored.ids, pending.keys.toList());
      expect(alerts.phoneAlerts, CalendarPhoneAlerts.on);
      expect(alerts.shouldAsk, isFalse);
    });

    test(
      'reschedules when the calendar changes, and not when it is the same',
      () async {
        final alerts = build();
        await alerts.start();

        events.add(_event('calendar_changed'));
        await pumpEventQueue();
        expect(listCalls, 2);
        expect(schedules, 1);

        // A moved event's old alert is cancelled.
        served = [_timed(1, DateTime(2026, 12, 16, 16))];
        events.add(_event('calendar_changed'));
        await pumpEventQueue();
        expect(titles(), ['Dentist · 4:00 PM']);

        // A deleted event loses its alert.
        served = [];
        await alerts.sync();
        expect(pending, isEmpty);
        expect(stored.ids, isEmpty);
      },
    );

    // #4857: the account's settings decide whether it hears of everyone's
    // events.
    test('alerts someone else\'s event once the account asks for '
        'everyone\'s', () async {
      served = [
        CalendarEvent(
          id: 2,
          title: "Sam's dentist",
          start: DateTime(2026, 12, 16, 15).toUtc(),
          end: DateTime(2026, 12, 16, 16).toUtc(),
          reminderMinutes: 15,
          owner: 'ada',
          people: const ['sam'],
        ),
      ];
      final alerts = build();
      await alerts.start();
      expect(titles(), isEmpty);

      remindEveryone = true;
      await alerts.sync();
      expect(titles(), ["Sam's dentist · 3:00 PM"]);
    });

    test('cancels what an earlier run scheduled and no longer wants', () async {
      pending[123] = LocalAlert(
        id: 123,
        at: _now,
        title: 'Gone',
        body: '',
        link: '',
      );
      stored = (enabled: true, asked: false, ids: [123]);
      final alerts = build();
      await alerts.start();

      expect(titles(), ['Dentist · 3:00 PM']);
    });

    test('a failed load keeps the alerts already scheduled', () async {
      final alerts = build();
      await alerts.start();
      listError = Exception('offline');

      await alerts.sync();

      expect(titles(), ['Dentist · 3:00 PM']);
    });

    test('signing out cancels everything', () async {
      final alerts = build();
      await alerts.start();

      session.value = null;
      await pumpEventQueue();

      expect(pending, isEmpty);
      expect(stored.ids, isEmpty);
    });

    test('the switch turns alerts off for this device', () async {
      final alerts = build();
      await alerts.start();

      await alerts.setEnabled(false);

      expect(stored.enabled, isFalse);
      expect(pending, isEmpty);
      expect(alerts.phoneAlerts, CalendarPhoneAlerts.switchedOff);

      await alerts.setEnabled(true);
      expect(stored.enabled, isTrue);
      expect(titles(), ['Dentist · 3:00 PM']);
    });

    test('a phone that refused alerts schedules nothing', () async {
      allowed = false;
      stored = (enabled: true, asked: true, ids: const []);
      final alerts = build();
      await alerts.start();

      expect(pending, isEmpty);
      expect(alerts.phoneAlerts, CalendarPhoneAlerts.blocked);
      expect(alerts.isBlocked, isTrue);
      expect(alerts.shouldAsk, isFalse);
    });

    test('asks once a reminder is saved, and schedules once allowed', () async {
      allowed = false;
      final alerts = build();
      await alerts.start();

      expect(alerts.shouldAsk, isTrue);
      expect(alerts.phoneAlerts, CalendarPhoneAlerts.on);
      expect(pending, isEmpty);

      expect(await alerts.requestPermission(), isTrue);

      expect(asks, 1);
      expect(stored.asked, isTrue);
      expect(alerts.shouldAsk, isFalse);
      expect(titles(), ['Dentist · 3:00 PM']);
    });

    test('a refusal shows the reminder row how to turn alerts on', () async {
      allowed = false;
      allowAfterAsking = false;
      final alerts = build();
      await alerts.start();

      expect(await alerts.requestPermission(), isFalse);

      expect(alerts.phoneAlerts, CalendarPhoneAlerts.blocked);
      expect(pending, isEmpty);
    });

    test('resyncs when active host changes', () async {
      final alerts = build();
      await alerts.start();
      expect(listCalls, 1);

      served = [_timed(2, DateTime(2026, 12, 16, 17), title: 'Other Quark')];
      activeHost.value = 'https://other.local';
      await pumpEventQueue();
      expect(listCalls, 2);
      expect(titles(), ['Other Quark · 5:00 PM']);
    });

    test('does nothing where there are no phone alerts', () async {
      final alerts = build(supported: false);
      await alerts.start();
      await alerts.sync();

      expect(listCalls, 0);
      expect(stored, CalendarAlertsPrefs.initial);
      expect(alerts.phoneAlerts, CalendarPhoneAlerts.elsewhere);
      expect(alerts.shouldAsk, isFalse);
    });

    test(
      'pauses duplicate local alerts while phone calendar sync is enabled and healthy, and resumes immediately when off or unhealthy (#5485)',
      () async {
        final alerts = build();
        await alerts.start();
        expect(titles(), ['Dentist · 3:00 PM']);
        expect(alerts.pausedForPhoneSync, isFalse);

        // Phone calendar sync becomes active and healthy -> local alerts pause!
        phoneSyncHealthy = true;
        phoneSyncNotifier.value = true;
        await pumpEventQueue();

        expect(alerts.pausedForPhoneSync, isTrue);
        expect(pending, isEmpty);
        expect(stored.ids, isEmpty);

        // Phone calendar sync becomes unhealthy (e.g. permission revoked or
        // turned off) -> local alerts resume immediately!
        phoneSyncHealthy = false;
        phoneSyncNotifier.value = false;
        await pumpEventQueue();

        expect(alerts.pausedForPhoneSync, isFalse);
        expect(titles(), ['Dentist · 3:00 PM']);
      },
    );
  });
}
