import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/services/activity_service.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/utils/error_text.dart';

import '../support/fake_quark_http.dart';

/// The audit log routes Account activity and the Activity log read (#5448).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  useFakeQuark();

  Matcher throwsStatus(int status) => throwsA(
    isA<ApiException>().having((e) => e.statusCode, 'status', status),
  );

  test('lists a page of the account’s own activity', () async {
    answer(200, {
      'events': [
        {
          'id': 12,
          'occurredAt': '2026-12-24T12:00:00Z',
          'actor': 'alex',
          'target': 'mom',
          'action': 'path_access.admin_changed',
          'scope': 'users/mom/Taxes',
          'reason': 'asked to',
          'metadata': {'fileCount': 3},
        },
        // Skipped rather than breaking the list.
        {'id': 11},
        'nonsense',
      ],
      'nextBefore': 12,
    });

    final page = await ActivityService.listAccount();

    expect(requests.single.method, 'GET');
    expect(requests.single.url.path, '$apiBasePath/account/activity');
    expect(requests.single.url.queryParameters, isEmpty);
    expect(page.nextBefore, 12);
    final event = page.events.single;
    expect(event.id, 12);
    expect(event.actor, 'alex');
    expect(event.target, 'mom');
    expect(event.action, 'path_access.admin_changed');
    expect(event.scope, 'users/mom/Taxes');
    expect(event.reason, 'asked to');
    expect(event.occurredAt.toUtc(), DateTime.utc(2026, 12, 24, 12));
  });

  test('asks the admin route for an older page by its cursor', () async {
    answer(200, {'events': <Object>[]});

    final page = await ActivityService.listHousehold(before: 40);

    expect(requests.single.url.path, '$apiBasePath/admin/activity');
    expect(requests.single.url.queryParameters, {'before': '40'});
    expect(page.events, isEmpty);
    expect(page.nextBefore, isNull, reason: 'the last page has no cursor');
  });

  test('a refusal comes back as its status', () async {
    answer(403, {'error': 'admin access required'});

    await expectLater(ActivityService.listHousehold(), throwsStatus(403));
  });

  test('marks each view seen on its own route', () async {
    answer(204, null);

    await ActivityService.markAccountSeen(12);
    await ActivityService.markHouseholdSeen(40);

    expect(requests.map((r) => r.method), ['PUT', 'PUT']);
    expect(requests.map((r) => r.url.path), [
      '$apiBasePath/account/activity/seen',
      '$apiBasePath/admin/activity/seen',
    ]);
    expect(requests.map((r) => jsonDecode(r.body)), [
      {'eventId': 12},
      {'eventId': 40},
    ]);
  });

  test('a mark the Quark refuses throws its status', () async {
    answer(500, {'error': 'boom'});

    await expectLater(ActivityService.markAccountSeen(1), throwsStatus(500));
  });
}
