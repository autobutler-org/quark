import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/services/files_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() {
    resetSharedHttpClient();
    sharedHttpClientFactory = buildLocalTrustHttpClient;
  });

  test('queues the trim and returns its job (#3426)', () async {
    resetSharedHttpClient();
    late Map<String, dynamic> sent;
    sharedHttpClientFactory = () => MockClient((request) async {
      sent = jsonDecode(request.body) as Map<String, dynamic>;
      return http.Response(jsonEncode({'jobId': 42}), 202);
    });

    final jobId = await FilesService.trimVideo(
      'videos/a.mp4',
      serial: 'USB 1',
      startMs: 1000,
      endMs: 5000,
    );

    expect(jobId, 42);
    expect(sent, {
      'relPath': 'videos/a.mp4',
      'serial': 'USB 1',
      'startMs': 1000,
      'endMs': 5000,
    });
  });
}
