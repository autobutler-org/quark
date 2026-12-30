import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:tailnet_flutter/services/embedded_tunnel_io.dart' as io;
import 'package:tailnet_flutter/services/embedded_tunnel_stub.dart' as stub;
import 'package:tailnet_flutter/services/tunnel_status.dart'
    show watchTunnelStatus;
import 'package:tailnet_flutter/tailnet_flutter.dart';

/// The web stand-in, and the JSON the bridge returns.
void main() {
  test('the stub never starts a node', () async {
    expect(stub.tunnelIsSupported, isFalse);
    final backend = stub.TunnelBackend(
      healthProbe: () => null,
      onCredentials: (_) => fail('the stub has no proxy'),
    );
    expect(
      await backend.proxyUrl(
        'http://100.64.0.1',
        certSha256: '',
        host: 'https://quark-a.local',
      ),
      isNull,
    );
    await backend.warm(
      'http://100.64.0.1',
      certSha256: '',
      host: 'https://quark-a.local',
    );
    await backend.warm('', certSha256: '');
    await backend.openVoice();
    await backend.closeVoice();
    await backend.enroll(
      controlUrl: 'https://control.example',
      authKey: 'tskey-auth-test',
      upstream: 'http://100.64.0.1',
      certSha256: '',
      host: 'https://quark-a.local',
    );
    await backend.forget(host: 'https://quark-a.local');
    backend.watch((_) => fail('the stub does not watch the app lifecycle'));
    expect(await backend.statusJson(), {
      'state': 'Stopped',
      'tailnetIPs': <String>[],
      'port': 0,
      'error': '',
      'errorCode': '',
    });
  });

  test('knows which addresses go through its proxy', () {
    final tunnel = EmbeddedTunnel();
    final url = Uri.parse('http://127.0.0.1:43210/api/v1/chat/rooms/signal/');
    expect(tunnel.carries(url), isFalse, reason: 'nothing is running');
    tunnel.proxyCredentials = (port: 43210, token: 'secret');
    expect(tunnel.carries(url), isTrue);
    for (final other in [
      'http://127.0.0.1:43211/',
      'http://quark.local:43210/',
      'https://127.0.0.1:43210/',
    ]) {
      expect(tunnel.carries(Uri.parse(other)), isFalse, reason: other);
    }
  });

  test('names the failures of the voice port', () {
    expect(
      TunnelErrorCode.fromWire('voice_port_taken'),
      TunnelErrorCode.voicePortTaken,
    );
    expect(
      TunnelErrorCode.fromWire('voice_failed'),
      TunnelErrorCode.voiceFailed,
    );
  });

  test('parses a running bridge', () {
    final status = TunnelStatus.fromJson({
      'state': 'Running',
      'tailnetIPs': ['100.64.0.8'],
      'port': 43210,
      'error': '',
    });
    expect(status.state, TunnelState.running);
    expect(status.tailnetIPs, ['100.64.0.8']);
    expect(status.port, 43210);
    expect(status.error, isEmpty);
  });

  test('parses a stopped bridge and a failure', () {
    final stopped = TunnelStatus.fromJson(const {});
    expect(stopped.state, TunnelState.stopped);
    expect(stopped.tailnetIPs, isEmpty);
    expect(stopped.port, 0);

    final failed = TunnelStatus.fromJson({
      'state': 'NeedsLogin',
      'port': 9,
      'error': 'the tailnet rejected the auth key',
      'errorCode': 'join_failed',
    });
    expect(failed.state, TunnelState.needsLogin);
    expect(failed.error, 'the tailnet rejected the auth key');
    expect(failed.errorCode, TunnelErrorCode.joinFailed);
    expect(stopped.errorCode, isNull);
    expect(
      TunnelStatus.fromJson(const {'error': 'odd'}).errorCode,
      TunnelErrorCode.unknown,
    );
  });

  test('knows every backend state, and says so when it does not', () {
    expect(
      [
        for (final name in [
          'NoState',
          'Starting',
          'NeedsMachineAuth',
          'InUseOtherUser',
        ])
          TunnelState.fromWire(name),
      ],
      [
        TunnelState.starting,
        TunnelState.starting,
        TunnelState.needsMachineAuth,
        TunnelState.unknown,
      ],
    );
  });

  test('says why a start failed', () {
    TunnelErrorCode codeOf(TunnelStatus status) => io.startFailure(status).code;
    expect(
      codeOf(
        const TunnelStatus(
          state: TunnelState.stopped,
          error: 'slow',
          errorCode: TunnelErrorCode.joinTimeout,
        ),
      ),
      TunnelErrorCode.joinTimeout,
    );
    // The bridge records nothing for these two.
    expect(
      codeOf(const TunnelStatus(state: TunnelState.stopped)),
      TunnelErrorCode.stopped,
    );
    expect(
      codeOf(const TunnelStatus(state: TunnelState.running, port: 1)),
      TunnelErrorCode.alreadyRunning,
    );
  });

  test('reports the proxy as unavailable to whoever listens now', () {
    final tunnel = EmbeddedTunnel();
    var reports = 0;
    final report = tunnel.reportUnavailable;
    report();
    tunnel.onUnavailable = () => reports++;
    report();
    expect(reports, 1);
  });

  testWidgets('the status stream gives the state now, then each change', (
    tester,
  ) async {
    var state = TunnelState.stopped;
    var reads = 0;
    final seen = <TunnelState>[];
    final subscription = watchTunnelStatus(() async {
      reads++;
      return TunnelStatus(state: state, tailnetIPs: ['100.64.0.8']);
    }, interval: const Duration(seconds: 1)).listen((s) => seen.add(s.state));
    await tester.pump();
    expect(seen, [TunnelState.stopped]);

    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));
    expect(seen, hasLength(1), reason: 'an unchanged status is not repeated');

    state = TunnelState.running;
    await tester.pump(const Duration(seconds: 1));
    expect(seen, [TunnelState.stopped, TunnelState.running]);

    unawaited(subscription.cancel());
    await tester.pump();
    final before = reads;
    await tester.pump(const Duration(seconds: 5));
    expect(reads, before, reason: 'nobody listens');
  });

  test('enables native tunnel on every native platform', () {
    bool supported({
      bool isAndroid = false,
      bool isIOS = false,
      bool isLinux = false,
      bool isMacOS = false,
      bool isWindows = false,
    }) => io.isTunnelPlatformSupported(
      isAndroid: isAndroid,
      isIOS: isIOS,
      isLinux: isLinux,
      isMacOS: isMacOS,
      isWindows: isWindows,
    );
    expect(supported(isAndroid: true), isTrue);
    expect(supported(isIOS: true), isTrue);
    expect(supported(isLinux: true), isTrue);
    expect(supported(isMacOS: true), isTrue);
    expect(supported(isWindows: true), isTrue);
    expect(supported(), isFalse);
  });

  test(
    'the public status starts stopped and lifecycle calls are test no-ops',
    () async {
      final tunnel = EmbeddedTunnel();
      expect(EmbeddedTunnel.isSupported, isTrue);
      expect(EmbeddedTunnel.runsOnDeviceNode, isTrue);
      // This asks the real library.
      final status = await tunnel.status();
      expect(status.state, TunnelState.stopped);
      expect(await tunnel.watchStatus().first, status);
      expect(tunnel.proxyCredentials, isNull);
      expect(
        await tunnel.proxyUrl(
          'http://100.64.0.1',
          certSha256: '',
          host: 'https://quark-a.local',
        ),
        isNull,
      );
      await tunnel.warm(
        'http://100.64.0.1',
        certSha256: '',
        host: 'https://quark-a.local',
      );
      await tunnel.enroll(
        controlUrl: 'https://control.example',
        authKey: 'tskey-auth-test',
        upstream: 'http://100.64.0.1',
        certSha256: '',
        host: 'https://quark-a.local',
      );
      await tunnel.forget(host: 'https://quark-a.local');
      tunnel.watchLifecycle(
        (_) => fail('watchLifecycle is a no-op under flutter test'),
      );
    },
  );

  testWidgets(
    'tunnel lifecycle calls complete under FakeAsync without touching disk',
    (tester) async {
      final tunnel = EmbeddedTunnel();
      await tunnel.forget(host: 'https://quark-a.local');
      await tunnel.warm(
        'http://100.64.0.1',
        certSha256: '',
        host: 'https://quark-a.local',
      );
      expect(
        await tunnel.proxyUrl(
          'http://100.64.0.1',
          certSha256: '',
          host: 'https://quark-a.local',
        ),
        isNull,
      );
      await tester.pump();
    },
  );
}
