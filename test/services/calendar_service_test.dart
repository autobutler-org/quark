import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:quark/models/calendar_event.dart';
import 'package:quark/models/calendar_move.dart';
import 'package:quark/models/calendar_sync_delta.dart';
import 'package:quark/models/ical_import_result.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/calendar_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/fake_quark_http.dart';
import '../support/platform_channels.dart';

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

  test('reads one event, and says when it is gone (#5639)', () async {
    answer(200, vet);
    final event = await CalendarService.getEvent(14);
    expect(requests.single.url.path, '$apiBasePath/calendar/events/14');
    expect(event.title, 'Vet');

    answer(404, {'error': 'not found'});
    await expectLater(
      CalendarService.getEvent(14),
      throwsA(isA<ApiException>().having((e) => e.statusCode, 'status', 404)),
    );
  });

  test('lists a range as UTC and reads the events', () async {
    answer(200, {
      'events': [vet],
    });

    final events = await CalendarService.listEvents(
      DateTime.utc(2026, 9, 27, 7),
      DateTime.utc(2026, 10, 4, 7),
    );

    final url = requests.single.url;
    expect(url.path, '$apiBasePath/calendar/events');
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

  // #4838: an Automatic event follows its people. The color it comes with
  // is the one it is drawn in, null for the household's, and it opens on
  // Automatic and saves as Automatic.
  test('an Automatic event opens and saves as Automatic', () async {
    final automatic = CalendarEvent.fromJson({
      ...vet,
      'colorIndex': 3,
      'autoColor': true,
    });
    expect(automatic.colorIndex, 3);
    expect(automatic.toDraft().colorIndex, isNull);
    expect(
      CalendarEvent.requestBody(automatic.toDraft()),
      containsPair('colorIndex', null),
    );
    final shared = CalendarEvent.fromJson({
      ...vet,
      'colorIndex': null,
      'autoColor': true,
    });
    expect(shared.colorIndex, isNull);
    final picked = CalendarEvent.fromJson(vet);
    expect(picked.autoColor, isFalse);
    expect(picked.toDraft().colorIndex, 2);
  });

  // #4835: who an event is for comes in, opens in the form and goes back.
  test('reads and saves who an event is for', () {
    final practice = CalendarEvent.fromJson({
      ...vet,
      'people': ['sam', 'lee'],
      'household': false,
      'forMe': false,
    });
    expect(practice.people, ['sam', 'lee']);
    expect(practice.forMe, isFalse);
    expect(practice.whose, ['sam', 'lee']);
    expect(practice.isFor('lee'), isTrue);
    expect(practice.isFor('maya'), isFalse);
    final body = CalendarEvent.requestBody(practice.toDraft());
    expect(body['people'], ['sam', 'lee']);
    expect(body['household'], isFalse);

    final dinner = CalendarEvent.fromJson({
      ...vet,
      'people': <String>[],
      'household': true,
      'forMe': true,
    });
    expect(dinner.whose, isEmpty);
    expect(dinner.isFor('anyone'), isTrue);
    expect(CalendarEvent.requestBody(dinner.toDraft()), {
      ...CalendarEvent.requestBody(dinner.toDraft()),
      'people': <String>[],
      'household': true,
    });

    // Naming nobody, it is its creator's, and says so when saved back.
    final mine = CalendarEvent.fromJson(vet);
    expect(mine.whose, ['maya']);
    expect(mine.forMe, isTrue);
    expect(mine.toDraft().people, ['maya']);
  });

  test('lists the people with their calendar colors', () async {
    answer(200, {
      'people': [
        {
          'id': 1,
          'username': 'maya',
          'colorIndex': 0,
          'colorChosen': true,
          'avatarUpdatedAt': 1700000000000,
        },
        {'id': 2, 'username': 'sam', 'colorIndex': 1, 'colorChosen': false},
      ],
    });
    final people = await CalendarService.listPeople();
    expect(requests.single.url.path, '$apiBasePath/calendar/people');
    expect(
      [for (final p in people) (p.username, p.colorIndex)],
      [('maya', 0), ('sam', 1)],
    );
    expect(people.first.colorChosen, isTrue);
    expect(people.first.avatarUpdatedAt, 1700000000000);
    expect(people.last.avatarUpdatedAt, isNull);
  });

  test('sets a person\'s calendar color', () async {
    answer(200, {
      'id': 2,
      'username': 'sam',
      'colorIndex': 4,
      'colorChosen': true,
    });
    final sam = await CalendarService.setPersonColor('sam', 4);
    final request = requests.single;
    expect(request.method, 'PUT');
    expect(request.url.path, '$apiBasePath/calendar/people/sam/color');
    expect(jsonDecode(request.body), {'colorIndex': 4});
    expect(sam.colorIndex, 4);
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

  test(
    'reads yearly, every-N, weekday and positional monthly repeats (#4815)',
    () {
      expect(CalendarEvent.repeatFromWire('yearly'), CalendarRepeat.yearly);
      expect(CalendarEvent.repeatFromWire('hourly'), CalendarRepeat.unknown);

      final biweekly = CalendarEvent.fromJson({
        ...vet,
        'repeat': 'weekly',
        'repeatInterval': 2,
        'repeatWeekdays': ['thu', 'tue'],
      });
      expect(biweekly.repeat, CalendarRepeat.weekly);
      expect(biweekly.repeatInterval, 2);
      expect(biweekly.repeatWeekdays, [DateTime.tuesday, DateTime.thursday]);
      final biweeklyBody = CalendarEvent.requestBody(biweekly.toDraft());
      expect(biweeklyBody['repeat'], 'weekly');
      expect(biweeklyBody['repeatInterval'], 2);
      expect(biweeklyBody['repeatWeekdays'], ['tue', 'thu']);
      expect(biweeklyBody.containsKey('repeatMonthlyBy'), isFalse);

      final positional = CalendarEvent.fromJson({
        ...vet,
        'repeat': 'monthly',
        'repeatInterval': 3,
        'repeatMonthlyBy': 'last_weekday',
      });
      expect(positional.repeat, CalendarRepeat.monthly);
      expect(positional.repeatInterval, 3);
      expect(positional.repeatMonthlyBy, CalendarMonthlyBy.lastWeekday);
      final positionalBody = CalendarEvent.requestBody(positional.toDraft());
      expect(positionalBody['repeat'], 'monthly');
      expect(positionalBody['repeatInterval'], 3);
      expect(positionalBody['repeatMonthlyBy'], 'last_weekday');
      expect(positionalBody.containsKey('repeatWeekdays'), isFalse);

      // Unknown repeat forms read as unknown and refuse serialization so their
      // schedule is never silently dropped.
      for (final raw in [
        {...vet, 'repeat': 'hourly'},
        {...vet, 'repeat': 'daily', 'repeatInterval': 120},
        {
          ...vet,
          'repeat': 'weekly',
          'repeatWeekdays': ['mon', 'holiday'],
        },
        {...vet, 'repeat': 'monthly', 'repeatMonthlyBy': 'business_day'},
      ]) {
        final event = CalendarEvent.fromJson(raw);
        expect(event.repeat, CalendarRepeat.unknown);
        expect(event.toDraft().hasUnknownRepeat, isTrue);
        expect(
          () => CalendarEvent.requestBody(event.toDraft()),
          throwsStateError,
        );
      }
    },
  );

  test(
    'round-trips birthday and anniversary kind and sentinel year (#4820)',
    () {
      final birthday = CalendarEvent.fromJson({
        ...vet,
        'title': "Ada's birthday",
        'start': '2018-05-10T00:00:00Z',
        'end': '2018-05-11T00:00:00Z',
        'allDay': true,
        'repeat': 'yearly',
        'reminderMinutes': -540,
        'kind': 'birthday',
      });
      expect(birthday.kind, CalendarEventKind.birthday);
      final birthdayDraft = birthday.toDraft();
      expect(birthdayDraft.kind, CalendarEventKind.birthday);
      expect(birthdayDraft.title, 'Ada');
      expect(birthdayDraft.occasionYear, '2018');
      final birthdayBody = CalendarEvent.requestBody(birthdayDraft);
      expect(birthdayBody['title'], "Ada's birthday");
      expect(birthdayBody['kind'], 'birthday');
      expect(birthdayBody['start'], '2018-05-10T00:00:00.000Z');
      expect(birthdayBody['end'], '2018-05-11T00:00:00.000Z');
      expect(birthdayBody['allDay'], isTrue);
      expect(birthdayBody['repeat'], 'yearly');
      expect(birthdayBody['reminderMinutes'], -540);

      // Omitted birth year round-trips through sentinel year 1604 as blank text.
      final noYear = CalendarEvent.fromJson({
        ...vet,
        'title': "Sam and Lee's anniversary",
        'start': '1604-02-29T00:00:00Z',
        'end': '1604-03-01T00:00:00Z',
        'allDay': true,
        'repeat': 'yearly',
        'kind': 'anniversary',
      });
      final noYearDraft = noYear.toDraft();
      expect(noYearDraft.title, 'Sam and Lee');
      expect(noYearDraft.occasionYear, '');
      expect(noYearDraft.start, DateTime(CalendarEventKind.noYear, 2, 29));
      final noYearBody = CalendarEvent.requestBody(noYearDraft);
      expect(noYearBody['title'], "Sam and Lee's anniversary");
      expect(noYearBody['kind'], 'anniversary');
      expect(noYearBody['start'], '1604-02-29T00:00:00.000Z');
      expect(noYearBody['end'], '1604-03-01T00:00:00.000Z');

      // Ordinary event omits kind.
      final ordinary = CalendarEvent.fromJson(vet);
      expect(ordinary.kind, CalendarEventKind.event);
      expect(
        CalendarEvent.requestBody(ordinary.toDraft()).containsKey('kind'),
        isFalse,
      );
    },
  );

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
    expect(request.url.path, '$apiBasePath/calendar/events');
    final body = jsonDecode(request.body) as Map<String, dynamic>;
    expect(body['title'], 'Vet');
    expect(body['start'], start.toUtc().toIso8601String());
    expect(body['repeat'], 'weekly');
    expect(body['reminderMinutes'], 30);
    expect(body['colorIndex'], 2);
  });

  // #3732: a phone's event carries the zone the phone reports.
  test('sends the zone a phone reports', () async {
    mockTimeZone(zone: 'America/Los_Angeles', platform: TargetPlatform.iOS);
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
    expect(request.url.path, '$apiBasePath/calendar/events/14');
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
    expect(request.url.path, '$apiBasePath/calendar/events/14/move');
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
    expect(requests.single.url.path, '$apiBasePath/calendar/events/14');
  });

  group('scoped occurrence update and delete (#4816, #4818)', () {
    test('updates an occurrence with PUT and query parameters', () async {
      answer(200, {
        'series': vet,
        'created': {...vet, 'id': 99},
      });
      final occurrence = DateTime(2026, 10, 6, 16);
      final draft = CalendarEventDraft(
        title: 'Special Vet',
        start: DateTime(2026, 10, 6, 17),
        end: DateTime(2026, 10, 6, 18),
        repeat: CalendarRepeat.weekly,
      );

      final result = await CalendarService.updateEventOccurrence(
        id: 14,
        scope: CalendarSeriesScope.one,
        occurrenceStart: occurrence,
        draft: draft,
      );

      final request = requests.single;
      expect(request.method, 'PUT');
      expect(request.url.path, '$apiBasePath/calendar/events/14/occurrence');
      expect(request.url.queryParameters['scope'], 'one');
      expect(
        request.url.queryParameters['occurrenceStart'],
        occurrence.toUtc().toIso8601String(),
      );
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      expect(body['title'], 'Special Vet');
      expect(result.series?.id, 14);
      expect(result.created?.id, 99);
    });

    test('encodes all-day occurrenceStart as midnight UTC', () async {
      answer(200, {'series': vet});

      await CalendarService.updateEventOccurrence(
        id: 14,
        scope: CalendarSeriesScope.following,
        occurrenceStart: DateTime(2026, 10, 8),
        occurrenceAllDay: true,
        draft: CalendarEventDraft.allDayOn(
          DateTime(2026, 10, 8),
        ).copyWith(title: 'Holiday', repeat: CalendarRepeat.weekly),
      );

      expect(
        requests.single.url.queryParameters['occurrenceStart'],
        '2026-10-08T00:00:00.000Z',
      );
    });

    test('deletes an occurrence with DELETE and parses empty body', () async {
      answer(200, <String, dynamic>{});
      final occurrence = DateTime(2026, 10, 6, 16);

      final result = await CalendarService.deleteEventOccurrence(
        id: 14,
        scope: CalendarSeriesScope.all,
        occurrenceStart: occurrence,
      );

      final request = requests.single;
      expect(request.method, 'DELETE');
      expect(request.url.path, '$apiBasePath/calendar/events/14/occurrence');
      expect(request.url.queryParameters['scope'], 'all');
      expect(
        request.url.queryParameters['occurrenceStart'],
        occurrence.toUtc().toIso8601String(),
      );
      expect(result.series, isNull);
      expect(result.created, isNull);
    });

    test('deletes an all-day occurrence with midnight UTC start', () async {
      answer(200, {'series': vet});

      final result = await CalendarService.deleteEventOccurrence(
        id: 14,
        scope: CalendarSeriesScope.one,
        occurrenceStart: DateTime(2026, 10, 8),
        occurrenceAllDay: true,
      );

      expect(
        requests.single.url.queryParameters['occurrenceStart'],
        '2026-10-08T00:00:00.000Z',
      );
      expect(result.series?.id, 14);
    });

    test('throws ApiException on non-200 scoped update or delete', () async {
      answer(500, {'error': 'boom'});
      await expectLater(
        CalendarService.updateEventOccurrence(
          id: 14,
          scope: CalendarSeriesScope.one,
          occurrenceStart: DateTime(2026, 10, 6, 16),
          draft: CalendarEventDraft.at(
            DateTime(2026, 10, 6, 16),
          ).copyWith(title: 'Vet'),
        ),
        throwsA(isA<ApiException>()),
      );

      answer(403, {'error': 'read-only'});
      await expectLater(
        CalendarService.deleteEventOccurrence(
          id: 14,
          scope: CalendarSeriesScope.one,
          occurrenceStart: DateTime(2026, 10, 6, 16),
        ),
        throwsA(isA<ApiException>()),
      );
    });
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
    expect(requests.single.url.path, '$apiBasePath/calendar/ical/link');
  });

  test('makes a calendar link and reads it the one time it is shown', () async {
    const url = 'https://quark.local$apiBasePath/calendar/ical?calendarKey=a.b';
    answer(201, {'enabled': true, 'url': url, 'changed': false});
    final link = await CalendarService.makeCalendarLink();
    expect(link.url, url);
    expect(link.lastUsedAt, isNull);
    expect(requests.single.method, 'POST');
    expect(requests.single.url.path, '$apiBasePath/calendar/ical/link');
  });

  test('turns the calendar link off', () async {
    answer(204, null);
    await CalendarService.turnOffCalendarLink();
    expect(requests.single.method, 'DELETE');
    expect(requests.single.url.path, '$apiBasePath/calendar/ical/link');
  });

  test('downloads the calendar as the feed itself (#1151)', () async {
    answerWith(
      (_) async => http.Response('BEGIN:VCALENDAR\r\nEND:VCALENDAR\r\n', 200),
    );
    final bytes = await CalendarService.downloadICal();
    expect(utf8.decode(bytes), startsWith('BEGIN:VCALENDAR'));
    expect(requests.single.url.path, '$apiBasePath/calendar/ical');
  });

  test('imports an .ics file as its raw bytes (#1151)', () async {
    answer(200, {
      'imported': 3,
      'updated': 2,
      'unchanged': 40,
      'removed': 1,
      'skipped': 4,
      'skippedBy': {'repeat': 2, 'cancelled': 1, 'unreadable': 1},
      'leftOut': [
        {
          'reason': 'repeat',
          'title': 'Birthday',
          'start': '2026-10-15T00:00:00Z',
          'allDay': true,
        },
        {'reason': 'unreadable', 'title': 'No start', 'allDay': false},
        {'reason': 'from-a-newer-quark', 'title': 'Unknown'},
      ],
    });
    final result = await CalendarService.importICal(
      Uint8List.fromList(utf8.encode('BEGIN:VCALENDAR')),
    );
    expect(
      [result.imported, result.updated, result.unchanged, result.removed],
      [3, 2, 40, 1],
    );
    expect(result.skippedBy, {
      ICalSkipReason.repeat: 2,
      ICalSkipReason.cancelled: 1,
      ICalSkipReason.unreadable: 1,
    });
    expect(result.leftOut.map((e) => (e.reason, e.title, e.start, e.allDay)), [
      (ICalSkipReason.repeat, 'Birthday', DateTime.utc(2026, 10, 15), true),
      (ICalSkipReason.unreadable, 'No start', null, false),
    ]);
    final request = requests.single;
    expect(request.method, 'POST');
    expect(request.url.path, '$apiBasePath/calendar/ical');
    expect(request.headers['Content-Type'], startsWith('text/calendar'));
    expect(request.body, 'BEGIN:VCALENDAR');
  });

  test('reads an older Quark\'s skipped total as unreadable (#4880)', () async {
    answer(200, {'imported': 1, 'skipped': 2});
    final result = await CalendarService.importICal(Uint8List(0));
    expect(result.skipped(ICalSkipReason.unreadable), 2);
    expect(result.leftOut, isEmpty);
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

  group('followed calendars (#4885)', () {
    test('an event says which calendar it is from and whether it is '
        'read-only', () {
      final followed = CalendarEvent.fromJson({
        ...vet,
        'calendarId': 3,
        'readOnly': true,
      });
      expect(followed.calendarId, 3);
      expect(followed.readOnly, isTrue);
      final own = CalendarEvent.fromJson(vet);
      expect(own.calendarId, 1);
      expect(own.readOnly, isFalse);
    });

    test('lists them, with when each was read and whether it failed', () async {
      answer(200, {
        'calendars': [
          {
            'id': 3,
            'name': 'School terms',
            'colorIndex': 2,
            'addedBy': 'maya',
            'mine': true,
            'lastFetchedAt': '2026-10-08T12:00:00Z',
            'lastError': '',
          },
          {
            'id': 4,
            'name': 'Swim club',
            'colorIndex': 0,
            'lastFetchedAt': null,
            'lastError': 'could not read that calendar',
          },
        ],
      });
      final calendars = await CalendarService.listFollowed();
      expect(requests.single.url.path, '$apiBasePath/calendar/followed');
      expect(calendars.map((c) => (c.id, c.name, c.failing)), [
        (3, 'School terms', false),
        (4, 'Swim club', true),
      ]);
      expect(
        calendars.first.lastFetchedAt,
        DateTime.utc(2026, 10, 8, 12).toLocal(),
      );
      expect(calendars.last.lastFetchedAt, isNull);
    });

    test('follows with the link and the name', () async {
      answer(201, {'id': 3, 'name': 'School terms', 'colorIndex': 0});
      final added = await CalendarService.follow(
        'https://school.example/terms',
        'School terms',
      );
      expect(added.id, 3);
      final request = requests.single;
      expect(request.method, 'POST');
      expect(request.url.path, '$apiBasePath/calendar/followed');
      expect(jsonDecode(request.body), {
        'url': 'https://school.example/terms',
        'name': 'School terms',
        'colorIndex': 0,
      });
    });

    for (final (status, text, reason) in [
      (400, 'that address is not a calendar', FollowRefusal.notACalendar),
      (400, 'could not read that calendar', FollowRefusal.unreachable),
      (
        400,
        "the calendar's server answered HTTP 404",
        FollowRefusal.unreachable,
      ),
      (400, 'that address could not be resolved', FollowRefusal.unreachable),
      (400, 'that address is not allowed', FollowRefusal.homeNetwork),
      (
        400,
        'that address is not a valid http or https url',
        FollowRefusal.notALink,
      ),
      (400, 'the calendar is larger than 8 MiB', FollowRefusal.tooLarge),
      (409, 'that calendar is already followed', FollowRefusal.alreadyFollowed),
      (409, 'you can follow at most 20 calendars', FollowRefusal.tooMany),
    ]) {
      test('a follow refused with "$text" is ${reason.name}', () async {
        answer(status, {'error': text});
        await expectLater(
          CalendarService.follow('https://example.com/cal', ''),
          throwsA(
            isA<FollowCalendarRefused>().having(
              (e) => e.reason,
              'reason',
              reason,
            ),
          ),
        );
      });
    }

    test('a refusal with no words of its own is the status', () async {
      answer(400, {'error': 'something new'});
      await expectLater(
        CalendarService.follow('https://example.com/cal', ''),
        throwsA(isNot(isA<FollowCalendarRefused>())),
      );
    });

    test(
      'renames and recolors with PATCH, sending only what changes',
      () async {
        answer(200, {'id': 3, 'name': 'Terms', 'colorIndex': 2});
        await CalendarService.updateFollowed(3, name: 'Terms');
        expect(requests.single.method, 'PATCH');
        expect(requests.single.url.path, '$apiBasePath/calendar/followed/3');
        expect(jsonDecode(requests.single.body), {'name': 'Terms'});

        requests.clear();
        answer(200, {'id': 3, 'name': 'Terms', 'colorIndex': 4});
        await CalendarService.updateFollowed(3, colorIndex: 4);
        expect(jsonDecode(requests.single.body), {'colorIndex': 4});
      },
    );

    test('stops following with DELETE', () async {
      answer(204, null);
      await CalendarService.unfollow(3);
      expect(requests.single.method, 'DELETE');
      expect(requests.single.url.path, '$apiBasePath/calendar/followed/3');
    });
  });

  group('recently deleted and restore (#4828)', () {
    test('lists soft-deleted events with deletedAt and deletedBy', () async {
      answer(200, {
        'events': [
          {...vet, 'deletedAt': '2026-10-08T12:00:00Z', 'deletedBy': 'sam'},
        ],
      });
      final deleted = await CalendarService.listDeletedEvents();
      expect(requests.single.method, 'GET');
      expect(requests.single.url.path, '$apiBasePath/calendar/events/deleted');
      expect(deleted, hasLength(1));
      expect(deleted.single.event.id, 14);
      expect(deleted.single.event.title, 'Vet');
      expect(deleted.single.deletedBy, 'sam');
      expect(deleted.single.deletedAt, DateTime.utc(2026, 10, 8, 12));
    });

    test('restores a deleted event with POST', () async {
      answer(200, vet);
      final restored = await CalendarService.restoreEvent(14);
      expect(requests.single.method, 'POST');
      expect(
        requests.single.url.path,
        '$apiBasePath/calendar/events/14/restore',
      );
      expect(restored.id, 14);
      expect(restored.title, 'Vet');
    });

    test(
      'throws ApiException on non-200 listDeletedEvents or restoreEvent',
      () async {
        answer(500, null);
        await expectLater(
          CalendarService.listDeletedEvents(),
          throwsA(isA<ApiException>()),
        );
        answer(404, {'error': 'event not found'});
        await expectLater(
          CalendarService.restoreEvent(99),
          throwsA(isA<ApiException>()),
        );
      },
    );
  });

  group('calendar search (#4825)', () {
    test('sends trimmed q and parses results with repeating bounds', () async {
      answer(200, {
        'results': [
          {
            'event': vet,
            'nextOccurrence': '2026-10-06T23:00:00Z',
            'previousOccurrence': '2026-09-29T23:00:00Z',
          },
        ],
      });

      final results = await CalendarService.searchEvents('  vet  ');

      expect(requests.single.method, 'GET');
      expect(requests.single.url.path, '$apiBasePath/calendar/events/search');
      expect(requests.single.url.queryParameters, {'q': 'vet'});
      expect(results, hasLength(1));
      expect(results.single.event.title, 'Vet');
      expect(results.single.nextOccurrence, DateTime.utc(2026, 10, 6, 23));
      expect(results.single.previousOccurrence, DateTime.utc(2026, 9, 29, 23));
    });

    test('throws ApiException on non-200 response', () async {
      answer(500, {'error': 'db error'});
      await expectLater(
        CalendarService.searchEvents('vet'),
        throwsA(
          isA<ApiException>().having((e) => e.statusCode, 'statusCode', 500),
        ),
      );
    });
  });

  group('phone calendar delta sync and optimistic concurrency (#5484)', () {
    test('fetches initial and incremental sync deltas', () async {
      answer(200, {
        'cursor': 'cur-1',
        'reset': false,
        'events': [
          {...vet, 'syncVersion': 7, 'updatedAt': '2026-10-10T15:30:00Z'},
        ],
        'removedIds': [4, 9],
      });

      final initial = await CalendarService.fetchSyncDelta(
        includeEveryone: true,
        includePrivate: false,
      );
      expect(requests.single.method, 'GET');
      expect(requests.single.url.path, '$apiBasePath/calendar/sync');
      expect(requests.single.url.queryParameters, {
        'includeEveryone': 'true',
        'includePrivate': 'false',
      });
      expect(initial.cursor, 'cur-1');
      expect(initial.reset, isFalse);
      expect(initial.events.single.syncVersion, 7);
      expect(
        initial.events.single.updatedAt,
        DateTime.utc(2026, 10, 10, 15, 30),
      );
      expect(initial.removedIds, [4, 9]);

      requests.clear();
      answer(200, {
        'cursor': 'cur-2',
        'reset': true,
        'events': <Object>[],
        'removedIds': <int>[],
      });
      final delta = await CalendarService.fetchSyncDelta(
        cursor: 'cur-1',
        includeEveryone: false,
        includePrivate: true,
      );
      expect(requests.single.url.queryParameters, {
        'cursor': 'cur-1',
        'includeEveryone': 'false',
        'includePrivate': 'true',
      });
      expect(delta.cursor, 'cur-2');
      expect(delta.reset, isTrue);

      requests.clear();
      answer(200, {'cursor': 'cur-3'});
      await CalendarService.fetchSyncDelta(sinceSyncVersion: 7);
      expect(requests.single.url.queryParameters['sinceSyncVersion'], '7');
    });

    test(
      'createEvent sends clientUid and accepts 200 deduplicated OK',
      () async {
        final draft = CalendarEventDraft.at(
          DateTime(2026, 10, 12, 9),
        ).copyWith(title: 'Checkup');

        answer(201, {...vet, 'id': 50, 'syncVersion': 11});
        final created = await CalendarService.createEvent(
          draft,
          clientUid: 'phone:uid-1',
        );
        expect(created.id, 50);
        expect(created.syncVersion, 11);
        final body1 = jsonDecode(requests.single.body) as Map<String, dynamic>;
        expect(body1['clientUid'], 'phone:uid-1');

        requests.clear();
        // Server returns 200 OK when deduplicating an existing clientUid.
        answer(200, {...vet, 'id': 50, 'syncVersion': 11});
        final deduped = await CalendarService.createEvent(
          draft,
          clientUid: 'phone:uid-1',
        );
        expect(deduped.id, 50);
      },
    );

    test(
      'updateEvent and deleteEvent throw CalendarSyncConflictException on 409',
      () async {
        final draft = CalendarEventDraft.at(
          DateTime(2026, 10, 12, 9),
        ).copyWith(title: 'Checkup');

        answer(409, {
          'error': 'event was changed since your last sync',
          'event': {...vet, 'id': 14, 'title': 'Server Vet', 'syncVersion': 22},
        });
        await expectLater(
          CalendarService.updateEvent(14, draft, expectedSyncVersion: 20),
          throwsA(
            isA<CalendarSyncConflictException>()
                .having((e) => e.serverSyncVersion, 'serverSyncVersion', 22)
                .having((e) => e.currentEvent?.title, 'title', 'Server Vet'),
          ),
        );
        final putBody =
            jsonDecode(requests.single.body) as Map<String, dynamic>;
        expect(putBody['expectedSyncVersion'], 20);

        requests.clear();
        answer(409, {
          'error': 'event was changed since your last sync',
          'event': {...vet, 'id': 14, 'syncVersion': 23},
        });
        await expectLater(
          CalendarService.deleteEvent(14, expectedSyncVersion: 20),
          throwsA(
            isA<CalendarSyncConflictException>().having(
              (e) => e.serverSyncVersion,
              'serverSyncVersion',
              23,
            ),
          ),
        );
        expect(
          requests.single.url.queryParameters['expectedSyncVersion'],
          '20',
        );

        requests.clear();
        answer(409, '');
        await expectLater(
          CalendarService.updateEventOccurrence(
            id: 14,
            scope: CalendarSeriesScope.one,
            occurrenceStart: DateTime(2026, 10, 6, 16),
            draft: draft,
            expectedSyncVersion: 20,
          ),
          throwsA(
            isA<CalendarSyncConflictException>().having(
              (e) => e.currentEvent,
              'currentEvent',
              isNull,
            ),
          ),
        );
      },
    );
  });
}
