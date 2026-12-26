import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/utils/error_text.dart';

/// #3973: setting a file's modification time sends the file, its device and
/// the time in UTC, and tells a refusal from a Quark without the endpoint.
void main() {
  late List<http.Request> requests;
  late http.Response reply;

  setUp(() {
    requests = [];
    reply = http.Response(
      '{"name":"IMG_1.jpg","modifiedAt":"2016-08-14T17:05:00Z"}',
      200,
    );
    sharedHttpClientFactory = () => MockClient((request) async {
      requests.add(request);
      return reply;
    });
  });

  tearDown(() {
    resetSharedHttpClient();
    sharedHttpClientFactory = buildLocalTrustHttpClient;
  });

  Future<void> set() => FilesService.setModifiedTime(
    'Phone backup/IMG_1.jpg',
    serial: 'USB1',
    modifiedAt: DateTime.utc(2016, 8, 14, 17, 5),
  );

  test('sends the file, the device and the time', () async {
    await set();

    final request = requests.single;
    expect(request.method, 'PUT');
    expect(request.url.path, '$apiBasePath/files/modified-time');
    expect(jsonDecode(request.body), {
      'filePath': 'Phone backup/IMG_1.jpg',
      'serial': 'USB1',
      'modifiedAt': '2016-08-14T17:05:00.000Z',
    });
  });

  test('a refusal is an ApiException with its status', () async {
    reply = http.Response('{"error":"file not found"}', 404);

    await expectLater(
      set(),
      throwsA(isA<ApiException>().having((e) => e.statusCode, 'status', 404)),
    );
  });

  test('a disconnected drive is a DriveNotConnected', () async {
    reply = http.Response('{"error":"storage device not found"}', 404);

    await expectLater(set(), throwsA(isA<DriveNotConnected>()));
  });

  test('a Quark answering with its web app is not a success', () async {
    reply = http.Response('<!doctype html><html></html>', 200);

    await expectLater(set(), throwsA(isNot(isA<ApiException>())));
  });
}
