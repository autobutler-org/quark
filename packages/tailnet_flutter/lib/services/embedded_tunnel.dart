// cspell:words ffi

/// The on-device tailnet node for iOS, Android, Linux, macOS, and Windows
/// (#1881, #4097, #5676, #5677).
///
/// The device joins the tailnet itself, so the user does not install the
/// official Tailscale app. [EmbeddedTunnel.enroll] joins the tailnet and starts
/// a plain HTTP proxy on 127.0.0.1 that dials the upstream, so the app sends
/// its requests to that proxy. The proxy forwards only requests that carry the
/// token it hands this app on each start; `tunnel_token_client.dart` adds it.
///
/// Web builds export the stub, which reports the tunnel unavailable. A browser
/// cannot run a node.
library;

import 'package:flutter/foundation.dart';
import 'package:tailnet_flutter/services/embedded_tunnel_stub.dart'
    if (dart.library.ffi) 'package:tailnet_flutter/services/embedded_tunnel_io.dart'
    as impl;
import 'package:tailnet_flutter/services/enrollment_store.dart';
import 'package:tailnet_flutter/services/tunnel_exception.dart';
import 'package:tailnet_flutter/services/tunnel_status.dart';

/// The header the proxy sets on an answer it wrote itself because the upstream
/// never answered over the tunnel: the dial failed or timed out, or no
/// response headers came in time (#3884). Its value is `timeout` or
/// `unreachable`. The upstream never sets it, so a response carrying it means the
/// remote-access path is down, not that the upstream refused. HTTP header names
/// are case-insensitive; `package:http` hands them back lowercase.
/// `cmd/tsnetbridge/proxy.go` names the same one.
const tunnelUnavailableHeader = 'x-tailnet-proxy-unavailable';

/// The running proxy's port and the token it asks for.
typedef TunnelProxyCredentials = ({int port, String token});

/// The app's embedded tailnet node and its local proxy.
///
/// Create one and keep it for the life of the app: there is one native node per
/// process, whichever instance or Flutter engine started it, and two instances
/// would stop each other's. The app's node belongs to the foreground:
/// [watchLifecycle] checks it when the app comes back. A background run without
/// the app on screen starts one for itself with [backgroundProxyUrl] and ends
/// it with [stopBackground]. The app opening meanwhile takes over: its own
/// start closes the background node first, so two never run from the same saved
/// state (#5566).
class EmbeddedTunnel {
  /// Creates the app's tunnel. Nothing starts until [enroll], [warm], or
  /// [proxyUrl].
  ///
  /// [enrollmentStore] keeps each host's enrollment; the default is a file
  /// under the application support directory.
  EmbeddedTunnel({EnrollmentStore? enrollmentStore}) {
    _backend = impl.TunnelBackend(
      enrollmentStore: enrollmentStore,
      healthProbe: () => healthProbe,
      onCredentials: (credentials) => _proxyCredentials = credentials,
    );
  }

  late final impl.TunnelBackend _backend;

  /// Asks the upstream something cheap through the proxy at the URL it is
  /// given, and says whether it answered. A return to the foreground keeps a
  /// running node this answers through and restarts any other (#3882). Null
  /// keeps any running node.
  Future<bool> Function(String proxyUrl)? healthProbe;

  /// Called by [reportUnavailable]. Point it at the app's connection check.
  void Function()? onUnavailable;

  /// Says the proxy answered with [tunnelUnavailableHeader]: the upstream never
  /// answered over the tunnel (#3884). Pass it to a `TunnelTokenHttpClient`.
  void reportUnavailable() => onUnavailable?.call();

  /// What a request to the proxy needs, or null while it is stopped. Every
  /// start brings a new port and token, so read it for each request.
  TunnelProxyCredentials? get proxyCredentials => _proxyCredentials;
  TunnelProxyCredentials? _proxyCredentials;

  /// Stands in for a running proxy in a test, which cannot start one.
  @visibleForTesting
  set proxyCredentials(TunnelProxyCredentials? value) =>
      _proxyCredentials = value;

  /// Whether [url] is the running proxy, so a request to it goes through the
  /// tunnel.
  bool carries(Uri url) =>
      _proxyCredentials != null &&
      url.scheme == 'http' &&
      url.host == '127.0.0.1' &&
      url.port == _proxyCredentials!.port;

  /// Whether this platform loads the native bridge.
  static bool get isSupported => impl.tunnelIsSupported;

  /// Whether remote access can run on the device this build is on.
  ///
  /// True on iOS, Android, Linux, macOS, and Windows (#1881, #4097, #5676,
  /// #5677). False on web, where the page is already at whichever address the
  /// browser opened.
  static bool get runsOnDeviceNode => !kIsWeb && isSupported;

  /// The node's current state, once any start or stop under way is done.
  Future<TunnelStatus> status() async =>
      TunnelStatus.fromJson(await _backend.statusJson());

  /// The node's state now, then each change, until the listener cancels.
  ///
  /// It reads the node every [interval], and only while someone listens. It
  /// does not wait for a start, so it reports [TunnelState.starting]. A
  /// background run's node shows up like the app's own. Each call returns a
  /// new single-subscription stream.
  Stream<TunnelStatus> watchStatus({
    Duration interval = const Duration(seconds: 2),
  }) => watchTunnelStatus(
    () async => TunnelStatus.fromJson(await _backend.currentStatusJson()),
    interval: interval,
  );

  /// How traffic to the upstream travels, for debugging slow remote access
  /// (#3883).
  ///
  /// The bridge's JSON as it is: `state`; `upstream`, the upstream's current path
  /// (`path` is `direct`, `relay`, `peer-relay`, `idle` or `unknown`, with
  /// `network` `lan` or `internet` when direct, `relayRegion` when relayed,
  /// `lastHandshake`, `rxBytes`, `txBytes`), or null without a node;
  /// `network`, the phone's last network check (`udp`,
  /// `mappingVariesByDestination`, `upnp`, `natpmp`, `pcp`, each `yes`, `no`
  /// or `unknown`, and `preferredRelayLatencyMs`), or null before the first;
  /// `pathChanges`, the latest moves between direct and relayed with their
  /// times; and `requests`, the latest requests the proxy carried with their
  /// route, status, time to headers and to the end of the body, and size. It
  /// holds no keys, tokens or full addresses. Debug tooling only: never shown
  /// to a user as it is.
  Future<Map<String, dynamic>> peerStatus() => _backend.peerStatusJson();

  /// Pings the upstream [count] times inside the tunnel and over TCP through it
  /// (#3883), and returns the bridge's JSON: `tunnel` and `tcp`, each with
  /// `sent`, `received`, `minMs`, `avgMs`, and `error`; `tunnel` also has
  /// `path`, how the last answer traveled. `tunnel` is null without a node.
  /// Takes up to a few seconds per ping. Debug tooling only.
  Future<Map<String, dynamic>> ping({int count = 5}) =>
      _backend.pingJson(count);

  /// The proxy URL in front of [upstream], or null when this platform has no
  /// node or the phone has not paired with [host] yet.
  ///
  /// [certSha256] is the hex SHA-256 of the certificate an https [upstream]
  /// must present inside the tunnel; the proxy answers for any other with
  /// [tunnelUnavailableHeader] (#5655). It is saved with the node, and a new
  /// one restarts the node. Empty keeps the one saved, so a pin the caller no
  /// longer has is still enforced.
  Future<String?> proxyUrl(
    String upstream, {
    required String certSha256,
    String host = '',
  }) => _backend.proxyUrl(upstream, certSha256: certSha256, host: host);

  /// [proxyUrl] for a background run (#5566): the node it starts lasts until
  /// [stopBackground], or until the app starts its own.
  ///
  /// A node the app already has running in this process is used as it is.
  Future<String?> backgroundProxyUrl(
    String upstream, {
    required String certSha256,
    String host = '',
  }) =>
      _backend.backgroundProxyUrl(upstream, certSha256: certSha256, host: host);

  /// Ends what [backgroundProxyUrl] started, even while it is still
  /// connecting, and completes once that node is gone. Never stops a node the
  /// app started.
  Future<void> stopBackground() => _backend.stopBackground();

  /// Makes sure this app's own node still works, restarting it when it does
  /// not: the check [watchLifecycle] makes on a return to the app, for a
  /// background wake that finds the app still in memory (#5566).
  Future<void> reconnect() => _backend.reconnect();

  /// Copies UDP packets between port 41911 on 127.0.0.1 and the same port on
  /// the upstream, and to no other, for sound the proxy can't carry (#5941).
  ///
  /// Does nothing when it is already open. Ends with [closeVoice] and whenever
  /// the node stops, also to restart. Throws a `TunnelException` with
  /// [TunnelErrorCode.voicePortTaken] when another app holds the port, or
  /// [TunnelErrorCode.voiceFailed] without a running node. Calls to this and
  /// [closeVoice] take effect in the order they are made.
  Future<void> openVoice() => _backend.openVoice();

  /// Ends what [openVoice] started.
  Future<void> closeVoice() => _backend.closeVoice();

  /// Starts the proxy for a node that already has state on disk for [host].
  ///
  /// Called while the phone can still reach the upstream at home. An empty
  /// [upstream] stops the running node: remote access is off, this phone
  /// has paused it, or the active host changed. The first enrollment is
  /// [enroll]. This does not ask the upstream for a key. [certSha256] is as in
  /// [proxyUrl].
  Future<void> warm(
    String upstream, {
    required String certSha256,
    String host = '',
  }) => _backend.warm(upstream, certSha256: certSha256, host: host);

  /// Joins the tailnet for [host] with a freshly issued key and starts the
  /// proxy.
  ///
  /// [authKey] is single-use. Later starts go through [warm] with an empty key
  /// and the state this call leaves on disk. A node already running is stopped
  /// first, and a node that does not start throws a `TunnelException` whose
  /// code says why, so the caller never keeps a pairing it cannot connect with
  /// (#3776). [certSha256] is as in [proxyUrl], except that empty drops a saved
  /// one: this is a new pairing, and the upstream's certificate is not pinned.
  Future<void> enroll({
    required String controlUrl,
    required String authKey,
    required String upstream,
    required String certSha256,
    String host = '',
  }) => _backend.enroll(
    controlUrl: controlUrl,
    authKey: authKey,
    upstream: upstream,
    certSha256: certSha256,
    host: host,
  );

  /// Stops the node and deletes its state for [host] (or all state when [host]
  /// is empty), so nothing on this phone can rejoin that tailnet until a fresh
  /// key is enrolled (#3785).
  ///
  /// Signing out calls this, so the next person to sign in on the phone does
  /// not inherit the last one's node.
  Future<void> forget({String host = ''}) => _backend.forget(host: host);

  /// Checks the node when the app comes back from the background (#3882), and
  /// on a computer when it wakes from sleep (#5679).
  ///
  /// [onResume] is called as the check starts, with a future that completes
  /// once the node is known good or has been restarted, so the caller can
  /// hold its own work until then and run its address check after. A node
  /// that is `Running` and answers [healthProbe] through its proxy
  /// keeps its port and token. Any other is restarted, and the port can
  /// change. An overlay or system prompt (Control Center, Face ID, the share
  /// sheet) is not a return and does nothing.
  void watchLifecycle(void Function(Future<void> reconnected) onResume) =>
      _backend.watch(onResume);
}
