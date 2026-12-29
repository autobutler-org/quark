import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:quark/controllers/connection_controller.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/demo_quark.dart';
import 'package:quark/utils/events_config.dart';
import 'package:quark/services/ws_connect_stub.dart'
    if (dart.library.io) 'package:quark/services/ws_connect_io.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

/// A single file-system mutation event from the server.
class FileEvent {
  final String kind;
  final String path;
  final String? newPath;

  /// The serial of the drive the event happened on, empty for the internal
  /// one.
  final String deviceSerial;

  /// The event's payload, as decoded JSON: the Job for a `job_*` event.
  final Object? data;

  const FileEvent({
    required this.kind,
    required this.path,
    this.newPath,
    this.deviceSerial = '',
    this.data,
  });

  factory FileEvent.fromJson(Map<String, dynamic> json) => FileEvent(
    kind: json['kind'] as String? ?? '',
    path: json['path'] as String? ?? '',
    newPath: json['newPath'] as String?,
    deviceSerial: json['deviceSerial'] as String? ?? '',
    data: json['data'],
  );

  /// Whether this event can change a listing of files or photos: something
  /// uploaded, deleted, moved or created, or access to it changed.
  /// `access_changed` means something was shared or unshared with this
  /// account, or its groups changed, so what it can see may have too.
  /// `resync` means the Quark dropped events this socket was too slow for,
  /// or the socket reconnected and missed whatever was published while it
  /// was down, so anything might have changed. `photos_changed` means an edit
  /// stored beside the photos changed them, such as a corrected capture date
  /// (#4174) that may sort and group them elsewhere.
  bool get changesListing => const {
    'upload',
    'delete',
    'move',
    'new_folder',
    'access_changed',
    'albums_changed',
    'resync',
    'photos_changed',
  }.contains(kind);
}

/// Maintains a WebSocket connection to `GET /api/v1/events` and broadcasts
/// incoming [FileEvent]s to listeners.
///
/// Usage:
/// ```dart
/// final sub = EventsService.instance.events.listen((evt) {
///   if (evt.kind == 'upload' || evt.kind == 'delete') {
///     refresh();
///   }
/// });
/// // on dispose:
/// sub.cancel();
/// ```
class EventsService {
  EventsService._();
  static final EventsService instance = EventsService._();

  final _controller = StreamController<FileEvent>.broadcast();

  /// The Quark's events, plus a `resync` of this service's own each time
  /// [reconnects] fires: events published while the socket was down are
  /// gone, and a rollout drops every client's socket at once.
  Stream<FileEvent> get events => _controller.stream;

  /// One signal per burst of [events] that can change a listing (see
  /// [FileEvent.changesListing]), for a page that reloads its whole listing
  /// rather than filtering by path, such as Photos.
  ///
  /// A conversion job, a restore or a dropped socket sends `upload` and
  /// `resync` events in bursts, and a reload per event reloaded the page
  /// every few hundred ms while it sat idle (#3448). Each listener gets its
  /// own stream; see [coalesceListingChanges] for the timing.
  Stream<void> get listingChanges => coalesceListingChanges(events);

  /// Signals once [quiet] has passed with no further listing-changing event
  /// from [source], or [maxWait] after the first of them, whichever comes
  /// first, so a burst of N events costs one reload and a steady stream one
  /// per [maxWait]. Canceling the subscription drops a pending signal.
  static Stream<void> coalesceListingChanges(
    Stream<FileEvent> source, {
    Duration quiet = EventsConfig.refreshQuiet,
    Duration maxWait = EventsConfig.refreshMaxWait,
  }) {
    late final StreamController<void> out;
    StreamSubscription<FileEvent>? sub;
    Timer? quietTimer;
    Timer? maxTimer;
    void cancelTimers() {
      quietTimer?.cancel();
      maxTimer?.cancel();
      quietTimer = maxTimer = null;
    }

    void flush() {
      cancelTimers();
      out.add(null);
    }

    out = StreamController<void>(
      onListen: () => sub = source.listen((event) {
        if (!event.changesListing) return;
        quietTimer?.cancel();
        quietTimer = Timer(quiet, flush);
        maxTimer ??= Timer(maxWait, flush);
      }),
      onCancel: () {
        cancelTimers();
        return sub?.cancel();
      },
    );
    return out.stream;
  }

  final _connections = StreamController<void>.broadcast();

  /// Fires each time the socket opens, reconnects included.
  ///
  /// The Quark closes an account's socket without sending the event that
  /// caused it when that account is promoted, demoted, turned off or deleted,
  /// so anything that depends on the account refreshes here as well.
  Stream<void> get connections => _connections.stream;

  final _reconnects = StreamController<void>.broadcast();

  /// Fires each time the socket opens again after the first time since
  /// [start].
  ///
  /// Events published while the socket was down are gone, so a listing that
  /// follows events reloads here. The first connection is left out: a page
  /// already loads on its own when it opens.
  Stream<void> get reconnects => _reconnects.stream;
  bool _hasConnected = false;

  /// Opens the socket. A test swaps in a fake channel.
  @visibleForTesting
  static WebSocketChannel Function(Uri uri, {Map<String, dynamic>? headers})
  connectChannel = connectLocalTrustWs;

  /// The socket address for the Quark at [base]: `/api/v1/events` with `ws`
  /// for an `http` Quark and `wss` for an `https` one, and [token] in the
  /// query when there is one. [token] is null for a cookie session: the
  /// browser sends the `session` cookie with the handshake.
  ///
  /// A [base] with no server of its own, the web build's `/`, is resolved
  /// against [page] (the page's own address, [Uri.base] by default) first.
  /// Unlike an HTTP request, a socket address is not resolved by the browser,
  /// so `/` alone would become `ws://api/v1/events` (#4521).
  ///
  /// [pushDevice] tells the Quark which push device this socket belongs to
  /// (see [EventsService.pushDevice]).
  ///
  /// api: GET /api/v1/events
  @visibleForTesting
  static Uri eventsUri(
    Uri base, {
    String? token,
    String? pushDevice,
    Uri? page,
  }) {
    final origin = base.hasAuthority
        ? base
        : (page ?? Uri.base).resolveUri(base);
    final httpUri = origin.resolve('$apiBasePath/events');
    return httpUri.replace(
      scheme: httpUri.scheme == 'https' ? 'wss' : 'ws',
      queryParameters: token == null && pushDevice == null
          ? null
          : {'token': ?token, 'pushDevice': ?pushDevice},
    );
  }

  String? _pushDevice;

  /// The id this Mac takes pushes under, or null when it takes none.
  ///
  /// The Quark sends no push to a Mac whose socket names it: the app is open
  /// and shows its own alert (#5901). Setting it reconnects an open socket.
  String? get pushDevice => _pushDevice;
  set pushDevice(String? id) {
    if (id == _pushDevice) return;
    _pushDevice = id;
    if (_channel != null) _onTokenChanged();
  }

  WebSocketChannel? _channel;
  StreamSubscription<dynamic>? _sub;
  Timer? _reconnectTimer;
  bool _disposed = false;
  bool _listeningForToken = false;
  int _attempt = 0;

  /// The address the last [_connect] aimed at.
  String? _connectedTo;

  /// Rolls the reconnect jitter. A test swaps in a fixed one.
  @visibleForTesting
  static Random random = Random();

  /// How long to wait before reconnect attempt [attempt], counting from 0.
  ///
  /// The delay doubles from [EventsConfig.reconnectBase] up to
  /// [EventsConfig.reconnectCap], so a Quark that is down, or a token it
  /// rejects, is not retried every second forever. Each delay is then spread
  /// by [EventsConfig.reconnectJitter] either way: after a restart every app
  /// loses its socket in the same instant, and without the spread they all
  /// reconnect, and refresh, in the same instant too (#2763).
  @visibleForTesting
  static Duration reconnectDelay(int attempt, Random random) {
    final base = EventsConfig.reconnectBase.inMilliseconds;
    final cap = EventsConfig.reconnectCap.inMilliseconds;
    // Doubling stops at the cap, which also keeps the shift from overflowing.
    var delay = base;
    for (var i = 0; i < attempt && delay < cap; i++) {
      delay *= 2;
    }
    final spread = EventsConfig.reconnectJitter * (2 * random.nextDouble() - 1);
    return Duration(milliseconds: (min(delay, cap) * (1 + spread)).round());
  }

  /// Start the WebSocket connection. Safe to call multiple times — no-ops if
  /// already connected. Call [stop] first if you want to force a reconnect.
  void start() {
    _disposed = false;
    // The endpoint sits behind requireAuth, so a token appearing (login) or
    // changing (re-login as another user) has to drive a reconnect.
    if (!_listeningForToken) {
      AppSettings.instance.sessionTokenNotifier.addListener(_onTokenChanged);
      ConnectionController.instance.addListener(_onConnectionChanged);
      _listeningForToken = true;
    }
    if (_channel != null) return;
    _connect();
  }

  /// Stop the connection and cancel any pending reconnect.
  void stop() {
    _disposed = true;
    if (_listeningForToken) {
      AppSettings.instance.sessionTokenNotifier.removeListener(_onTokenChanged);
      ConnectionController.instance.removeListener(_onConnectionChanged);
      _listeningForToken = false;
    }
    _reconnectTimer?.cancel();
    _sub?.cancel();
    _channel?.sink.close();
    _channel = null;
    _attempt = 0;
    _hasConnected = false;
  }

  /// Drops any existing connection and reconnects with the current token.
  void _onTokenChanged() {
    if (_disposed) return;
    _reconnectTimer?.cancel();
    _sub?.cancel();
    _channel?.sink.close();
    _channel = null;
    _attempt = 0;
    if (AppSettings.instance.sessionToken != null) _connect();
  }

  /// Reconnects when the app moves between the Quark's home and remote-access
  /// address (#1880): a socket held open on the address that stopped
  /// answering would otherwise sit dead until it timed out.
  void _onConnectionChanged() {
    if (activeBaseUrl != _connectedTo) _onTokenChanged();
  }

  /// api: GET /api/v1/events
  void _connect() {
    if (_disposed) return;
    final host = activeBaseUrl;
    _connectedTo = host;
    // The demo Quark sends no events, and demo mode opens no sockets (#5668).
    if (host == demoHostAddress) return;
    if (host == null) {
      // No host configured — don't schedule reconnect; caller must call start()
      // again once a host is set (e.g. from AppSettings change listener).
      return;
    }

    if (AppSettings.instance.sessionToken == null) {
      // Unauthenticated: the server would answer the upgrade with a 401. The
      // router lets us reach this page with no token when the quark is
      // unreachable, so wait for _onTokenChanged rather than hammering it.
      debugPrint('[EventsService] no session token — deferring connect');
      return;
    }

    final token = AppSettings.instance.bearerToken;
    try {
      final wsUri = eventsUri(
        apiBaseUri,
        token: token,
        pushDevice: _pushDevice,
      );
      // connectLocalTrustWs is resolved at compile time:
      //   - dart.library.io  → ws_connect_io.dart  (native: trusts local self-signed certs)
      //   - otherwise        → ws_connect_stub.dart (web: browser handles cert trust)
      // The token goes in both the query (the only option on web) and the
      // Authorization header (ignored on web); requireAuth accepts either.
      final channel = connectChannel(
        wsUri,
        headers: {if (token != null) 'Authorization': 'Bearer $token'},
      );
      _channel = channel;

      // The connect failure (bad TLS, 401, refused) surfaces on `ready`. Without
      // awaiting it the rejection is an unhandled async error that crashes into
      // the Flutter error handler instead of our reconnect path.
      channel.ready
          .then((_) {
            if (!identical(channel, _channel)) return;
            debugPrint('[EventsService] connected to ${_redact(wsUri)}');
            _connections.add(null);
            if (_hasConnected) {
              _reconnects.add(null);
              // Most listeners follow [events] alone and already reload on
              // the Quark's own resync, so a reconnect reaches them as one.
              _controller.add(const FileEvent(kind: 'resync', path: ''));
            }
            _hasConnected = true;
          })
          .catchError((Object e) {
            debugPrint('[EventsService] connect failed: $e');
            _onDisconnect(channel);
          });

      _sub = channel.stream.listen(
        (data) {
          // A message, not just an open socket, proves the Quark is serving
          // this connection, so only then does the backoff start over.
          _attempt = 0;
          try {
            final json = jsonDecode(data as String) as Map<String, dynamic>;
            _controller.add(FileEvent.fromJson(json));
          } catch (_) {
            // Ignore malformed frames
          }
        },
        onError: (_) => _onDisconnect(channel),
        onDone: () => _onDisconnect(channel),
        cancelOnError: false,
      );
    } catch (e) {
      debugPrint('[EventsService] connect error: $e');
      _onDisconnect(_channel);
    }
  }

  /// Tears down [channel] and schedules a retry, ignoring callbacks that arrive
  /// late from a channel we already replaced.
  void _onDisconnect(WebSocketChannel? channel) {
    if (channel != null && !identical(channel, _channel)) return;
    _sub?.cancel();
    _sub = null;
    _channel = null;
    _scheduleReconnect();
  }

  void _scheduleReconnect() {
    if (_disposed) return;
    _reconnectTimer?.cancel();
    _reconnectTimer = Timer(reconnectDelay(_attempt++, random), _connect);
  }

  /// Strips the token from a URI so it never reaches the logs.
  static String _redact(Uri uri) => uri.queryParameters.containsKey('token')
      ? uri.replace(queryParameters: {'token': 'REDACTED'}).toString()
      : uri.toString();
}
