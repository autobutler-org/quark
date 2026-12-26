import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:quark/models/app_notification.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/notifications_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/fake_quark_http.dart';
import '../support/secure_storage.dart';

/// #2493: the notifications list, and the per-type switch saved in the
/// account's own settings.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final settings = AppSettings.instance;

  /// Serves `/settings/me` from [stored] the way the Quark does: a GET reads
  /// it and a PUT replaces it whole.
  void serveSettings(Map<String, dynamic> stored) => answerWith((request) {
    if (request.method == 'PUT') {
      stored
        ..clear()
        ..addAll(jsonDecode(request.body) as Map<String, dynamic>);
    }
    return http.Response(jsonEncode(stored), 200);
  });

  setUpAll(mockSecureStorage);
  setUp(() async {
    requests.clear();
    SharedPreferences.setMockInitialValues({
      'hosts': jsonEncode([
        {'name': 'One', 'hostAddress': 'http://one.local'},
      ]),
    });
    await settings.load();
    await settings.setSessionToken('token');
  });
  useFakeQuark();

  group('list', () {
    test('reads the notifications with the session', () async {
      answer(200, {
        'notifications': [
          {
            'type': 'backup_stale',
            'link': '/admin/storage',
            'lastBackupAt': '2026-09-01T10:00:00Z',
          },
        ],
      });
      final notifications = (await NotificationsService.list()).notifications;
      expect(requests.single.method, 'GET');
      expect(requests.single.url.path, '$apiBasePath/notifications');
      expect(requests.single.headers['Authorization'], 'Bearer token');
      expect(notifications.single.type, NotificationType.backupStale);
    });

    test('an account with none reads an empty list', () async {
      answer(200, {'notifications': <Object>[]});
      final list = await NotificationsService.list();
      expect(list.notifications, isEmpty);
      expect(list.refreshAt, isNull);
    });

    test('leaves out a type this app does not know', () async {
      answer(200, {
        'notifications': [
          {'type': 'parcel_arrived', 'link': '/parcels'},
          {'type': 'backup_due', 'link': '/admin/storage'},
        ],
      });
      final notifications = (await NotificationsService.list()).notifications;
      expect(notifications.single.type, NotificationType.backupDue);
    });

    test('reads a calendar reminder and when to ask again (#4843)', () async {
      answer(200, {
        'notifications': [
          {
            'type': 'calendar_reminder',
            'link': '/calendar?date=2026-03-08',
            'eventId': 12,
            'eventTitle': 'Dentist',
            'startsAt': '2026-03-08T12:15:00Z',
          },
          {
            'type': 'calendar_reminder',
            'link': '/calendar?date=2026-03-09',
            'eventId': 13,
            'eventTitle': "Ada's recital",
            'startsAt': '2026-03-09T00:00:00Z',
            'allDay': true,
          },
        ],
        'refreshAt': '2026-03-08T12:15:00Z',
      });
      final list = await NotificationsService.list();
      final [dentist, recital] = list.notifications;
      expect(dentist.type, NotificationType.calendarReminder);
      expect(dentist.eventId, 12);
      expect(dentist.eventTitle, 'Dentist');
      expect(dentist.allDay, isFalse);
      expect(dentist.startsAt!.toUtc(), DateTime.utc(2026, 3, 8, 12, 15));
      // An all-day date is the same date wherever the app is.
      expect(recital.allDay, isTrue);
      expect(recital.startsAt, DateTime(2026, 3, 9));
      expect(list.refreshAt!.toUtc(), DateTime.utc(2026, 3, 8, 12, 15));
    });

    test('a refusal is an ApiException carrying the status', () async {
      answer(500, {'error': 'boom'});
      await expectLater(
        NotificationsService.list(),
        throwsA(
          isA<ApiException>().having((e) => e.statusCode, 'statusCode', 500),
        ),
      );
    });

    test('a body without a notifications list is a FormatException', () async {
      answer(200, {'items': <Object>[]});
      await expectLater(
        NotificationsService.list(),
        throwsA(isA<FormatException>()),
      );
    });
  });

  group('disabledTypes', () {
    test('reads disabledNotifications from the account settings', () async {
      answer(200, {
        'themeColor': '',
        'disabledNotifications': ['backup_due'],
      });
      expect(await NotificationsService.disabledTypes(), {'backup_due'});
      expect(requests.single.url.path, '$apiBasePath/settings/me');
    });

    test('is empty when the Quark leaves the field out', () async {
      answer(200, {'themeColor': 'violet'});
      expect(await NotificationsService.disabledTypes(), isEmpty);
    });
  });

  group('setEnabled', () {
    test('turning a type off keeps the theme color', () async {
      final stored = <String, dynamic>{'themeColor': 'violet'};
      serveSettings(stored);
      final disabled = await NotificationsService.setEnabled(
        NotificationType.backupDue,
        false,
      );
      expect(disabled, {'backup_due'});
      expect(requests.map((r) => r.method), ['GET', 'PUT']);
      expect(requests.last.url.path, '$apiBasePath/settings/me');
      expect(jsonDecode(requests.last.body), {
        'themeColor': 'violet',
        'disabledNotifications': ['backup_due'],
      });
    });

    test('turning a type on keeps the other types off', () async {
      final stored = <String, dynamic>{
        'themeColor': '',
        'disabledNotifications': ['backup_due', 'backup_stale', 'newer_type'],
      };
      serveSettings(stored);
      final disabled = await NotificationsService.setEnabled(
        NotificationType.backupDue,
        true,
      );
      expect(disabled, {'backup_stale', 'newer_type'});
      expect(jsonDecode(requests.last.body), {
        'themeColor': '',
        'disabledNotifications': ['backup_stale', 'newer_type'],
      });
    });

    test('turning off a type that is already off lists it once', () async {
      final stored = <String, dynamic>{
        'disabledNotifications': ['backup_due'],
      };
      serveSettings(stored);
      await NotificationsService.setEnabled(NotificationType.backupDue, false);
      expect(jsonDecode(requests.last.body), {
        'disabledNotifications': ['backup_due'],
      });
    });

    test('a refused save is an ApiException', () async {
      answerWith(
        (request) => request.method == 'GET'
            ? http.Response('{}', 200)
            : http.Response(jsonEncode({'error': 'unknown type'}), 400),
      );
      await expectLater(
        NotificationsService.setEnabled(NotificationType.backupDue, false),
        throwsA(
          isA<ApiException>().having((e) => e.statusCode, 'statusCode', 400),
        ),
      );
    });

    test('setGroupEnabled toggles all backup types in one PUT and keeps '
        'other types and settings', () async {
      final stored = <String, dynamic>{
        'themeColor': 'violet',
        'disabledNotifications': ['newer_type'],
      };
      serveSettings(stored);
      final disabled = await NotificationsService.setGroupEnabled(
        NotificationType.backupTypes,
        false,
      );
      expect(requests.map((r) => r.method), ['GET', 'PUT']);
      expect(
        disabled,
        equals({
          'newer_type',
          for (final t in NotificationType.backupTypes) t.wire,
        }),
      );
      expect(stored['themeColor'], 'violet');

      final reenabled = await NotificationsService.setGroupEnabled(
        NotificationType.backupTypes,
        true,
      );
      expect(reenabled, {'newer_type'});
    });
  });
}
