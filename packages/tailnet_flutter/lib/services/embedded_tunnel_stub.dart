/// Stand-in for platforms without a native tailnet node, including the web
/// build. A browser cannot join the tailnet.
library;

import 'package:tailnet_flutter/services/enrollment_store.dart';

/// Whether this platform loads the native bridge. Always false here.
const bool tunnelIsSupported = false;

/// Does nothing on a platform that has no node.
class TunnelBackend {
  /// Takes what the native backend takes, and uses none of it.
  TunnelBackend({
    EnrollmentStore? enrollmentStore,
    required Future<bool> Function(String proxyUrl)? Function() healthProbe,
    required void Function(({int port, String token})? credentials)
    onCredentials,
  });

  /// Always stopped.
  Future<Map<String, dynamic>> statusJson() => currentStatusJson();

  /// Always stopped.
  Future<Map<String, dynamic>> currentStatusJson() async => const {
    'state': 'Stopped',
    'tailnetIPs': <String>[],
    'port': 0,
    'error': '',
    'errorCode': '',
  };

  /// No node, so no path to report.
  Future<Map<String, dynamic>> peerStatusJson() async => const {
    'state': 'Stopped',
    'upstream': null,
    'network': null,
    'pathChanges': <Object>[],
    'requests': <Object>[],
  };

  /// No node to ping.
  Future<Map<String, dynamic>> pingJson(int count) async => const {
    'tunnel': null,
    'tcp': {
      'sent': 0,
      'received': 0,
      'minMs': 0,
      'avgMs': 0,
      'error': 'no node',
    },
  };

  /// No proxy on this platform.
  Future<String?> proxyUrl(
    String upstream, {
    required String certSha256,
    String host = '',
  }) async => null;

  /// No proxy on this platform.
  Future<String?> backgroundProxyUrl(
    String upstream, {
    required String certSha256,
    String host = '',
  }) async => null;

  /// Does nothing.
  Future<void> stopBackground() async {}

  /// Does nothing.
  Future<void> reconnect() async {}

  /// Does nothing.
  Future<void> openVoice() async {}

  /// Does nothing.
  Future<void> closeVoice() async {}

  /// Does nothing.
  Future<void> warm(
    String upstream, {
    required String certSha256,
    String host = '',
  }) async {}

  /// Does nothing.
  Future<void> enroll({
    required String controlUrl,
    required String authKey,
    required String upstream,
    required String certSha256,
    String host = '',
  }) async {}

  /// Does nothing: there is no node to forget.
  Future<void> forget({String host = ''}) async {}

  /// Does nothing.
  void watch(void Function(Future<void> reconnected) onResume) {}
}
