import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:quark/models/calendar_event.dart';
import 'package:quark/models/calendar_move.dart';
import 'package:quark/services/calendar_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/fake_quark_http.dart';

/// The calendar routes and the event's wire shape (#1147).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  useFakeQuark();

  const vet = {
    'id': 14,
    'calendarId': 1,
    'title': 'Vet',
    'notes': '',
    'location': 'Riverside',
    'start': '2026-09-29T23:00:00Z',
    'end': '2026-09-29T23:45:00Z',
    'allDay': false,
    'timeZone': 'America/Los_Angeles',
    'repeat': 'weekly',
    'reminderMinutes': 30,
    'colorIndex': 2,
    'owner': 'maya',
    'mine': true,
  };

  test('lists a range as UTC and reads the events', () async {
    answer(200, {
      'events': [vet],
    });

    final events = await CalendarService.listEvents(
      DateTime.utc(2026, 9, 27, 7),
      DateTime.utc(2026, 10, 4, 7),
    );

    final url = requests.single.url;
    expect(url.path, '/api/v0/calendar/events');
    expect(url.queryParameters['from'], '2026-09-27T07:00:00.000Z');
    expect(url.queryParameters['to'], '2026-10-04T07:00:00.000Z');
    final event = events.single;
    expect(event.id, 14);
    expect(event.repeat, CalendarRepeat.weekly);
    expect(event.reminderMinutes, 30);
    expect(event.start, DateTime.utc(2026, 9, 29, 23));
    expect(event.localStart, DateTime.utc(2026, 9, 29, 23).toLocal());
    expect(event.owner, 'maya');
    expect(event.mine, isTrue);
  });

  test('an event from before owners were recorded has none', () {
    final old = CalendarEvent.fromJson(
      {...vet}
        ..remove('owner')
        ..remove('mine'),
    );
    expect(old.owner, '');
    expect(old.mine, isFalse);
  });

  test('an all-day event reads as local dates', () {
    final rent = CalendarEvent.fromJson({
      ...vet,
      'allDay': true,
      'start': '2026-10-01T00:00:00Z',
      'end': '2026-10-02T00:00:00Z',
      'repeat': 'monthly',
    });
    expect(rent.localStart, DateTime(2026, 10, 1));
    expect(rent.localEnd, DateTime(2026, 10, 2));
    expect(rent.toDraft().lastDate, DateTime(2026, 10, 1));
  });

  test('a series reads its last date, or none for forever (#2524)', () {
    expect(CalendarEvent.fromJson(vet).repeatUntil, isNull);
    final ending = CalendarEvent.fromJson({
      ...vet,
      'repeatUntil': '2026-12-31T00:00:00Z',
    });
    expect(ending.repeatUntil, DateTime.utc(2026, 12, 31));
    // The date is the same wherever it is read.
    expect(ending.toDraft().repeatUntil, DateTime(2026, 12, 31));
  });

  test('sends a repeating draft\'s last date as midnight UTC', () async {
    answer(201, vet);
    final start = DateTime(2026, 9, 29, 16);
    final weekly = CalendarEventDraft(
      title: 'Vet',
      start: start,
      end: start.add(const Duration(minutes: 45)),
      repeat: CalendarRepeat.weekly,
      repeatUntil: DateTime(2026, 12, 31),
    );

    await CalendarService.saveEvent(weekly);
    var body = jsonDecode(requests.last.body) as Map<String, dynamic>;
    expect(body['repeatUntil'], '2026-12-31T00:00:00.000Z');

    // A draft that stopped repeating sends no end, whatever it kept.
    await CalendarService.saveEvent(
      weekly.copyWith(repeat: CalendarRepeat.none),
    );
    body = jsonDecode(requests.last.body) as Map<String, dynamic>;
    expect(body.containsKey('repeatUntil'), isTrue);
    expect(body['repeatUntil'], isNull);
  });

  test('an unknown repeat reads as none', () {
    expect(CalendarEvent.repeatFromWire('yearly'), CalendarRepeat.none);
  });

  test('creates with POST, sending local times as UTC', () async {
    answer(201, vet);
    final start = DateTime(2026, 9, 29, 16);

    await CalendarService.saveEvent(
      CalendarEventDraft(
        title: '  Vet ',
        start: start,
        end: start.add(const Duration(minutes: 45)),
        repeat: CalendarRepeat.weekly,
        reminderMinutes: 30,
        colorIndex: 2,
      ),
    );

    final request = requests.single;
    expect(request.method, 'POST');
    expect(request.url.path, '/api/v0/calendar/events');
    final body = jsonDecode(request.body) as Map<String, dynamic>;
    expect(body['title'], 'Vet');
    expect(body['start'], start.toUtc().toIso8601String());
    expect(body['repeat'], 'weekly');
    expect(body['reminderMinutes'], 30);
    expect(body['colorIndex'], 2);
  });

  // #3732: a phone's event carries the zone the phone reports.
  test('sends the zone a phone reports', () async {
    const channel = MethodChannel('org.autobutler.quark/time_zone');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    messenger.setMockMethodCallHandler(
      channel,
      (_) async => 'America/Los_Angeles',
    );
    addTearDown(() {
      debugDefaultTargetPlatformOverride = null;
      messenger.setMockMethodCallHandler(channel, null);
    });
    answer(201, vet);
    final start = DateTime(2026, 9, 29, 18);

    await CalendarService.saveEvent(
      CalendarEventDraft(
        title: 'Practice',
        start: start,
        end: start.add(const Duration(hours: 1)),
        repeat: CalendarRepeat.weekly,
      ),
    );

    final body = jsonDecode(requests.single.body) as Map<String, dynamic>;
    expect(body['timeZone'], 'America/Los_Angeles');
  });

  test('updates with PUT, sending all-day dates as midnight UTC', () async {
    answer(200, vet);

    await CalendarService.saveEvent(
      CalendarEventDraft.allDayOn(DateTime(2026, 10, 1)),
      id: 14,
    );

    final request = requests.single;
    expect(request.method, 'PUT');
    expect(request.url.path, '/api/v0/calendar/events/14');
    final body = jsonDecode(request.body) as Map<String, dynamic>;
    expect(body['allDay'], isTrue);
    expect(body['start'], '2026-10-01T00:00:00.000Z');
    expect(body['end'], '2026-10-02T00:00:00.000Z');
    expect(body['reminderMinutes'], isNull);
  });

  test('sends the starts a series skips', () async {
    answer(200, vet);
    final start = DateTime(2026, 9, 29, 16);
    final skipped = DateTime(2026, 10, 6, 16);

    await CalendarService.saveEvent(
      CalendarEventDraft(
        title: 'Vet',
        start: start,
        end: start.add(const Duration(minutes: 45)),
        repeat: CalendarRepeat.weekly,
      ),
      id: 14,
      excludedStarts: [skipped],
    );

    final body = jsonDecode(requests.single.body) as Map<String, dynamic>;
    expect(body['excludedStarts'], [skipped.toUtc().toIso8601String()]);
  });

  test('moves an occurrence with POST', () async {
    answer(200, {'series': vet, 'created': vet});
    final from = DateTime(2026, 10, 6, 16);
    final to = DateTime(2026, 10, 7, 17);

    final moved = await CalendarService.moveEvent(
      id: 14,
      scope: CalendarMoveScope.following,
      occurrenceStart: from,
      start: to,
      end: to.add(const Duration(minutes: 45)),
    );

    final request = requests.single;
    expect(request.method, 'POST');
    expect(request.url.path, '/api/v0/calendar/events/14/move');
    final body = jsonDecode(request.body) as Map<String, dynamic>;
    expect(body['scope'], 'following');
    expect(body['occurrenceStart'], from.toUtc().toIso8601String());
    expect(body['start'], to.toUtc().toIso8601String());
    expect(moved.series.id, 14);
    expect(moved.created?.id, 14);
  });

  test('reads the starts a series skips', () {
    final event = CalendarEvent.fromJson({
      ...vet,
      'excludedStarts': ['2026-10-06T23:00:00Z'],
    });
    expect(event.excludedStarts, [DateTime.utc(2026, 10, 6, 23)]);
  });

  test('deletes by id', () async {
    answer(204, null);
    await CalendarService.deleteEvent(14);
    expect(requests.single.method, 'DELETE');
    expect(requests.single.url.path, '/api/v0/calendar/events/14');
  });

  test('reads the calendar link without the link itself (#4872)', () async {
    answer(200, {
      'enabled': true,
      'createdAt': '2026-12-14T09:00:00Z',
      'lastUsedAt': '2026-12-15T07:00:00Z',
      'changed': false,
    });
    final link = await CalendarService.calendarLink();
    expect(link.enabled, isTrue);
    expect(link.url, isNull);
    expect(link.lastUsedAt, DateTime.utc(2026, 12, 15, 7));
    expect(requests.single.method, 'GET');
    expect(requests.single.url.path, '/api/v0/calendar/ical/link');
  });

  test('makes a calendar link and reads it the one time it is shown', () async {
    const url = 'https://quark.local/api/v0/calendar/ical?calendarKey=a.b';
    answer(201, {'enabled': true, 'url': url, 'changed': false});
    final link = await CalendarService.makeCalendarLink();
    expect(link.url, url);
    expect(link.lastUsedAt, isNull);
    expect(requests.single.method, 'POST');
    expect(requests.single.url.path, '/api/v0/calendar/ical/link');
  });

  test('turns the calendar link off', () async {
    answer(204, null);
    await CalendarService.turnOffCalendarLink();
    expect(requests.single.method, 'DELETE');
    expect(requests.single.url.path, '/api/v0/calendar/ical/link');
  });

  test('downloads the calendar as the feed itself (#1151)', () async {
    answerWith(
      (_) async => http.Response('BEGIN:VCALENDAR\r\nEND:VCALENDAR\r\n', 200),
    );
    final bytes = await CalendarService.downloadICal();
    expect(utf8.decode(bytes), startsWith('BEGIN:VCALENDAR'));
    expect(requests.single.url.path, '/api/v0/calendar/ical');
  });

  test('imports an .ics file as its raw bytes (#1151)', () async {
    answer(200, {
      'imported': 3,
      'updated': 2,
      'unchanged': 40,
      'removed': 1,
      'skipped': 1,
    });
    final result = await CalendarService.importICal(
      Uint8List.fromList(utf8.encode('BEGIN:VCALENDAR')),
    );
    expect(result, (
      imported: 3,
      updated: 2,
      unchanged: 40,
      removed: 1,
      skipped: 1,
    ));
    final request = requests.single;
    expect(request.method, 'POST');
    expect(request.url.path, '/api/v0/calendar/ical');
    expect(request.headers['Content-Type'], startsWith('text/calendar'));
    expect(request.body, 'BEGIN:VCALENDAR');
  });

  test(
    "an import refused as not iCalendar says so in the Quark's words",
    () async {
      answer(400, {'error': 'not an iCalendar file'});
      await expectLater(
        CalendarService.importICal(Uint8List(0)),
        throwsA(
          isA<MessageException>().having(
            (e) => e.message,
            'message',
            'not an iCalendar file',
          ),
        ),
      );
    },
  );

  test('a refusal throws ApiException', () async {
    answer(400, {'error': 'invalid event: a title is required'});
    await expectLater(
      CalendarService.saveEvent(CalendarEventDraft.at(DateTime(2026, 9, 29))),
      throwsA(isA<ApiException>()),
    );
    answer(500, null);
    await expectLater(
      CalendarService.listEvents(DateTime(2026), DateTime(2026, 2)),
      throwsA(isA<ApiException>()),
    );
  });
}
