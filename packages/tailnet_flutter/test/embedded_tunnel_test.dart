import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tailnet_flutter/services/embedded_tunnel.dart';
import 'package:tailnet_flutter/services/embedded_tunnel_io.dart' as io;
import 'package:tailnet_flutter/services/embedded_tunnel_stub.dart';

/// The web stand-in, and the JSON the bridge returns.
void main() {
  test('the stub never starts a node', () async {
    expect(tunnelIsSupported, isFalse);
    expect(
      await tunnelProxyUrl(
        'http://100.64.0.1',
        certSha256: '',
        host: 'https://quark-a.local',
      ),
      isNull,
    );
    await tunnelWarm(
      'http://100.64.0.1',
      certSha256: '',
      host: 'https://quark-a.local',
    );
    await tunnelWarm('', certSha256: '');
    await tunnelEnroll(
      controlUrl: 'https://control.example',
      authKey: 'tskey-auth-test',
      upstream: 'http://100.64.0.1',
      certSha256: '',
      host: 'https://quark-a.local',
    );
    await tunnelForget(host: 'https://quark-a.local');
    tunnelWatch((_) => fail('the stub does not watch the app lifecycle'));
    expect(await tunnelStatusJson(), {
      'state': 'Stopped',
      'tailnetIPs': <String>[],
      'port': 0,
      'error': '',
    });
  });

  test('parses a running bridge', () {
    final status = TunnelStatus.fromJson({
      'state': 'Running',
      'tailnetIPs': ['100.64.0.8'],
      'port': 43210,
      'error': '',
    });
    expect(status.state, 'Running');
    expect(status.tailnetIPs, ['100.64.0.8']);
    expect(status.port, 43210);
    expect(status.error, isEmpty);
  });

  test('parses a stopped bridge and a failure', () {
    final stopped = TunnelStatus.fromJson(const {});
    expect(stopped.state, 'Stopped');
    expect(stopped.tailnetIPs, isEmpty);
    expect(stopped.port, 0);

    final failed = TunnelStatus.fromJson({
      'state': 'NeedsLogin',
      'port': 9,
      'error': 'the tailnet rejected the auth key',
    });
    expect(failed.state, 'NeedsLogin');
    expect(failed.error, 'the tailnet rejected the auth key');
  });

  test('enables native tunnel on iOS, Android, Linux, and Windows only', () {
    bool supported({
      bool isAndroid = false,
      bool isIOS = false,
      bool isLinux = false,
      bool isWindows = false,
    }) => io.isTunnelPlatformSupported(
      isAndroid: isAndroid,
      isIOS: isIOS,
      isLinux: isLinux,
      isWindows: isWindows,
    );
    expect(supported(isAndroid: true), isTrue);
    expect(supported(isIOS: true), isTrue);
    expect(supported(isLinux: true), isTrue);
    expect(supported(isWindows: true), isTrue);
    expect(supported(), isFalse);
  });

  test(
    'the public status starts stopped and lifecycle calls are test no-ops',
    () async {
      final onDevice = Platform.isLinux || Platform.isWindows;
      expect(EmbeddedTunnel.isSupported, onDevice);
      expect(EmbeddedTunnel.runsOnDeviceNode, onDevice);
      // On those hosts this asks the real library.
      final status = await EmbeddedTunnel.status();
      expect(status.state, 'Stopped');
      expect(
        await EmbeddedTunnel.proxyUrl(
          'http://100.64.0.1',
          certSha256: '',
          host: 'https://quark-a.local',
        ),
        isNull,
      );
      await EmbeddedTunnel.warm(
        'http://100.64.0.1',
        certSha256: '',
        host: 'https://quark-a.local',
      );
      await EmbeddedTunnel.enroll(
        controlUrl: 'https://control.example',
        authKey: 'tskey-auth-test',
        upstream: 'http://100.64.0.1',
        certSha256: '',
        host: 'https://quark-a.local',
      );
      await EmbeddedTunnel.forget(host: 'https://quark-a.local');
      EmbeddedTunnel.watchLifecycle(
        (_) => fail('watchLifecycle is a no-op under flutter test'),
      );
    },
  );

  testWidgets(
    'tunnel lifecycle calls complete under FakeAsync without touching disk',
    (tester) async {
      await EmbeddedTunnel.forget(host: 'https://quark-a.local');
      await EmbeddedTunnel.warm(
        'http://100.64.0.1',
        certSha256: '',
        host: 'https://quark-a.local',
      );
      expect(
        await EmbeddedTunnel.proxyUrl(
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
