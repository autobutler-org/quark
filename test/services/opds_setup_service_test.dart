// cspell:ignore opds OPDS KOReader Kobo opensubsonic subsonic Symfonium
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/opds_setup_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/fake_quark_http.dart';
import '../support/secure_storage.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final stored = <String, String>{};
  setUpAll(() => mockSecureStorage(stored));
  setUp(stored.clear);

  useFakeQuark();

  test('lists active books:opds device passwords', () async {
    answer(200, {
      'devicePasswords': [
        {
          'id': 7,
          'label': 'Kindle Paperwhite',
          'scope': 'books:opds',
          'prefix': 'K7M9',
          'createdAt': '2026-09-01T10:00:00Z',
          'lastUsedAt': '2026-09-02T11:30:00Z',
        },
      ],
    });

    final devices = await OpdsSetupService.list();
    expect(requests.single.method, 'GET');
    expect(requests.single.url.path, '$apiBasePath/auth/device-passwords');
    expect(requests.single.url.queryParameters['scope'], 'books:opds');
    expect(devices, hasLength(1));
    expect(devices.single.id, 7);
    expect(devices.single.label, 'Kindle Paperwhite');
    expect(devices.single.prefix, 'K7M9');
    expect(devices.single.lastUsedAt, DateTime.utc(2026, 9, 2, 11, 30));
  });

  test('fetches OPDS catalog addresses and setup guides', () async {
    answer(200, {
      'catalogPath': '/opds',
      'scope': 'books:opds',
      'username': 'alice',
      'addresses': [
        {
          'kind': 'local',
          'label': 'Home Wi-Fi',
          'url': 'https://quark.local/opds',
        },
        {
          'kind': 'remote',
          'label': 'Remote access',
          'url': 'https://quark.tailnet.ts.net/opds',
        },
      ],
      'guides': [
        {'client': 'KOReader', 'steps': 'Open Search -> OPDS catalog.'},
        {'client': 'Moon+ Reader', 'steps': 'Open Net Library.'},
        {'client': 'Kobo', 'steps': 'Install KOReader on your Kobo.'},
      ],
      'tlsNote': 'KOReader works with home certificates.',
    });

    final info = await OpdsSetupService.getInfo();
    expect(requests.single.method, 'GET');
    expect(requests.single.url.path, '$apiBasePath/opds/info');
    expect(info.username, 'alice');
    expect(info.addresses.map((a) => a.url), [
      'https://quark.local/opds',
      'https://quark.tailnet.ts.net/opds',
    ]);
    expect(info.guides.map((g) => g.client), [
      'KOReader',
      'Moon+ Reader',
      'Kobo',
    ]);
  });

  test(
    'creates a device password using derived authKey and maps errors',
    () async {
      SharedPreferences.setMockInitialValues({
        'hosts': jsonEncode([
          {'name': 'Home', 'hostAddress': 'https://quark.local'},
        ]),
        'active_host_index': 0,
      });
      await AppSettings.instance.load();
      await AppSettings.instance.setUsername('alice');

      answer(201, {
        'id': 9,
        'label': 'Kobo Clara',
        'scope': 'books:opds',
        'prefix': 'K7M9',
        'createdAt': '2026-09-03T12:00:00Z',
        'password': 'K7M9-P2XQ-4VN8-R3WT-6BHY',
      });

      final created = await OpdsSetupService.create(
        label: '  Kobo Clara  ',
        password: 'plain-password',
        resolveAuthKey: (username, password) async {
          expect(username, 'alice');
          expect(password, 'plain-password');
          return 'derived-auth-key-base64';
        },
      );
      expect(requests.single.method, 'POST');
      expect(requests.single.url.path, '$apiBasePath/auth/device-passwords');
      final body = jsonDecode(requests.single.body) as Map<String, dynamic>;
      expect(body, {
        'label': 'Kobo Clara',
        'scope': 'books:opds',
        'password': 'derived-auth-key-base64',
      });
      expect(created.password, 'K7M9-P2XQ-4VN8-R3WT-6BHY');
      expect(created.device.label, 'Kobo Clara');

      answer(403, {'error': 'incorrect password'});
      await expectLater(
        OpdsSetupService.create(
          label: 'Paperwhite',
          password: 'wrong',
          resolveAuthKey: (_, _) async => 'bad-key',
        ),
        throwsA(
          isA<MessageException>().having(
            (e) => e.message,
            'message',
            Errors.wrongPasswordToConfirm,
          ),
        ),
      );

      answer(409, {'error': 'too many device passwords'});
      await expectLater(
        OpdsSetupService.create(
          label: 'Paperwhite',
          password: 'ok',
          resolveAuthKey: (_, _) async => 'key',
        ),
        throwsA(
          isA<MessageException>().having(
            (e) => e.message,
            'message',
            Errors.tooManyDevicePasswords,
          ),
        ),
      );
    },
  );

  test('revokes one device password and all device passwords', () async {
    answer(204, <String, Object?>{});
    await OpdsSetupService.revoke(42);
    expect(requests.single.method, 'DELETE');
    expect(requests.single.url.path, '$apiBasePath/auth/device-passwords/42');

    answer(204, <String, Object?>{});
    await OpdsSetupService.revokeAll();
    expect(requests.last.method, 'DELETE');
    expect(requests.last.url.path, '$apiBasePath/auth/device-passwords');
    expect(requests.last.url.queryParameters['scope'], 'books:opds');
  });

  test('lists and creates music:subsonic device passwords', () async {
    answer(200, {'devicePasswords': <Object?>[]});
    await OpdsSetupService.list(scope: OpdsSetupService.musicSubsonicScope);
    expect(requests.single.url.queryParameters['scope'], 'music:subsonic');

    answer(200, {
      'id': 9,
      'label': 'My phone',
      'scope': 'music:subsonic',
      'prefix': 'K7M9',
      'createdAt': '2026-12-24T10:00:00Z',
      'password': 'K7M9-P2XQ-4VN8-R3WT-6BHY',
    });
    final created = await OpdsSetupService.create(
      label: 'My phone',
      password: 'ok',
      scope: OpdsSetupService.musicSubsonicScope,
      resolveAuthKey: (_, _) async => 'key',
    );
    expect(requests.last.method, 'POST');
    expect(
      (jsonDecode(requests.last.body) as Map<String, dynamic>)['scope'],
      'music:subsonic',
    );
    expect(created.device.scope, 'music:subsonic');
    expect(created.password, 'K7M9-P2XQ-4VN8-R3WT-6BHY');
  });

  test('fetches OpenSubsonic server addresses and setup guides', () async {
    answer(200, {
      'restPath': '/rest',
      'scope': 'music:subsonic',
      'username': 'alice',
      'addresses': [
        {'kind': 'local', 'label': 'Home Wi-Fi', 'url': 'https://quark.local'},
        {
          'kind': 'remote',
          'label': 'Remote access',
          'url': 'https://quark.tailnet.ts.net',
        },
      ],
      'guides': [
        {'client': 'Symfonium (Android)', 'steps': 'Add a media provider.'},
      ],
      'tlsNote': 'Android apps can trust the home certificate.',
    });

    final info = await OpdsSetupService.getMusicInfo();
    expect(requests.single.method, 'GET');
    expect(requests.single.url.path, '$apiBasePath/opensubsonic/info');
    expect(info.catalogPath, '/rest');
    expect(info.scope, 'music:subsonic');
    expect(info.username, 'alice');
    expect(info.addresses.map((a) => a.url), [
      'https://quark.local',
      'https://quark.tailnet.ts.net',
    ]);
    expect(info.guides.single.client, 'Symfonium (Android)');
    expect(info.tlsNote, 'Android apps can trust the home certificate.');
  });

  test('a failed OpenSubsonic setup info load is an ApiException', () async {
    answer(500, {'error': 'boom'});
    await expectLater(
      OpdsSetupService.getMusicInfo(),
      throwsA(isA<ApiException>()),
    );
  });
}
