/// Stand-in for platforms without a native tailnet node, including the web
/// build. A browser cannot join the tailnet.
library;

/// Whether this platform loads the native bridge. Always false here.
const bool tunnelIsSupported = false;

/// Always stopped.
Future<Map<String, dynamic>> tunnelStatusJson() async => const {
  'state': 'Stopped',
  'tailnetIPs': <String>[],
  'port': 0,
  'error': '',
};

/// No node, so no path to report.
Future<Map<String, dynamic>> tunnelPeerStatusJson() async => const {
  'state': 'Stopped',
  'upstream': null,
  'network': null,
  'pathChanges': <Object>[],
  'requests': <Object>[],
};

/// No node to ping.
Future<Map<String, dynamic>> tunnelPingJson(int count) async => const {
  'tunnel': null,
  'tcp': {'sent': 0, 'received': 0, 'minMs': 0, 'avgMs': 0, 'error': 'no node'},
};

/// No proxy on this platform.
Future<String?> tunnelProxyUrl(
  String upstream, {
  required String certSha256,
  String host = '',
}) async => null;

/// No proxy on this platform.
Future<String?> tunnelBackgroundProxyUrl(
  String upstream, {
  required String certSha256,
  String host = '',
}) async => null;

/// Does nothing.
Future<void> tunnelStopBackground() async {}

/// Does nothing.
Future<void> tunnelReconnect() async {}

/// Does nothing.
Future<void> tunnelWarm(
  String upstream, {
  required String certSha256,
  String host = '',
}) async {}

/// Does nothing.
Future<void> tunnelEnroll({
  required String controlUrl,
  required String authKey,
  required String upstream,
  required String certSha256,
  String host = '',
}) async {}

/// Does nothing: there is no node to forget.
Future<void> tunnelForget({String host = ''}) async {}

/// Does nothing.
void tunnelWatch(void Function(Future<void> reconnected) onResume) {}
