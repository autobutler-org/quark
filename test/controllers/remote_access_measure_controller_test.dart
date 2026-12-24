import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/remote_access_measure_controller.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/remote_access_measure.dart';
import 'package:quark/utils/remote_access_measure_config.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// #4469: the connection check, with every service call faked.
void main() {
  final at = DateTime(2026, 12, 24, 9, 41);
  const tenMb = RemoteAccessMeasureConfig.downloadBytes;

  /// Fakes for one controller, with what was asked of them.
  ({
    RemoteAccessMeasureController controller,
    List<int> downloads,
    List<List<RemoteAccessMeasurement>> saves,
    List<String> calls,
  })
  harness({
    ConnectionMode? mode = ConnectionMode.remote,
    bool hasNode = true,
    bool isAdmin = false,
    List<int> answerMs = const [80, 30, 45],
    int downloadMs = 4000,
    int? downloadBytes,
    List<Map<String, dynamic>> peerStatuses = const [],
    Map<String, dynamic>? ping,
    Object? downloadError,
    Object? peerStatusError,
    Future<String?> Function()? quarkNetworkCheck,
    List<RemoteAccessMeasurement> saved = const [],
    Object? saveError,
  }) {
    final downloads = <int>[];
    final saves = <List<RemoteAccessMeasurement>>[];
    final calls = <String>[];
    var answers = 0;
    var statuses = 0;
    final controller = RemoteAccessMeasureController(
      timeDownload: ({int bytes = tenMb}) async {
        downloads.add(bytes);
        if (bytes == 1) {
          return MeasureDownload(
            bytes: 1,
            toHeaders: Duration(milliseconds: answerMs[answers++]),
            body: Duration.zero,
          );
        }
        if (downloadError != null) throw downloadError;
        return MeasureDownload(
          bytes: downloadBytes ?? bytes,
          toHeaders: const Duration(milliseconds: 50),
          body: Duration(milliseconds: downloadMs),
        );
      },
      peerStatus: () async {
        calls.add('peerStatus');
        if (peerStatusError != null) throw peerStatusError;
        return peerStatuses[statuses++];
      },
      ping: ({int count = 5}) async {
        calls.add('ping($count)');
        return ping ?? {'tunnel': null, 'tcp': <String, dynamic>{}};
      },
      quarkNetworkCheck: () {
        calls.add('quarkNetworkCheck');
        return (quarkNetworkCheck ?? () async => null)();
      },
      loadSaved: () async => saved,
      save: (results) async {
        if (saveError != null) throw saveError;
        saves.add(results);
      },
      mode: () => mode,
      hasNode: () => hasNode,
      isAdmin: () => isAdmin,
      now: () => at,
    );
    addTearDown(controller.dispose);
    return (
      controller: controller,
      downloads: downloads,
      saves: saves,
      calls: calls,
    );
  }

  Map<String, dynamic> status(String path, {String? region, String? network}) =>
      {
        'state': 'Running',
        'upstream': {'path': path, 'relayRegion': ?region, 'network': ?network},
        'network': {
          'udp': true,
          'mappingVariesByDestination': 'yes',
          'upnp': 'no',
          'natpmp': 'no',
          'pcp': 'no',
          'preferredRelayLatencyMs': 18.2,
        },
      };

  const pingReport = {
    'tunnel': {
      'sent': 5,
      'received': 5,
      'minMs': 41.2,
      'avgMs': 44.0,
      'path': 'relay (nyc)',
    },
    'tcp': {'sent': 5, 'received': 5, 'minMs': 43.0, 'avgMs': 47.5},
  };

  test('records a relayed connection that goes direct under load', () async {
    final h = harness(
      peerStatuses: [
        status('relay', region: 'nyc'),
        status('direct', network: 'internet'),
      ],
      ping: pingReport,
    );
    final c = h.controller..selectNetwork('mobile_data');

    await c.measure();

    // Three tiny requests, then the timed download.
    expect(h.downloads, [1, 1, 1, tenMb]);
    expect(h.calls, ['peerStatus', 'ping(5)', 'peerStatus']);
    final m = c.results.single;
    expect(m.network, MeasureNetwork.mobileData);
    expect(m.route, MeasureRoute.direct);
    expect(m.pathBefore, 'relay (nyc)');
    expect(m.pathAfter, 'direct (internet)');
    // The quickest tiny request, and the tunnel's own ping.
    expect(m.answerMs, 30);
    expect(m.tunnelMinMs, 41.2);
    expect(m.tunnelAvgMs, 44.0);
    expect(m.tcpAvgMs, 47.5);
    expect(m.latencyMs, 44.0);
    expect(m.bytes, tenMb);
    expect(m.downloadMs, 4000);
    expect(m.mbps, closeTo(20.97, 0.01));
    expect(m.deviceNetwork, contains('NAT varies by destination yes'));
    expect(m.quarkNetwork, isNull);
    expect(m.at, at);
    expect(h.saves.single, c.results);
    expect(c.isMeasuring, isFalse);
    expect(c.error, isNull);

    final reading = c.readings.single;
    expect(reading.headline, 'Straight to your Quark');
    expect(reading.tone, RemoteAccessDiagnosticTone.good);
  });

  test('a connection that stays relayed reads as a helper server', () async {
    final h = harness(
      peerStatuses: [
        status('relay', region: 'nyc'),
        status('relay', region: 'nyc'),
      ],
      ping: pingReport,
      downloadMs: 14000,
    );
    await h.controller.measure();

    final m = h.controller.results.single;
    expect(m.route, MeasureRoute.relayed);
    final reading = h.controller.readings.single;
    expect(reading.headline, 'Through a helper server');
    expect(reading.tone, RemoteAccessDiagnosticTone.warning);
    expect(reading.details.last, contains('takes a detour'));
  });

  test('an idle path falls back to how the ping traveled', () async {
    final h = harness(
      peerStatuses: [
        status('idle', region: 'nyc'),
        status('idle'),
      ],
      ping: pingReport,
    );
    await h.controller.measure();
    expect(h.controller.results.single.route, MeasureRoute.relayed);
  });

  test('on the home network it never asks the node', () async {
    final h = harness(mode: ConnectionMode.local, downloadMs: 300);
    final c = h.controller;
    // Nobody chose a network: at home the check files under home Wi-Fi.
    expect(c.network, MeasureNetwork.homeWifi);

    await c.measure();

    expect(h.calls, isEmpty);
    final m = c.results.single;
    expect(m.network, MeasureNetwork.homeWifi);
    expect(m.route, MeasureRoute.home);
    expect(m.pathBefore, isNull);
    expect(m.tunnelAvgMs, isNull);
    expect(m.latencyMs, 30);
    expect(c.readings.single.headline, 'On your home network');
  });

  test('a device without a node still times the connection', () async {
    // A browser, or a desktop on its own VPN: remote, but no node to ask.
    final h = harness(hasNode: false);
    final c = h.controller;
    expect(c.network, MeasureNetwork.otherWifi);

    await c.measure();

    expect(h.calls, isEmpty);
    expect(c.results.single.route, MeasureRoute.unknown);
    expect(c.readings.single.headline, 'Through remote access');
    expect(c.results.single.mbps, isNotNull);
  });

  test('a node that cannot be read does not fail the check', () async {
    final h = harness(peerStatusError: StateError('no node'));
    await h.controller.measure();
    expect(h.controller.error, isNull);
    expect(h.controller.results.single.route, MeasureRoute.unknown);
  });

  test('unanswered pings leave the tunnel times out', () async {
    final h = harness(
      peerStatuses: [
        status('relay', region: 'nyc'),
        status('relay'),
      ],
      ping: {
        'tunnel': {'sent': 5, 'received': 0, 'minMs': 0, 'avgMs': 0},
        'tcp': {'sent': 5, 'received': 0, 'minMs': 0, 'avgMs': 0},
      },
    );
    await h.controller.measure();
    final m = h.controller.results.single;
    expect(m.tunnelAvgMs, isNull);
    expect(m.tcpAvgMs, isNull);
    expect(m.latencyMs, 30);
  });

  test('a download cut short is timed on what arrived', () async {
    final h = harness(
      mode: ConnectionMode.local,
      downloadBytes: 2 * 1024 * 1024,
      downloadMs: 20000,
    );
    await h.controller.measure();
    final m = h.controller.results.single;
    expect(m.bytes, 2 * 1024 * 1024);
    expect(m.mbps, closeTo(0.84, 0.01));
    expect(
      h.controller.readings.single.tone,
      RemoteAccessDiagnosticTone.warning,
    );
  });

  test('an admin gets the Quark network check; a member never asks', () async {
    final admin = harness(
      mode: ConnectionMode.local,
      isAdmin: true,
      quarkNetworkCheck: () async => 'UDP yes, UPnP yes',
    );
    await admin.controller.measure();
    expect(admin.controller.results.single.quarkNetwork, 'UDP yes, UPnP yes');

    final member = harness(mode: ConnectionMode.local);
    await member.controller.measure();
    expect(member.calls, isNot(contains('quarkNetworkCheck')));
  });

  test('a failing Quark network check is left out, not an error', () async {
    final h = harness(
      mode: ConnectionMode.local,
      isAdmin: true,
      quarkNetworkCheck: () async => throw const ApiException(409, 'refused'),
    );
    await h.controller.measure();
    expect(h.controller.error, isNull);
    expect(h.controller.results.single.quarkNetwork, isNull);
  });

  test('a failed download says so through Errors and keeps results', () async {
    final earlier = RemoteAccessMeasurement(
      network: MeasureNetwork.homeWifi,
      route: MeasureRoute.home,
      answerMs: 4,
      bytes: tenMb,
      downloadMs: 300,
      at: at,
    );
    const failure = ApiException(500, 'boom');
    final h = harness(
      mode: ConnectionMode.local,
      saved: [earlier],
      downloadError: failure,
    );
    final c = h.controller;
    await c.load();

    await c.measure();

    expect(c.error, Errors.message(failure, 'check the connection'));
    expect(c.error, isNot(contains('boom')));
    expect(c.results, [earlier]);
    expect(h.saves, isEmpty);
    expect(c.isMeasuring, isFalse);
  });

  test('a result that cannot be saved is still shown', () async {
    final h = harness(
      mode: ConnectionMode.local,
      saveError: StateError('disk full'),
    );
    await h.controller.measure();
    expect(h.controller.error, isNull);
    expect(h.controller.results, hasLength(1));
  });

  test('keeps one result per network, in the order of the networks', () async {
    RemoteAccessMeasurement saved(MeasureNetwork network) =>
        RemoteAccessMeasurement(
          network: network,
          route: MeasureRoute.direct,
          answerMs: 500,
          bytes: tenMb,
          downloadMs: 90000,
          at: DateTime(2026, 12, 1),
        );
    final h = harness(
      mode: ConnectionMode.local,
      saved: [saved(MeasureNetwork.hotspot), saved(MeasureNetwork.homeWifi)],
    );
    final c = h.controller;
    await c.load();
    expect(c.results.map((r) => r.network), [
      MeasureNetwork.homeWifi,
      MeasureNetwork.hotspot,
    ]);

    await c.measure();

    expect(c.results.map((r) => r.network), [
      MeasureNetwork.homeWifi,
      MeasureNetwork.hotspot,
    ]);
    // Home Wi-Fi was replaced; the hotspot result is the saved one.
    expect(c.results.first.at, at);
    expect(c.results.last.at, DateTime(2026, 12, 1));
  });

  test('walks through its stages and ignores a second tap', () async {
    final gate = Completer<void>();
    final stages = <MeasureStage?>[];
    var downloads = 0;
    final c = RemoteAccessMeasureController(
      timeDownload: ({int bytes = tenMb}) async {
        downloads++;
        if (bytes != 1) await gate.future;
        return MeasureDownload(
          bytes: bytes,
          toHeaders: const Duration(milliseconds: 20),
          body: const Duration(seconds: 1),
        );
      },
      peerStatus: () async => status('direct', network: 'internet'),
      ping: ({int count = 5}) async => pingReport,
      loadSaved: () async => const [],
      save: (_) async {},
      mode: () => ConnectionMode.remote,
      hasNode: () => true,
      isAdmin: () => false,
      now: () => at,
    );
    addTearDown(c.dispose);
    c.addListener(() {
      if (stages.isEmpty || stages.last != c.stage) stages.add(c.stage);
    });

    final running = c.measure();
    await pumpEventQueue();
    expect(c.isMeasuring, isTrue);
    expect(c.progress, 'Timing a download…');
    // A second tap and a change of network do nothing while it runs.
    await c.measure();
    c.selectNetwork('hotspot');
    expect(downloads, 4);
    expect(c.network, MeasureNetwork.otherWifi);

    gate.complete();
    await running;
    expect(stages, [
      MeasureStage.answering,
      MeasureStage.routing,
      MeasureStage.downloading,
      null,
    ]);
    expect(c.progress, isNull);
  });

  test('ignores a network it does not know', () {
    final c = harness().controller..selectNetwork('satellite');
    expect(c.network, MeasureNetwork.otherWifi);
  });

  test('the report lists each network and holds no addresses', () async {
    final h = harness(
      peerStatuses: [
        status('relay', region: 'nyc'),
        status('direct', network: 'internet'),
      ],
      ping: pingReport,
    );
    final c = h.controller;
    expect(c.report(appVersion: '1.4.0 (52)', platform: 'iOS'), isNull);

    await c.measure();

    final report = c.report(appVersion: '1.4.0 (52)', platform: 'iOS')!;
    expect(report, contains('Quark remote access report: connection check'));
    expect(report, contains('App version: 1.4.0 (52)'));
    expect(
      report,
      contains('Other Wi-Fi: checked 2026-12-24 09:41; path relay (nyc) -> '),
    );
    expect(report, contains('tunnel RTT min 41.2 ms avg 44.0 ms'));
    expect(report, isNot(contains('[removed]')));
  });
}
