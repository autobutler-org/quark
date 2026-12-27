import 'package:flutter_test/flutter_test.dart';
import 'package:tailnet_flutter/services/embedded_tunnel.dart';
import 'package:tailnet_flutter/services/embedded_tunnel_stub.dart';
import 'package:tailnet_flutter/services/tunnel_path_log.dart';

/// The debug path log (#3883): each path change and request is logged once.
void main() {
  Map<String, dynamic> status({
    List<Map<String, dynamic>> changes = const [],
    List<Map<String, dynamic>> requests = const [],
  }) => {
    'state': 'Running',
    'upstream': {'path': 'relay', 'relayRegion': 'nyc'},
    'pathChanges': changes,
    'requests': requests,
  };

  test('logs each path change and request once, in order', () {
    final log = TunnelPathLog();
    final relay = {'at': '2026-11-16T09:00:00Z', 'path': 'relay (nyc)'};
    final direct = {'at': '2026-11-16T09:00:05Z', 'path': 'direct (internet)'};
    final listing = {
      'at': '2026-11-16T09:00:01Z',
      'route': 'files',
      'status': 200,
      'headersMs': 120.5,
      'bodyMs': 340.25,
      'bytes': 12345,
    };

    expect(log.lines(status(changes: [relay], requests: [listing])), [
      'path: relay (nyc) at 2026-11-16T09:00:00.000Z',
      'request files 200: headers 120.5 ms, body 340.25 ms, 12345 bytes',
    ]);
    expect(log.lines(status(changes: [relay], requests: [listing])), isEmpty);
    expect(log.lines(status(changes: [relay, direct], requests: [listing])), [
      'path: direct (internet) at 2026-11-16T09:00:05.000Z',
    ]);

    log.reset();
    expect(log.lines(status(changes: [relay])), hasLength(1));
  });

  test('ignores entries it cannot read', () {
    final log = TunnelPathLog();
    expect(log.lines({'pathChanges': 'nope', 'requests': null}), isEmpty);
    expect(
      log.lines(
        status(
          changes: [
            {'path': 'relay'},
          ],
        ),
      ),
      isEmpty,
    );
  });

  test('summarizes path, pings and the phone NAT in one line', () {
    final peerStatus = {
      'upstream': {'path': 'relay', 'relayRegion': 'nyc'},
      'network': {
        'udp': true,
        'mappingVariesByDestination': 'yes',
        'upnp': 'no',
        'natpmp': 'no',
        'pcp': 'unknown',
        'preferredRelayLatencyMs': 18.2,
      },
    };
    final ping = {
      'tunnel': {
        'sent': 3,
        'received': 3,
        'minMs': 41.2,
        'avgMs': 44.5,
        'path': 'relay (nyc)',
      },
      'tcp': {'sent': 3, 'received': 2, 'minMs': 43.1, 'avgMs': 47.5},
    };
    expect(
      TunnelPathLog.summary(peerStatus, ping),
      'summary: path relay (nyc); '
      'tunnel ping 3/3 min 41.2 avg 44.5 ms via relay (nyc); '
      'tcp ping 2/3 min 43.1 avg 47.5 ms; '
      'nat udp=true mapping-varies-by-destination=yes upnp=no nat-pmp=no '
      'pcp=unknown; relay latency 18.2 ms',
    );
  });

  test('a summary never carries the bridge error text', () {
    final line = TunnelPathLog.summary(
      {
        'upstream': {'path': 'direct', 'network': 'internet'},
        'network': null,
      },
      {
        'tunnel': null,
        'tcp': {
          'sent': 3,
          'received': 0,
          'minMs': 0,
          'avgMs': 0,
          'error': 'dial 100.64.0.7:80 failed',
        },
      },
    );
    expect(
      line,
      'summary: path direct (internet); tunnel ping no node; '
      'tcp ping 0/3 no answer; nat unknown',
    );
  });

  test('the stub and a stopped bridge report no path', () async {
    final stub = TunnelBackend(healthProbe: () => null, onCredentials: (_) {});
    expect((await stub.peerStatusJson())['upstream'], isNull);
    expect((await stub.pingJson(3))['tunnel'], isNull);
    final tunnel = EmbeddedTunnel();
    expect((await tunnel.peerStatus())['state'], 'Stopped');
    expect(((await tunnel.ping())['tcp'] as Map)['sent'], 0);
  });
}
