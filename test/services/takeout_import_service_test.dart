import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/services/takeout_import_service.dart';
import 'package:quark/utils/error_text.dart';

/// #4446: starting a Google Takeout import sends the zip and its drive, and
/// reads back the job, the folder and every zip of the export.
void main() {
  late List<http.Request> requests;
  late http.Response reply;

  setUp(() {
    requests = [];
    reply = http.Response(
      jsonEncode({
        'jobId': 7,
        'deviceSerial': 'USB1',
        'relPath': 'Downloads/Google Photos',
        'archives': [
          'Downloads/takeout-20241201T101010Z-001.zip',
          'Downloads/takeout-20241201T101010Z-002.zip',
        ],
      }),
      202,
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

  Future start() => TakeoutImportService.start(
    'Downloads/takeout-20241201T101010Z-002.zip',
    serial: 'USB1',
  );

  test('sends the zip and its drive and reads the queued import', () async {
    final queued = await TakeoutImportService.start(
      'Downloads/takeout-20241201T101010Z-002.zip',
      serial: 'USB1',
    );

    final request = requests.single;
    expect(request.method, 'POST');
    expect(request.url.path, '$apiBasePath/photos/takeout-imports');
    expect(jsonDecode(request.body), {
      'deviceSerial': 'USB1',
      'archivePath': 'Downloads/takeout-20241201T101010Z-002.zip',
    });
    expect(queued.jobId, 7);
    expect(queued.relPath, 'Downloads/Google Photos');
    expect(queued.archives, hasLength(2));
  });

  test('a refusal is an ApiException with its status', () async {
    reply = http.Response('{"error":"you can\'t add files"}', 403);

    await expectLater(
      start(),
      throwsA(isA<ApiException>().having((e) => e.statusCode, 'status', 403)),
    );
  });

  test('a Quark answering with its web app is not a success', () async {
    reply = http.Response('<!doctype html><html></html>', 200);

    await expectLater(start(), throwsA(isA<ApiException>()));
  });

  test('knows a Takeout zip by its name', () {
    expect(
      TakeoutImportService.isTakeoutExport('takeout-20241201T101010Z-001.zip'),
      isTrue,
    );
    expect(TakeoutImportService.isTakeoutExport('Takeout-x.ZIP'), isTrue);
    expect(TakeoutImportService.isTakeoutExport('photos.zip'), isFalse);
    expect(TakeoutImportService.isTakeoutExport('takeout-1.tgz'), isFalse);
  });
}
