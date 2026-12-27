// cspell:words ffi

/// `dart:ffi` binding to the Go bridge built by `hook/build.dart`, and the
/// foreground lifecycle around it (#1881).
///
/// The `@Native` functions resolve against the code asset the hook emits for
/// this library, so there is no `DynamicLibrary.open` and no path per
/// platform. Starting and stopping the node run in a helper isolate: joining
/// the tailnet blocks, and the UI isolate must not.
///
/// iOS, Android, Linux, and Windows call into the bridge (#1881, #4097,
/// #5677). macOS and web builds report the tunnel unavailable and never look
/// the symbols up (#2877). The app's node belongs to the foreground.
/// Coming back from the background keeps a node that still works and restarts
/// one that does not (#3882). A background run starts a node of its own for as
/// long as it lasts (#5566).
library;

import 'dart:async';
import 'dart:convert';
import 'dart:developer' as developer;
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:ffi/ffi.dart';
import 'package:flutter/widgets.dart';
import 'package:path_provider/path_provider.dart';
import 'package:tailnet_flutter/services/embedded_tunnel.dart'
    show tunnelHealthProbe;
import 'package:tailnet_flutter/services/tunnel_path_log.dart';
import 'package:tailnet_flutter/services/tunnel_resume.dart';
import 'package:tailnet_flutter/services/tunnel_session.dart';
import 'package:tailnet_flutter/services/tunnel_token_client.dart';

@Native<
  Int32 Function(
    Pointer<Utf8>,
    Pointer<Utf8>,
    Pointer<Utf8>,
    Pointer<Utf8>,
    Pointer<Utf8>,
    Pointer<Utf8>,
  )
>(
  symbol: 'tailnet_start',
  assetId: 'package:tailnet_flutter/services/embedded_tunnel_io.dart',
)
external int _start(
  Pointer<Utf8> stateDir,
  Pointer<Utf8> controlUrl,
  Pointer<Utf8> authKey,
  Pointer<Utf8> hostname,
  Pointer<Utf8> upstream,
  Pointer<Utf8> certSha256,
);

@Native<
  Int32 Function(
    Pointer<Utf8>,
    Pointer<Utf8>,
    Pointer<Utf8>,
    Pointer<Utf8>,
    Pointer<Utf8>,
    Pointer<Utf8>,
  )
>(
  symbol: 'tailnet_start_background',
  assetId: 'package:tailnet_flutter/services/embedded_tunnel_io.dart',
)
external int _startBackground(
  Pointer<Utf8> stateDir,
  Pointer<Utf8> controlUrl,
  Pointer<Utf8> authKey,
  Pointer<Utf8> hostname,
  Pointer<Utf8> upstream,
  Pointer<Utf8> certSha256,
);

@Native<Pointer<Utf8> Function()>(
  symbol: 'tailnet_token',
  assetId: 'package:tailnet_flutter/services/embedded_tunnel_io.dart',
)
external Pointer<Utf8> _token();

@Native<Void Function()>(
  symbol: 'tailnet_stop',
  assetId: 'package:tailnet_flutter/services/embedded_tunnel_io.dart',
)
external void _stop();

@Native<Void Function()>(
  symbol: 'tailnet_stop_background',
  assetId: 'package:tailnet_flutter/services/embedded_tunnel_io.dart',
)
external void _stopBackground();

@Native<Pointer<Utf8> Function()>(
  symbol: 'tailnet_status',
  assetId: 'package:tailnet_flutter/services/embedded_tunnel_io.dart',
)
external Pointer<Utf8> _status();

@Native<Pointer<Utf8> Function()>(
  symbol: 'tailnet_peer_status',
  assetId: 'package:tailnet_flutter/services/embedded_tunnel_io.dart',
)
external Pointer<Utf8> _peerStatus();

@Native<Pointer<Utf8> Function(Int32)>(
  symbol: 'tailnet_ping',
  assetId: 'package:tailnet_flutter/services/embedded_tunnel_io.dart',
)
external Pointer<Utf8> _ping(int count);

@Native<Void Function(Pointer<Utf8>)>(
  symbol: 'tailnet_free',
  assetId: 'package:tailnet_flutter/services/embedded_tunnel_io.dart',
)
external void _free(Pointer<Utf8> p);

var _watching = false;
final _lifecycle = TunnelLifecycleObserver()..log = _log;
final _session = TunnelSessionManager(
  rootDir: _rootDir,
  startNative: _startNative,
  stopNative: _stopNative,
  stopBackgroundNative: _stopBackgroundNative,
  statusNative: _statusNative,
  healthProbe: () => tunnelHealthProbe,
  onStarted: (port, token, _) {
    tunnelProxyCredentials = (port: port, token: token);
    _startPathLog();
  },
  onStopped: () {
    _stopPathLog();
    tunnelProxyCredentials = null;
  },
  log: _log,
  onWarmError: (error, stack) => developer.log(
    'embedded tunnel did not start',
    name: 'tailnet.tunnel',
    error: error,
    stackTrace: stack,
  ),
);

/// How often a debug build logs the upstream's path and recent requests (#3883).
const _pathLogInterval = Duration(seconds: 30);

/// How many pings each summary line in the debug path log is made from.
const _pathLogPings = 3;
Timer? _pathLogTimer;
final _pathLog = TunnelPathLog();

/// A debug-only timeline of the node's lifecycle (#3882).
void _log(String message) {
  assert(() {
    developer.log(message, name: 'tailnet.tunnel');
    return true;
  }());
}

/// Whether this host OS embeds the native tailnet bridge: iOS, Android,
/// Linux, and Windows (#1881, #4097, #5677). macOS links the stub (#2877).
bool isTunnelPlatformSupported({
  required bool isAndroid,
  required bool isIOS,
  required bool isLinux,
  required bool isWindows,
}) => isAndroid || isIOS || isLinux || isWindows;

bool get _supported => isTunnelPlatformSupported(
  isAndroid: Platform.isAndroid,
  isIOS: Platform.isIOS,
  isLinux: Platform.isLinux,
  isWindows: Platform.isWindows,
);

/// Whether this process is running under `flutter test`.
///
/// Tests must not read, create, or delete the developer's application support
/// `tsnet/` directory or spawn OS processes (`chmod`) inside a widget test's
/// fake clock; tests that exercise session persistence construct
/// [TunnelSessionManager] with a temporary `rootDir` directly.
bool get _inFlutterTest => Platform.environment.containsKey('FLUTTER_TEST');

/// Whether this platform joins the tailnet. True on iOS, Android, Linux,
/// and Windows; false on macOS.
bool get tunnelIsSupported => _supported;

Future<Map<String, dynamic>> tunnelStatusJson() async {
  if (!_supported) {
    return const {
      'state': 'Stopped',
      'tailnetIPs': <String>[],
      'port': 0,
      'error': '',
    };
  }
  return _session.runSerialized(_statusNative);
}

Future<Map<String, dynamic>> tunnelPeerStatusJson() async {
  if (!_supported) {
    return const {
      'state': 'Stopped',
      'upstream': null,
      'network': null,
      'pathChanges': <Object>[],
      'requests': <Object>[],
    };
  }
  // Not serialized: it only reads, and the bridge locks its own state.
  return Isolate.run(() => _readJson(_peerStatus()));
}

Future<Map<String, dynamic>> tunnelPingJson(int count) async {
  if (!_supported) {
    return const {
      'tunnel': null,
      'tcp': {
        'sent': 0,
        'received': 0,
        'minMs': 0,
        'avgMs': 0,
        'error': 'no node',
      },
    };
  }
  return Isolate.run(() => _readJson(_ping(count)));
}

/// In a debug build, logs the upstream's path and the requests the proxy carried
/// every [_pathLogInterval] while the node runs, then pings the upstream
/// [_pathLogPings] times and logs one summary line (#3883). A tick that finds
/// the last one still pinging is skipped. Release builds never start the
/// timer.
void _startPathLog() {
  assert(() {
    _pathLogTimer?.cancel();
    _pathLog.reset();
    var busy = false;
    _pathLogTimer = Timer.periodic(_pathLogInterval, (_) async {
      if (busy) return;
      busy = true;
      try {
        _pathLog.lines(await tunnelPeerStatusJson()).forEach(_log);
        final ping = await tunnelPingJson(_pathLogPings);
        _log(TunnelPathLog.summary(await tunnelPeerStatusJson(), ping));
      } catch (error) {
        _log('path status failed: $error');
      } finally {
        busy = false;
      }
    });
    return true;
  }());
}

void _stopPathLog() {
  _pathLogTimer?.cancel();
  _pathLogTimer = null;
}

Future<String?> tunnelProxyUrl(
  String upstream, {
  required String certSha256,
  String host = '',
}) {
  if (!_supported || _inFlutterTest) return Future<String?>.value();
  return _session.proxyUrl(upstream, certSha256: certSha256, host: host);
}

Future<String?> tunnelBackgroundProxyUrl(
  String upstream, {
  required String certSha256,
  String host = '',
}) {
  if (!_supported || _inFlutterTest) return Future<String?>.value();
  return _session.proxyUrl(
    upstream,
    certSha256: certSha256,
    host: host,
    background: true,
  );
}

Future<void> tunnelStopBackground() {
  if (!_supported || _inFlutterTest) return Future<void>.value();
  return _session.stopBackground();
}

Future<void> tunnelReconnect() {
  if (!_supported || _inFlutterTest) return Future<void>.value();
  return _session.resume();
}

Future<void> tunnelWarm(
  String upstream, {
  required String certSha256,
  String host = '',
}) {
  if (!_supported || _inFlutterTest) return Future<void>.value();
  return _session.warm(upstream, certSha256: certSha256, host: host);
}

Future<void> tunnelEnroll({
  required String controlUrl,
  required String authKey,
  required String upstream,
  required String certSha256,
  String host = '',
}) {
  if (!_supported || _inFlutterTest) return Future<void>.value();
  return _session.enroll(
    controlUrl: controlUrl,
    authKey: authKey,
    upstream: upstream,
    certSha256: certSha256,
    host: host,
  );
}

Future<void> tunnelForget({String host = ''}) {
  if (!_supported || _inFlutterTest) return Future<void>.value();
  return _session.forget(host: host);
}

void tunnelWatch(void Function(Future<void> reconnected) onResume) {
  if (!_supported || _inFlutterTest) return;
  _lifecycle.onReturn = () => onResume(_session.resume());
  if (_watching) return;
  _watching = true;
  WidgetsBinding.instance.addObserver(_lifecycle);
}

Future<(int, String, String)> _startNative({
  required String stateDir,
  required String controlUrl,
  required String authKey,
  required String hostname,
  required String upstream,
  required String certSha256,
  required bool allowAlreadyRunning,
  required bool background,
}) => Isolate.run(
  () => _startBlocking(
    stateDir: stateDir,
    controlUrl: controlUrl,
    authKey: authKey,
    hostname: hostname,
    upstream: upstream,
    certSha256: certSha256,
    allowAlreadyRunning: allowAlreadyRunning,
    background: background,
  ),
);

Future<void> _stopNative() => Isolate.run(_stopBlocking);

/// Waits in the bridge until the background node is gone.
Future<void> _stopBackgroundNative() => Isolate.run(_stopBackgroundBlocking);

Future<Map<String, dynamic>> _statusNative() => Isolate.run(_statusBlocking);

/// Starts the bridge. Returns the proxy port, or -1, the error text, and the
/// token the proxy asks for.
(int, String, String) _startBlocking({
  required String stateDir,
  required String controlUrl,
  required String authKey,
  required String hostname,
  required String upstream,
  required String certSha256,
  required bool allowAlreadyRunning,
  required bool background,
}) {
  final port = using((arena) {
    Pointer<Utf8> native(String value) => value.toNativeUtf8(allocator: arena);
    return (background ? _startBackground : _start)(
      native(stateDir),
      native(controlUrl),
      native(authKey),
      native(hostname),
      native(upstream),
      native(certSha256),
    );
  });
  if (port > 0) return (port, '', _readToken());
  final status = _readStatus();
  if (allowAlreadyRunning) {
    // A second start leaves the node running and returns -1. The status port
    // is the one already listening; the error text is not always filled in.
    final existing = status['port'];
    if (status['state'] == 'Running' && existing is int && existing > 0) {
      return (existing, '', _readToken());
    }
  }
  final error = status['error'] as String? ?? '';
  if (error.isEmpty && status['state'] == 'Running') {
    return (port, 'node already running', '');
  }
  return (port, error, '');
}

String _readToken() {
  final pointer = _token();
  try {
    return pointer.toDartString();
  } finally {
    _free(pointer);
  }
}

void _stopBlocking() => _stop();

void _stopBackgroundBlocking() => _stopBackground();

Map<String, dynamic> _statusBlocking() => _readStatus();

Map<String, dynamic> _readStatus() => _readJson(_status());

/// Decodes a JSON object the bridge returned and frees it.
Map<String, dynamic> _readJson(Pointer<Utf8> pointer) {
  try {
    final decoded = jsonDecode(pointer.toDartString());
    if (decoded is Map<String, dynamic>) return decoded;
    return const {'state': 'Stopped', 'error': 'bridge JSON was not an object'};
  } finally {
    _free(pointer);
  }
}

/// `tsnet/` in the app's own support directory, which on Windows is under
/// `%APPDATA%`.
Future<Directory> _rootDir() async {
  final support = await getApplicationSupportDirectory();
  return Directory('${support.path}/tsnet');
}
