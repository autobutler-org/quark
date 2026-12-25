import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/services/phone_calendar.dart';

/// What crosses to the phone's calendar and back (#4890).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('org.autobutler.quark/phone_calendar');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final calls = <MethodCall>[];
  Object? Function(MethodCall call) answer = (_) => null;

  setUp(() {
    calls.clear();
    answer = (_) => null;
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return answer(call);
    });
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
    debugDefaultTargetPlatformOverride = null;
  });

  test('desktop has no phone calendar', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    final calendar = PhoneCalendar.platform;

    expect(calendar.isSupported, isFalse);
    expect(await calendar.access(), PhoneCalendarAccess.denied);
    expect(await calendar.requestAccess(), PhoneCalendarAccess.denied);
    await expectLater(calendar.calendar('1'), throwsUnsupportedError);
    expect(calls, isEmpty);
  });

  test(
    'reads the access the phone names, and no access from anything else',
    () async {
      final calendar = PhoneCalendar.platform;
      expect(calendar.isSupported, isTrue);

      answer = (_) => 'writeOnly';
      expect(await calendar.access(), PhoneCalendarAccess.writeOnly);
      answer = (_) => 'allowed';
      expect(await calendar.requestAccess(), PhoneCalendarAccess.allowed);
      answer = (_) => 'somethingNew';
      expect(await calendar.access(), PhoneCalendarAccess.denied);
      expect(calls.map((c) => c.method), ['access', 'requestAccess', 'access']);
    },
  );

  test('finds the calendar, or none when it is gone', () async {
    answer = (_) => {'id': '7', 'store': 'device'};
    final found = await PhoneCalendar.platform.calendar('7');
    expect(found!.id, '7');
    expect(found.store, PhoneCalendarStore.device);
    expect(calls.single.arguments, {'id': '7'});

    answer = (_) => null;
    expect(await PhoneCalendar.platform.calendar('7'), isNull);
  });

  test('a store the app does not know counts as the cloud', () async {
    answer = (_) => {'id': 'abc', 'store': 'somewhere'};
    final made = await PhoneCalendar.platform.createCalendar(title: 'Quark');
    expect(made.store, PhoneCalendarStore.cloud);
    expect(calls.single.method, 'createCalendar');
    expect(calls.single.arguments, {'title': 'Quark', 'allowCloud': false});
  });

  test('an iPhone that only has iCloud says so', () async {
    answer = (_) => throw PlatformException(code: 'needs_cloud');
    await expectLater(
      PhoneCalendar.platform.createCalendar(title: 'Quark'),
      throwsA(isA<PhoneCalendarNeedsCloud>()),
    );

    answer = (_) => throw PlatformException(code: 'phone_calendar_failed');
    await expectLater(
      PhoneCalendar.platform.createCalendar(title: 'Quark', allowCloud: true),
      throwsA(isA<PlatformException>()),
    );
  });

  test('saves a series with its rule both as text and in parts', () async {
    answer = (_) => '42';
    final id = await PhoneCalendar.platform.saveEvent(
      '7',
      PhoneCalendarEvent(
        id: '42',
        syncId: 'quark-9',
        title: 'Bins',
        location: 'Front gate',
        start: DateTime.utc(2026, 12, 28, 8),
        end: DateTime.utc(2026, 12, 28, 9),
        timeZone: 'Europe/Paris',
        repeat: PhoneCalendarRepeat(
          frequency: PhoneCalendarFrequency.weekly,
          interval: 2,
          weekdays: const [DateTime.monday],
          until: DateTime.utc(2027, 6, 30, 23, 59, 59),
        ),
        excludedStarts: [DateTime.utc(2027, 1, 11, 8)],
        reminderMinutes: 30,
      ),
    );

    expect(id, '42');
    expect(calls.single.method, 'saveEvent');
    expect(calls.single.arguments, {
      'calendarId': '7',
      'id': '42',
      'syncId': 'quark-9',
      'title': 'Bins',
      'location': 'Front gate',
      'notes': '',
      'start': DateTime.utc(2026, 12, 28, 8).millisecondsSinceEpoch,
      'end': DateTime.utc(2026, 12, 28, 9).millisecondsSinceEpoch,
      'allDay': false,
      'timeZone': 'Europe/Paris',
      'rrule': 'FREQ=WEEKLY;INTERVAL=2;BYDAY=MO;UNTIL=20270630T235959Z',
      'repeat': {
        'frequency': 'weekly',
        'interval': 2,
        'weekdays': [DateTime.monday],
        'weekOrdinal': null,
        'monthDays': <int>[],
        'months': <int>[],
        'until': DateTime.utc(2027, 6, 30, 23, 59, 59).millisecondsSinceEpoch,
      },
      'excludedStarts': [DateTime.utc(2027, 1, 11, 8).millisecondsSinceEpoch],
      'reminderMinutes': 30,
      'originalId': null,
      'originalStart': null,
    });
  });

  test('saves a one-off event with no rule', () async {
    answer = (_) => '43';
    await PhoneCalendar.platform.saveEvent(
      '7',
      PhoneCalendarEvent(
        title: 'Dentist',
        start: DateTime.utc(2026, 12, 29),
        end: DateTime.utc(2026, 12, 30),
        allDay: true,
      ),
    );
    final sent = calls.single.arguments as Map<Object?, Object?>;
    expect(sent['id'], isNull);
    expect(sent['rrule'], isNull);
    expect(sent['repeat'], isNull);
    expect(sent['allDay'], isTrue);
  });

  test('reads an Android series, its rule from text', () async {
    answer = (_) => [
      {
        'id': '42',
        'syncId': 'quark-9',
        'title': 'Bins',
        'location': '',
        'notes': 'Green one',
        'start': DateTime.utc(2026, 12, 28, 8).millisecondsSinceEpoch,
        'end': DateTime.utc(2026, 12, 28, 9).millisecondsSinceEpoch,
        'allDay': false,
        'timeZone': 'Europe/Paris',
        'rrule': 'FREQ=WEEKLY;BYDAY=MO;COUNT=3',
        'excludedStarts': [DateTime.utc(2027, 1, 11, 8).millisecondsSinceEpoch],
        'reminderMinutes': 10,
        'originalId': null,
        'originalStart': null,
        'canceled': false,
        'dirty': true,
        'deleted': false,
      },
      {
        'id': '44',
        'syncId': null,
        'title': 'Bins',
        'start': DateTime.utc(2027, 1, 4, 10).millisecondsSinceEpoch,
        'end': DateTime.utc(2027, 1, 4, 11).millisecondsSinceEpoch,
        'allDay': false,
        'timeZone': 'Europe/Paris',
        'rrule': null,
        'excludedStarts': <int>[],
        'reminderMinutes': null,
        'originalId': '42',
        'originalStart': DateTime.utc(2027, 1, 4, 8).millisecondsSinceEpoch,
        'canceled': true,
        'dirty': true,
        'deleted': true,
      },
    ];
    final events = await PhoneCalendar.platform.events(
      '7',
      from: DateTime.utc(2026),
      to: DateTime.utc(2028),
    );

    expect(calls.single.arguments, {
      'calendarId': '7',
      'from': DateTime.utc(2026).millisecondsSinceEpoch,
      'to': DateTime.utc(2028).millisecondsSinceEpoch,
    });
    final series = events.first;
    expect(series.id, '42');
    expect(series.syncId, 'quark-9');
    expect(series.notes, 'Green one');
    expect(series.start, DateTime.utc(2026, 12, 28, 8));
    expect(series.start.isUtc, isTrue);
    expect(series.repeat!.frequency, PhoneCalendarFrequency.weekly);
    expect(series.repeat!.weekdays, [DateTime.monday]);
    expect(series.repeat!.supported, isFalse);
    expect(series.excludedStarts, [DateTime.utc(2027, 1, 11, 8)]);
    expect(series.reminderMinutes, 10);
    expect(series.dirty, isTrue);
    expect(series.deleted, isFalse);
    expect(series.modified, isNull);
    expect(series.occurrenceStarts, isNull);

    final exception = events.last;
    expect(exception.repeat, isNull);
    expect(exception.originalId, '42');
    expect(exception.originalStart, DateTime.utc(2027, 1, 4, 8));
    expect(exception.canceled, isTrue);
    expect(exception.deleted, isTrue);
    expect(exception.reminderMinutes, isNull);
  });

  test('reads an iPhone series, its rule from parts', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    answer = (_) => [
      {
        'id': 'A:B',
        'title': 'Book club',
        'location': '',
        'notes': '',
        'start': DateTime.utc(2026, 12, 1, 19).millisecondsSinceEpoch,
        'end': DateTime.utc(2026, 12, 1, 21).millisecondsSinceEpoch,
        'allDay': false,
        'timeZone': 'America/Chicago',
        'modified': DateTime.utc(2026, 12, 20, 12).millisecondsSinceEpoch,
        'repeat': {
          'frequency': 'monthly',
          'interval': 1,
          'weekdays': [DateTime.tuesday],
          'weekOrdinal': 1,
          'monthDays': <int>[],
          'months': <int>[],
          'until': DateTime.utc(2027, 6, 1).millisecondsSinceEpoch,
          'supported': true,
        },
        'occurrenceStarts': [
          DateTime.utc(2026, 12, 1, 19).millisecondsSinceEpoch,
          DateTime.utc(2027, 2, 2, 19).millisecondsSinceEpoch,
        ],
      },
    ];
    final series = (await PhoneCalendar.platform.events(
      'cal',
      from: DateTime.utc(2026, 12),
      to: DateTime.utc(2027, 3),
    )).single;

    expect(series.syncId, isNull);
    expect(series.dirty, isFalse);
    expect(series.modified, DateTime.utc(2026, 12, 20, 12));
    expect(series.repeat!.supported, isTrue);
    expect(series.repeat!.frequency, PhoneCalendarFrequency.monthly);
    expect(series.repeat!.weekdays, [DateTime.tuesday]);
    expect(series.repeat!.weekOrdinal, 1);
    expect(series.repeat!.until, DateTime.utc(2027, 6, 1));
    expect(series.excludedStarts, isEmpty);
    expect(series.occurrenceStarts, [
      DateTime.utc(2026, 12, 1, 19),
      DateTime.utc(2027, 2, 2, 19),
    ]);
  });

  test('an iPhone rule the phone cannot spell out is not supported', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    Map<String, Object?> row(Map<String, Object?> repeat) => {
      'id': 'A:B',
      'title': 'Odd',
      'start': 0,
      'end': 1,
      'repeat': repeat,
    };
    answer = (_) => [
      row({'frequency': 'weekly', 'supported': false}),
      row({'frequency': 'hourly'}),
    ];
    final events = await PhoneCalendar.platform.events(
      'cal',
      from: DateTime.utc(2026),
      to: DateTime.utc(2027),
    );
    expect(events.map((e) => e.repeat!.supported), [false, false]);
  });

  test('deletes an exception by the occurrence it replaces', () async {
    await PhoneCalendar.platform.deleteEvent(
      '7',
      PhoneCalendarEvent(
        id: '44',
        title: 'Bins',
        start: DateTime.utc(2027, 1, 4, 10),
        end: DateTime.utc(2027, 1, 4, 11),
        originalId: '42',
        originalStart: DateTime.utc(2027, 1, 4, 8),
      ),
    );
    expect(calls.single.method, 'deleteEvent');
    expect(calls.single.arguments, {
      'calendarId': '7',
      'id': '44',
      'originalId': '42',
      'originalStart': DateTime.utc(2027, 1, 4, 8).millisecondsSinceEpoch,
    });
  });

  test('acknowledges and deletes the calendar by id', () async {
    await PhoneCalendar.platform.acknowledge('7', ['42', '44']);
    await PhoneCalendar.platform.deleteCalendar('7');
    expect(calls.first.arguments, {
      'calendarId': '7',
      'ids': ['42', '44'],
    });
    expect(calls.last.method, 'deleteCalendar');
    expect(calls.last.arguments, {'id': '7'});
  });

  test('tells listeners when the phone says its calendar changed', () async {
    final heard = <void>[];
    final listening = PhoneCalendar.platform.changes.listen(heard.add);
    await messenger.handlePlatformMessage(
      channel.name,
      channel.codec.encodeMethodCall(const MethodCall('changed')),
      (_) {},
    );
    await listening.cancel();
    expect(heard, hasLength(1));
  });
}
