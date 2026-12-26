import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/network_drive_service.dart';
import 'package:quark/utils/error_text.dart';

import '../support/fake_quark_http.dart';
import '../support/secure_storage.dart';

const _info = {
  'enabled': true,
  'username': 'alice',
  'filesPath': '/dav/files/',
  'homePath': '/dav/files/users/alice/',
  'readScope': 'dav:read',
  'readWriteScope': 'dav:read-write',
  'addresses': [
    {'kind': 'local', 'label': 'Home Wi-Fi', 'origin': 'https://quark.local'},
    {
      'kind': 'remote',
      'label': 'Remote access',
      'origin': 'https://quark.example.net',
    },
    {'kind': 'lan', 'label': 'Home Wi-Fi (IP address)', 'origin': ''},
  ],
  'drives': [
    {'serial': 'ABC123', 'path': '/dav/drives/ABC123/'},
  ],
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final stored = <String, String>{};
  setUpAll(() => mockSecureStorage(stored));
  setUp(stored.clear);

  useFakeQuark();

  test('reads the state, username, servers and USB drives', () async {
    answer(200, _info);

    final info = await NetworkDriveService.getInfo();

    expect(requests.single.method, 'GET');
    expect(requests.single.url.path, '$apiBasePath/webdav/info');
    expect(info.enabled, isTrue);
    expect(info.username, 'alice');
    expect(info.addresses.map((a) => a.origin), [
      'https://quark.local',
      'https://quark.example.net',
    ]);
    expect(info.driveSerials, ['ABC123']);
  });

  test('a Quark that says nothing about the drive reads as off', () async {
    answer(200, <String, dynamic>{});

    final info = await NetworkDriveService.getInfo();

    expect(info.enabled, isFalse);
    expect(info.filesPath, '/dav/files/');
    expect(info.addresses, isEmpty);
    expect(info.driveSerials, isEmpty);
  });

  test('gives the passwords card one full address per server', () async {
    answer(200, _info);

    final info = await NetworkDriveService.getSetupInfo();

    expect(info.username, 'alice');
    expect(info.addresses.map((a) => a.url), [
      'https://quark.local/dav/files/',
      'https://quark.example.net/dav/files/',
    ]);
    expect(info.addresses.map((a) => a.label), ['Home Wi-Fi', 'Remote access']);
    expect(info.guides, isEmpty);
  });

  test('turns the drive on and returns what the Quark kept', () async {
    answer(200, {'enabled': true});

    final enabled = await NetworkDriveService.setEnabled(true);

    expect(enabled, isTrue);
    expect(requests.single.method, 'PUT');
    expect(requests.single.url.path, '$apiBasePath/settings/network-drive');
    expect(jsonDecode(requests.single.body), {'enabled': true});
  });

  test('a refusal is an ApiException carrying the status', () async {
    answer(403, {'error': 'admin access required'});

    await expectLater(
      NetworkDriveService.setEnabled(true),
      throwsA(isA<ApiException>().having((e) => e.statusCode, 'status', 403)),
    );
    await expectLater(
      NetworkDriveService.getInfo(),
      throwsA(isA<ApiException>().having((e) => e.statusCode, 'status', 403)),
    );
  });
}
