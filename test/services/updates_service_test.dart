import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/models/update_status.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/updates_service.dart';
import 'package:quark/utils/error_text.dart';

import '../support/fake_quark_http.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  useFakeQuark();

  test('reads automatic update status and optional timestamps', () async {
    answer(200, {
      'available': true,
      'enabled': true,
      'quietHour': 4,
      'state': 'staged',
      'message':
          'Version v0.43.0 is ready and will finish installing when '
          'the device restarts.',
      'installedVersion': '0.42.0',
      'stagedVersion': '0.43.0',
      'lastGoodVersion': '0.42.0',
      'lastGoodVerifiedAt': '2026-12-10T03:05:00Z',
      'rolledBack': false,
      'lastCheckedAt': '2026-12-18T04:00:00Z',
      'consecutiveFailures': 0,
      'busy': false,
    });

    final status = await UpdatesService.getStatus();
    expect(requests.single.method, 'GET');
    expect(requests.single.url.path, '$apiBasePath/updates/status');
    expect(status.available, isTrue);
    expect(status.enabled, isTrue);
    expect(status.quietHour, 4);
    expect(status.state, UpdatePhase.staged);
    expect(status.installedVersion, '0.42.0');
    expect(status.stagedVersion, '0.43.0');
    expect(status.lastCheckedAt, DateTime.utc(2026, 12, 18, 4, 0));
    expect(status.lastGoodVerifiedAt, DateTime.utc(2026, 12, 10, 3, 5));
  });

  test('saves automatic update settings and parses returned status', () async {
    answer(200, {
      'available': true,
      'enabled': true,
      'quietHour': 2,
      'state': 'idle',
      'message': 'Automatic updates are on and will check around 2:00 AM.',
      'installedVersion': '0.42.0',
      'rolledBack': false,
      'consecutiveFailures': 0,
      'busy': false,
    });

    final status = await UpdatesService.updateSettings(
      enabled: true,
      quietHour: 2,
    );
    final req = requests.single;
    expect(req.method, 'PUT');
    expect(req.url.path, '$apiBasePath/updates/settings');
    expect(jsonDecode(req.body), {'enabled': true, 'quietHour': 2});
    expect(status.enabled, isTrue);
    expect(status.quietHour, 2);
  });

  test('asks the device to restart', () async {
    answer(202, null);

    await UpdatesService.restartDevice();
    expect(requests.single.method, 'POST');
    expect(requests.single.url.path, '$apiBasePath/updates/restart-device');
  });

  test('queues a manual update check and reads jobId on 202', () async {
    answer(202, {'jobId': 42});

    final jobId = await UpdatesService.triggerCheck();
    expect(requests.single.method, 'POST');
    expect(requests.single.url.path, '$apiBasePath/updates/check');
    expect(jobId, 42);
  });

  test(
    '4xx surfaces Quark copy as MessageException; 500 stays ApiException',
    () async {
      answer(409, {'error': 'Quark is already checking for updates.'});
      await expectLater(
        UpdatesService.triggerCheck(),
        throwsA(
          isA<MessageException>().having(
            (e) => e.message,
            'message',
            'Quark is already checking for updates.',
          ),
        ),
      );

      answer(500, {'error': 'dbus StartUnit failed: permission denied'});
      await expectLater(
        UpdatesService.updateSettings(enabled: true, quietHour: 3),
        throwsA(
          isA<ApiException>().having((e) => e.statusCode, 'statusCode', 500),
        ),
      );
    },
  );
}
