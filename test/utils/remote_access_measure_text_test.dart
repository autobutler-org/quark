import 'package:flutter_test/flutter_test.dart';
import 'package:quark/utils/remote_access_measure.dart';
import 'package:quark/utils/remote_access_measure_text.dart';
import 'package:quark/utils/remote_access_report.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// #4469: the connection check's words, for a person and for the report.
void main() {
  final at = DateTime(2026, 12, 24, 9, 41);

  RemoteAccessMeasurement measurement({
    MeasureNetwork network = MeasureNetwork.mobileData,
    MeasureRoute route = MeasureRoute.direct,
    double answerMs = 40,
    double? tunnelAvgMs,
    int bytes = 10 * 1024 * 1024,
    int downloadMs = 4000,
    String? pathBefore,
    String? pathAfter,
  }) => RemoteAccessMeasurement(
    network: network,
    route: route,
    answerMs: answerMs,
    bytes: bytes,
    downloadMs: downloadMs,
    at: at,
    pathBefore: pathBefore,
    pathAfter: pathAfter,
    tunnelMinMs: tunnelAvgMs == null ? null : tunnelAvgMs - 2,
    tunnelAvgMs: tunnelAvgMs,
  );

  group('measureRoute', () {
    test('the home network is home whatever the node says', () {
      expect(
        measureRoute(ConnectionMode.local, 'relay (nyc)'),
        MeasureRoute.home,
      );
    });

    test('reads direct, relayed and peer-relayed paths', () {
      const remote = ConnectionMode.remote;
      expect(measureRoute(remote, 'direct (internet)'), MeasureRoute.direct);
      expect(measureRoute(remote, 'direct'), MeasureRoute.direct);
      expect(measureRoute(remote, 'relay (nyc)'), MeasureRoute.relayed);
      expect(measureRoute(remote, 'peer-relay'), MeasureRoute.relayed);
    });

    test('a path that says nothing is unknown', () {
      const remote = ConnectionMode.remote;
      expect(measureRoute(remote, null), MeasureRoute.unknown);
      expect(measureRoute(remote, 'idle'), MeasureRoute.unknown);
      expect(measureRoute(remote, 'unknown'), MeasureRoute.unknown);
    });
  });

  test('describes a path the way the node logs it', () {
    expect(describeMeasurePath(null), isNull);
    expect(describeMeasurePath({'path': ''}), isNull);
    expect(
      describeMeasurePath({'path': 'direct', 'network': 'internet'}),
      'direct (internet)',
    );
    expect(
      describeMeasurePath({'path': 'relay', 'relayRegion': 'nyc'}),
      'relay (nyc)',
    );
    expect(describeMeasurePath({'path': 'peer-relay'}), 'peer-relay');
  });

  test('describes a network check from the device and from the Quark', () {
    expect(describeNetworkCheck(null), isNull);
    // The device's check: yes/no strings, no relay name.
    expect(
      describeNetworkCheck({
        'udp': true,
        'mappingVariesByDestination': 'yes',
        'upnp': 'no',
        'natpmp': 'no',
        'pcp': 'unknown',
        'preferredRelayLatencyMs': 18.24,
      }),
      'UDP yes, NAT varies by destination yes, UPnP no, NAT-PMP no, '
      'PCP unknown, relay latency 18.2 ms',
    );
    // The Quark's check names its relay.
    expect(
      describeNetworkCheck({'udp': false, 'preferredRelay': 'nyc'}),
      contains('nearest relay nyc'),
    );
  });

  test('works out megabits a second from bytes and time', () {
    // 10 MiB in 4 s is about 21 Mbps.
    expect(measurement().mbps, closeTo(20.97, 0.01));
    expect(measurement(bytes: 0).mbps, isNull);
    expect(measurement(downloadMs: 0).mbps, isNull);
  });

  test('latency is the tunnel ping where there is one', () {
    expect(measurement(answerMs: 55).latencyMs, 55);
    expect(measurement(answerMs: 55, tunnelAvgMs: 41).latencyMs, 41);
  });

  test('a measurement survives saving and reading', () {
    final saved = measurement(
      route: MeasureRoute.relayed,
      tunnelAvgMs: 44,
      pathBefore: 'relay (nyc)',
      pathAfter: 'relay (nyc)',
    ).toJson();
    final read = RemoteAccessMeasurement.fromJson(saved)!;
    expect(read.network, MeasureNetwork.mobileData);
    expect(read.route, MeasureRoute.relayed);
    expect(read.tunnelAvgMs, 44);
    expect(read.tunnelMinMs, 42);
    expect(read.pathAfter, 'relay (nyc)');
    expect(read.at.isAtSameMomentAs(at), isTrue);
    expect(read.tcpAvgMs, isNull);
  });

  test('refuses a saved measurement it cannot read', () {
    expect(RemoteAccessMeasurement.fromJson({}), isNull);
    expect(
      RemoteAccessMeasurement.fromJson({
        ...measurement().toJson(),
        'network': 'satellite',
      }),
      isNull,
    );
  });

  group('plain words', () {
    test('names each route without networking terms', () {
      final words = MeasureRoute.values.map(measureRouteWords).join(' ');
      expect(words, contains('On your home network'));
      expect(words, contains('Straight to your Quark'));
      expect(words, contains('Through a helper server'));
      for (final jargon in ['relay', 'DERP', 'NAT', 'tunnel', 'direct (']) {
        expect(words, isNot(contains(jargon)));
      }
    });

    test('grades how quickly the Quark answers', () {
      expect(measureAnswerWords(12.4), 'Answers quickly (12 ms).');
      expect(measureAnswerWords(96), 'Answers a little slowly (96 ms).');
      expect(measureAnswerWords(320), 'Slow to answer (320 ms).');
    });

    test('grades the speed by what it is good for', () {
      expect(
        measureSpeedWords(0.84),
        'About 0.8 Mbps. Slow: photos will take a while to open.',
      );
      expect(
        measureSpeedWords(6),
        'About 6.0 Mbps. Fine for photos and music.',
      );
      expect(
        measureSpeedWords(18.3),
        'About 18 Mbps. Good for photos, music and most video.',
      );
      expect(
        measureSpeedWords(310),
        'About 310 Mbps. Fast: good for everything, video included.',
      );
      expect(measureSpeedWords(null), "The speed couldn't be worked out.");
    });

    test('a quick direct connection reads as good', () {
      final reading = measureReading(measurement());
      expect(reading.id, 'mobile_data');
      expect(reading.network, 'Mobile data');
      expect(reading.headline, 'Straight to your Quark');
      expect(reading.measured, '2026-12-24 09:41');
      expect(reading.details, hasLength(2));
      expect(reading.tone, RemoteAccessDiagnosticTone.good);
    });

    test('a relayed connection is a warning with the reason', () {
      final reading = measureReading(
        measurement(route: MeasureRoute.relayed, tunnelAvgMs: 96),
      );
      expect(reading.headline, 'Through a helper server');
      expect(reading.details.first, 'Answers a little slowly (96 ms).');
      expect(reading.details.last, contains('takes a detour'));
      expect(reading.tone, RemoteAccessDiagnosticTone.warning);
    });

    test('a slow direct connection is a warning too', () {
      expect(
        measureReading(measurement(downloadMs: 90000)).tone,
        RemoteAccessDiagnosticTone.warning,
      );
      expect(
        measureReading(measurement(answerMs: 400)).tone,
        RemoteAccessDiagnosticTone.warning,
      );
    });
  });

  group('report', () {
    test('carries the numbers the measurement plan asks for', () {
      final lines = measureReportLines([
        RemoteAccessMeasurement(
          network: MeasureNetwork.mobileData,
          route: MeasureRoute.direct,
          answerMs: 52.34,
          bytes: 10 * 1024 * 1024,
          downloadMs: 4000,
          at: at,
          pathBefore: 'relay (nyc)',
          pathAfter: 'direct (internet)',
          tunnelMinMs: 41.2,
          tunnelAvgMs: 44,
          tcpAvgMs: 47.5,
          deviceNetwork: 'UDP yes, NAT varies by destination yes',
          quarkNetwork: 'UDP yes, UPnP yes',
        ),
      ]);
      expect(lines.single.label, 'Mobile data');
      expect(
        lines.single.value,
        'checked 2026-12-24 09:41; path relay (nyc) -> direct (internet); '
        'tunnel RTT min 41.2 ms avg 44.0 ms; TCP RTT 47.5 ms; '
        'answer 52.3 ms; 10.0 MB in 4.0 s (21.0 Mbps); '
        'device network: UDP yes, NAT varies by destination yes; '
        'Quark network: UDP yes, UPnP yes',
      );
    });

    test('says home network, or that the path is not visible', () {
      expect(
        measureReportLines([
          measurement(route: MeasureRoute.home),
        ]).single.value,
        contains('path home network;'),
      );
      expect(
        measureReportLines([
          measurement(route: MeasureRoute.unknown),
        ]).single.value,
        contains('path not visible from this device;'),
      );
      expect(
        measureReportLines([
          measurement(pathBefore: 'direct (lan)', pathAfter: 'direct (lan)'),
        ]).single.value,
        contains('path direct (lan);'),
      );
    });

    test('nothing in a line is taken for a secret by the redactor', () {
      final lines = measureReportLines([
        RemoteAccessMeasurement(
          network: MeasureNetwork.hotspot,
          route: MeasureRoute.relayed,
          answerMs: 120,
          bytes: 3 * 1024 * 1024,
          downloadMs: 20000,
          at: at,
          pathBefore: 'relay (nyc)',
          pathAfter: 'relay (nyc)',
          tunnelMinMs: 80,
          tunnelAvgMs: 95,
          tcpAvgMs: 99,
          deviceNetwork: describeNetworkCheck({
            'udp': true,
            'mappingVariesByDestination': 'yes',
            'upnp': 'no',
            'natpmp': 'no',
            'pcp': 'no',
            'preferredRelayLatencyMs': 18.2,
          }),
          quarkNetwork: describeNetworkCheck({
            'udp': true,
            'mappingVariesByDestination': 'no',
            'upnp': 'yes',
            'natpmp': 'no',
            'pcp': 'no',
            'preferredRelay': 'nyc',
            'preferredRelayLatencyMs': 9.5,
          }),
        ),
      ]);
      final line = '${lines.single.label}: ${lines.single.value}';
      expect(redactDiagnosticText(line), line);
    });
  });
}
