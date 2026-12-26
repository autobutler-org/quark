import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/services/remote_access_measure_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/remote_access_measure.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// #4469: the connection check's calls to the Quark and its saved results.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues({}));

  tearDown(() {
    resetSharedHttpClient();
    sharedHttpClientFactory = buildLocalTrustHttpClient;
  });

  void serve(
    Future<http.StreamedResponse> Function(http.BaseRequest, http.ByteStream)
    handler,
  ) {
    resetSharedHttpClient();
    sharedHttpClientFactory = () => MockClient.streaming(handler);
  }

  test('counts the body it asked for and throws it away', () async {
    late Uri asked;
    serve((request, _) async {
      asked = request.url;
      return http.StreamedResponse(
        Stream.fromIterable([
          for (var i = 0; i < 4; i++) List<int>.filled(1024, 7),
        ]),
        200,
      );
    });

    final timed = await RemoteAccessMeasureService.timeDownload(bytes: 4096);

    expect(asked.path, '$apiBasePath/settings/remote-access/measure');
    expect(asked.queryParameters, {'bytes': '4096'});
    expect(timed.bytes, 4096);
  });

  test('stops at the limit and reports what arrived', () async {
    final rest = StreamController<List<int>>();
    addTearDown(rest.close);
    serve((request, _) async {
      rest.add(List<int>.filled(2048, 7));
      return http.StreamedResponse(rest.stream, 200);
    });

    // The body never ends: only the limit can finish the download.
    final timed = await RemoteAccessMeasureService.timeDownload(
      bytes: 1 << 20,
      limit: Duration.zero,
    );

    expect(timed.bytes, 2048);
  });

  test('a refusal is an ApiException with its status', () async {
    serve(
      (request, _) async => http.StreamedResponse(const Stream.empty(), 400),
    );
    expect(
      RemoteAccessMeasureService.timeDownload(bytes: 1),
      throwsA(isA<ApiException>().having((e) => e.statusCode, 'status', 400)),
    );
  });

  test('reads the Quark network check in a few words', () async {
    late Uri asked;
    serve((request, _) async {
      asked = request.url;
      return http.StreamedResponse(
        Stream.value(
          utf8.encode(
            jsonEncode({
              'connected': true,
              'network': {
                'udp': true,
                'mappingVariesByDestination': 'no',
                'upnp': 'yes',
                'natpmp': 'no',
                'pcp': 'no',
                'preferredRelay': 'nyc',
                'preferredRelayLatencyMs': 9.5,
              },
              'peers': <Object>[],
            }),
          ),
        ),
        200,
      );
    });

    final check = await RemoteAccessMeasureService.quarkNetworkCheck();

    expect(asked.path, '$apiBasePath/settings/remote-access/paths');
    expect(asked.queryParameters, {'refresh': 'true'});
    expect(
      check,
      'UDP yes, NAT varies by destination no, UPnP yes, NAT-PMP no, PCP no, '
      'nearest relay nyc, relay latency 9.5 ms',
    );
  });

  test('a Quark with no network check yet reads as null', () async {
    serve(
      (request, _) async => http.StreamedResponse(
        Stream.value(utf8.encode('{"connected":false,"peers":[]}')),
        200,
      ),
    );
    expect(await RemoteAccessMeasureService.quarkNetworkCheck(), isNull);
  });

  test(
    'saves results and reads them back, skipping what it cannot read',
    () async {
      final result = RemoteAccessMeasurement(
        network: MeasureNetwork.hotspot,
        route: MeasureRoute.relayed,
        answerMs: 120,
        bytes: 1024,
        downloadMs: 10,
        at: DateTime.utc(2026, 12, 24, 9, 41),
      );
      expect(await RemoteAccessMeasureService.loadSaved(), isEmpty);

      await RemoteAccessMeasureService.save([result]);
      final read = await RemoteAccessMeasureService.loadSaved();
      expect(read.single.network, MeasureNetwork.hotspot);
      expect(read.single.route, MeasureRoute.relayed);

      final prefs = await SharedPreferences.getInstance();
      final key = prefs.getKeys().single;
      await prefs.setString(
        key,
        '[{"network":"satellite"},${jsonEncode(result.toJson())}]',
      );
      expect(await RemoteAccessMeasureService.loadSaved(), hasLength(1));
      await prefs.setString(key, 'not json');
      expect(await RemoteAccessMeasureService.loadSaved(), isEmpty);
    },
  );
}
