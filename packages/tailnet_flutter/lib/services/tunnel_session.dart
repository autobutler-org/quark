/// Per-host persistence and lifecycle state for the embedded tailnet node
/// (#3784).
///
/// Pairing credentials ([DevicePairingStore]) are already keyed by hostAddress.
/// Without matching isolation here, every host on the phone shared one tsnet
/// state directory and one `tunnel.json`, so switching hosts or enrolling a
/// second one either overwrote the first host's node identity or kept dialing
/// the first host's tailnet IP.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:tailnet_flutter/services/tunnel_resume.dart';

/// Saved enrollment for one host's tailnet node.
///
/// The auth key is not stored here: it is single-use, and the node state on
/// disk is what a later start rejoins with.
class TunnelConfig {
  TunnelConfig({
    required this.controlUrl,
    required this.hostname,
    required this.upstream,
    this.certSha256 = '',
  });

  String controlUrl;
  String hostname;
  String upstream;

  /// The hex SHA-256 of the certificate an https [upstream] must present, or
  /// empty when none is pinned (#5655).
  String certSha256;

  /// Takes a new [upstream] and [certSha256], each kept as it is when empty,
  /// and says whether either changed.
  bool update({required String upstream, required String certSha256}) {
    final before = (this.upstream, this.certSha256);
    if (upstream.isNotEmpty) this.upstream = upstream;
    if (certSha256.isNotEmpty) this.certSha256 = certSha256;
    return before != (this.upstream, this.certSha256);
  }

  Map<String, String> toJson() => {
    'controlUrl': controlUrl,
    'hostname': hostname,
    'upstream': upstream,
    'certSha256': certSha256,
  };
}

/// Callback returning the proxy port, error text, and per-run proxy token.
typedef StartNativeTunnel =
    Future<(int, String, String)> Function({
      required String stateDir,
      required String controlUrl,
      required String authKey,
      required String hostname,
      required String upstream,
      required String certSha256,
      required bool allowAlreadyRunning,
      required bool background,
    });

/// Coordinates serialized access to per-host node directories and the single
/// process-wide Go tsnet bridge.
///
/// Every Flutter engine in the process has its own manager over that one
/// bridge. A background run (#5566) asks for its node with
/// `proxyUrl(background: true)` and ends it with [stopBackground], which never
/// touches a node the app started. The app's own start takes over from a
/// background node: the bridge closes that one first.
class TunnelSessionManager {
  TunnelSessionManager({
    required Future<Directory> Function() rootDir,
    required StartNativeTunnel startNative,
    required Future<void> Function() stopNative,
    Future<void> Function()? stopBackgroundNative,
    required Future<Map<String, dynamic>> Function() statusNative,
    Future<bool> Function(String proxyUrl)? Function()? healthProbe,
    void Function(int port, String token, TunnelConfig config)? onStarted,
    void Function()? onStopped,
    void Function(String message)? log,
    void Function(Object error, StackTrace stack)? onWarmError,
    String Function()? generateHostname,
  }) : _rootDir = rootDir,
       _startNative = startNative,
       _stopNative = stopNative,
       _stopBackgroundNative = stopBackgroundNative ?? (() async {}),
       _statusNative = statusNative,
       _healthProbe = healthProbe ?? (() => null),
       _onStarted = onStarted,
       _onStopped = onStopped,
       _log = log,
       _onWarmError = onWarmError,
       _generateHostname = generateHostname ?? defaultHostname;

  final Future<Directory> Function() _rootDir;
  final StartNativeTunnel _startNative;
  final Future<void> Function() _stopNative;
  final Future<void> Function() _stopBackgroundNative;
  final Future<Map<String, dynamic>> Function() _statusNative;
  final Future<bool> Function(String proxyUrl)? Function() _healthProbe;
  final void Function(int port, String token, TunnelConfig config)? _onStarted;
  final void Function()? _onStopped;
  final void Function(String message)? _log;
  final void Function(Object error, StackTrace stack)? _onWarmError;
  final String Function() _generateHostname;

  Future<void> _tail = Future<void>.value();
  var _running = false;

  /// Whether the node [_running] stands for was asked for by a background run.
  var _background = false;

  /// Bumped by [stopBackground], so a background start asked for before it
  /// never begins after it.
  var _backgroundStops = 0;
  var _port = 0;
  String? _activeHost;
  TunnelConfig? _config;

  bool get running => _running;
  int get port => _port;
  String? get activeHost => _activeHost;
  TunnelConfig? get config => _config;

  /// Generates a random tailnet device hostname when enrolling a new node.
  static String defaultHostname() {
    final rand = Random.secure();
    final hex = List.generate(
      4,
      (_) => rand.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
    final prefix = Platform.isLinux || Platform.isWindows
        ? Platform.operatingSystem
        : 'phone';
    return '$prefix-$hex';
  }

  /// Restricts [dir] to owner-only permissions (`0700`) on POSIX hosts.
  static Future<void> restrictDirectory(Directory dir) =>
      _restrictMode(dir.path, '700');

  /// Restricts [file] to owner-only permissions (`0600`) on POSIX hosts.
  static Future<void> restrictFile(File file) =>
      _restrictMode(file.path, '600');

  /// Windows has no modes: the user's profile already keeps other accounts out.
  static Future<void> _restrictMode(String path, String mode) async {
    if (!Platform.isLinux && !Platform.isMacOS) return;
    try {
      await Process.run('chmod', [mode, path]);
    } on ProcessException {
      // Best effort: hosts without chmod keep the process default.
    }
  }

  /// Directory where state and `tunnel.json` live for [host].
  ///
  /// Non-empty hosts live under `hosts/<base64url(host)>` so they cannot
  /// collide with legacy root-level `state/` + `tunnel.json` or with the
  /// fallback `default/` bucket used when callers omit [host].
  static Directory hostDir(Directory root, String host) {
    if (host.isEmpty) {
      return Directory('${root.path}/default');
    }
    final key = base64Url.encode(utf8.encode(host));
    return Directory('${root.path}/hosts/$key');
  }

  /// Path to the tsnet state directory inside [dir].
  static String statePath(Directory dir) => '${dir.path}/state';

  Future<T> _serialized<T>(Future<T> Function() action) {
    final next = _tail.then((_) => action());
    // Keep the queue alive even if a call throws, while surfacing the error on
    // the returned future.
    _tail = next.then<void>((_) {}, onError: (_) {});
    return next;
  }

  /// Serializes [action] after pending lifecycle calls.
  Future<T> runSerialized<T>(Future<T> Function() action) =>
      _serialized(action);

  /// Returns the loopback proxy URL for [host], starting its stored node if
  /// needed, or null when [host] has no saved node state on disk.
  ///
  /// With [background] the node is a background run's, which [stopBackground]
  /// ends. One the app already has running is used as it is and left alone.
  Future<String?> proxyUrl(
    String upstream, {
    String certSha256 = '',
    String host = '',
    bool background = false,
  }) {
    final stops = _backgroundStops;
    bool isStopped() => background && stops != _backgroundStops;
    return _serialized(() async {
      if (isStopped()) return null;
      // The app never relies on a background run's node: starting its own
      // makes the bridge close that one.
      if (_running && _background && !background) _forgetNode();
      if (_running && _activeHost != host) {
        await _stop();
      }
      final root = await _rootDir();
      final dir = hostDir(root, host);
      await _migrateLegacyIfNeeded(root, dir, upstream: upstream, host: host);
      if (!await _hasState(dir)) return null;
      await _ensureDir(root, dir, host);
      final cfg = await _load(dir);
      await _update(dir, cfg, upstream: upstream, certSha256: certSha256);
      if (isStopped()) return null;
      if (!_running) {
        final (port, _) = await _start(
          host: host,
          stateDir: statePath(dir),
          config: cfg,
          authKey: '',
          allowAlreadyRunning: true,
          background: background,
        );
        if (port <= 0) return null;
      }
      return 'http://127.0.0.1:$_port';
    });
  }

  /// Ends the node a background run started, or its start, and completes once
  /// it is gone. Leaves alone a node the app started or took over.
  ///
  /// It does not wait its turn behind a start that is still going on, which
  /// can take a minute: it tells the bridge at once, and again every
  /// [_backgroundStopRetry] in case that start had not reached the bridge yet.
  Future<void> stopBackground() async {
    _backgroundStops++;
    var isDone = false;
    final cleaned = _serialized(() async {
      if (_background) _forgetNode();
      await _stopBackgroundNative();
    }).whenComplete(() => isDone = true);
    while (!isDone) {
      await Future.any([
        cleaned,
        _stopBackgroundNative().then(
          (_) => Future<void>.delayed(_backgroundStopRetry),
        ),
      ]);
    }
  }

  static const _backgroundStopRetry = Duration(milliseconds: 250);

  /// Pre-warms the stored node for [host], or stops whichever node is running
  /// when [upstream] is empty.
  Future<void> warm(
    String upstream, {
    String certSha256 = '',
    String host = '',
  }) {
    return _serialized(() async {
      try {
        if (upstream.isEmpty) {
          await _stop();
          return;
        }
        if (_running && _activeHost != host) {
          await _stop();
        }
        final root = await _rootDir();
        final dir = hostDir(root, host);
        await _migrateLegacyIfNeeded(root, dir, upstream: upstream, host: host);
        // The first key comes from enroll. Until that has left state on disk
        // there is nothing here to rejoin.
        if (!await _hasState(dir)) return;
        await _ensureDir(root, dir, host);
        final cfg = await _load(dir);
        await _update(dir, cfg, upstream: upstream, certSha256: certSha256);
        if (!_running) {
          await _start(
            host: host,
            stateDir: statePath(dir),
            config: cfg,
            authKey: '',
            allowAlreadyRunning: true,
          );
        }
      } catch (error, stack) {
        _onWarmError?.call(error, stack);
      }
    });
  }

  /// Enrolls [host] with a fresh single-use [authKey] and starts its proxy.
  ///
  /// Any running node is stopped first. If starting still fails (including
  /// when the bridge reports a node is already running), this throws without
  /// overwriting an existing `tunnel.json` in [host]'s directory.
  ///
  /// Node state belongs to the control server that issued it, so a new
  /// [controlUrl] starts from an empty state directory. The old one is put
  /// back when starting fails: a phone away from home keeps the node it has.
  Future<void> enroll({
    required String controlUrl,
    required String authKey,
    required String upstream,
    String certSha256 = '',
    String host = '',
  }) {
    return _serialized(() async {
      final root = await _rootDir();
      final dir = hostDir(root, host);
      await _ensureDir(root, dir, host);
      final existing = await _load(dir);
      final next = TunnelConfig(
        controlUrl: controlUrl,
        hostname: existing.hostname,
        upstream: upstream,
        certSha256: certSha256,
      );
      if (_running) await _stop();
      final state = Directory(statePath(dir));
      final previous = Directory('${state.path}.previous');
      final isMoving =
          existing.controlUrl.isNotEmpty && existing.controlUrl != controlUrl;
      if (isMoving) {
        if (await previous.exists()) await previous.delete(recursive: true);
        if (await state.exists()) await state.rename(previous.path);
      }
      var isStarted = false;
      try {
        final (port, error) = await _start(
          host: host,
          stateDir: state.path,
          config: next,
          authKey: authKey,
          allowAlreadyRunning: false,
        );
        if (port <= 0) {
          throw StateError('embedded tunnel did not start: $error');
        }
        isStarted = true;
      } finally {
        if (isMoving && !isStarted && await previous.exists()) {
          if (await state.exists()) await state.delete(recursive: true);
          await previous.rename(state.path);
        }
      }
      await _save(dir, next);
      if (await previous.exists()) await previous.delete(recursive: true);
      await _discardMatchingLegacy(root, upstream: upstream, host: host);
    });
  }

  /// Stops and deletes the node state for [host], or wipes all state under
  /// `rootDir` when [host] is empty.
  Future<void> forget({String host = ''}) {
    return _serialized(() async {
      if (host.isEmpty) {
        await _stop();
        final root = await _rootDir();
        if (await root.exists()) {
          await root.delete(recursive: true);
        }
        return;
      }
      if (_running && (_activeHost == host || _activeHost == null)) {
        await _stop();
      }
      // Another engine's background run may still have this state open.
      await _stopBackgroundNative();
      final root = await _rootDir();
      final dir = hostDir(root, host);
      if (await dir.exists()) {
        await dir.delete(recursive: true);
      }
    });
  }

  /// Keeps the running node if its proxy still answers, or restarts it inside
  /// the active host's state directory.
  Future<void> resume() => _serialized(() async {
    final cfg = _config;
    final host = _activeHost;
    if (!_running || cfg == null || host == null) return;
    await resumeTunnelNode(
      port: _port,
      status: _statusNative,
      probe: _healthProbe(),
      log: _log,
      restart: () async {
        final root = await _rootDir();
        final dir = hostDir(root, host);
        await _stop();
        await _start(
          host: host,
          stateDir: statePath(dir),
          config: cfg,
          authKey: '',
          allowAlreadyRunning: true,
        );
      },
    );
  });

  Future<(int, String)> _start({
    required String host,
    required String stateDir,
    required TunnelConfig config,
    required String authKey,
    required bool allowAlreadyRunning,
    bool background = false,
  }) async {
    _log?.call('start');
    final state = Directory(stateDir);
    await state.create(recursive: true);
    await restrictDirectory(state);
    final (port, error, token) = await _startNative(
      stateDir: stateDir,
      controlUrl: config.controlUrl,
      authKey: authKey,
      hostname: config.hostname,
      upstream: config.upstream,
      certSha256: config.certSha256,
      allowAlreadyRunning: allowAlreadyRunning,
      background: background,
    );
    if (port > 0) {
      _port = port;
      _running = true;
      _background = background;
      _activeHost = host;
      _config = config;
      _onStarted?.call(port, token, config);
    }
    _log?.call(port > 0 ? 'started on $port' : 'start failed: $error');
    return (port, error);
  }

  Future<void> _stop() async {
    _log?.call('stop');
    _forgetNode();
    await _stopNative();
    _log?.call('stopped');
  }

  /// Drops this manager's record of its node, without stopping the node.
  void _forgetNode() {
    _onStopped?.call();
    _running = false;
    _background = false;
    _port = 0;
    _activeHost = null;
    _config = null;
  }

  Future<bool> _hasState(Directory dir) async {
    final state = Directory(statePath(dir));
    if (!await state.exists()) return false;
    await for (final _ in state.list()) {
      return true;
    }
    return false;
  }

  File _configFile(Directory dir) => File('${dir.path}/tunnel.json');

  Future<TunnelConfig?> _tryLoadExisting(Directory dir) async {
    final file = _configFile(dir);
    if (!await file.exists()) return null;
    try {
      final json = jsonDecode(await file.readAsString());
      if (json is! Map) return null;
      final hostname = json['hostname'] as String? ?? '';
      return TunnelConfig(
        controlUrl: json['controlUrl'] as String? ?? '',
        hostname: hostname.isEmpty ? _generateHostname() : hostname,
        upstream: json['upstream'] as String? ?? '',
        certSha256: json['certSha256'] as String? ?? '',
      );
    } on FormatException {
      return null;
    }
  }

  Future<TunnelConfig> _load(Directory dir) async {
    final existing = await _tryLoadExisting(dir);
    if (existing != null) return existing;
    return TunnelConfig(
      controlUrl: '',
      hostname: _generateHostname(),
      upstream: '',
    );
  }

  Future<void> _ensureDir(Directory root, Directory dir, String host) async {
    await root.create(recursive: true);
    await restrictDirectory(root);
    if (host.isNotEmpty) {
      final hostsDir = Directory('${root.path}/hosts');
      await hostsDir.create(recursive: true);
      await restrictDirectory(hostsDir);
    }
    await dir.create(recursive: true);
    await restrictDirectory(dir);
  }

  /// Saves [cfg] with a new upstream or certificate pin, stopping a node that
  /// runs with the old ones so the caller starts it again.
  Future<void> _update(
    Directory dir,
    TunnelConfig cfg, {
    required String upstream,
    required String certSha256,
  }) async {
    final changed = cfg.update(upstream: upstream, certSha256: certSha256);
    if (changed && _running) await _stop();
    if (changed || !await _configFile(dir).exists()) await _save(dir, cfg);
  }

  Future<void> _save(Directory dir, TunnelConfig cfg) async {
    await dir.create(recursive: true);
    await restrictDirectory(dir);
    final file = _configFile(dir);
    await file.writeAsString(jsonEncode(cfg.toJson()));
    await restrictFile(file);
    if (_running) {
      _config = cfg;
    }
  }

  Future<void> _migrateLegacyIfNeeded(
    Directory root,
    Directory targetDir, {
    required String upstream,
    required String host,
  }) async {
    if (host.isEmpty || upstream.isEmpty) return;
    if (await _hasState(targetDir)) return;
    if (!await _hasState(root)) return;
    final legacyCfg = await _tryLoadExisting(root);
    if (legacyCfg == null) return;
    if (!_sameUpstream(legacyCfg.upstream, upstream)) return;

    await _ensureDir(root, targetDir, host);
    final legacyState = Directory(statePath(root));
    final targetState = Directory(statePath(targetDir));
    if (await targetState.exists()) {
      await targetState.delete(recursive: true);
    }
    await _moveDirectory(legacyState, targetState);
    await restrictDirectory(targetState);

    final legacyConfig = _configFile(root);
    if (await legacyConfig.exists()) {
      final targetConfig = _configFile(targetDir);
      await _moveFile(legacyConfig, targetConfig);
      await restrictFile(targetConfig);
    }
    _log?.call('migrated legacy state');
  }

  Future<void> _discardMatchingLegacy(
    Directory root, {
    required String upstream,
    required String host,
  }) async {
    if (host.isEmpty || upstream.isEmpty) return;
    final legacyCfg = await _tryLoadExisting(root);
    if (legacyCfg == null || !_sameUpstream(legacyCfg.upstream, upstream)) {
      return;
    }
    final legacyState = Directory(statePath(root));
    if (await legacyState.exists()) {
      await legacyState.delete(recursive: true);
    }
    final legacyConfig = _configFile(root);
    if (await legacyConfig.exists()) {
      await legacyConfig.delete();
    }
  }

  static bool _sameUpstream(String a, String b) {
    String normalize(String value) =>
        value.trim().replaceFirst(RegExp(r'/+$'), '');
    final na = normalize(a);
    final nb = normalize(b);
    return na.isNotEmpty && na == nb;
  }

  static Future<void> _moveDirectory(Directory from, Directory to) async {
    try {
      await from.rename(to.path);
    } on FileSystemException {
      await _copyDirectory(from, to);
      await from.delete(recursive: true);
    }
  }

  static Future<void> _copyDirectory(Directory from, Directory to) async {
    await to.create(recursive: true);
    await for (final entity in from.list(recursive: false)) {
      final name = entity.uri.pathSegments
          .where((segment) => segment.isNotEmpty)
          .last;
      final destPath = '${to.path}/$name';
      if (entity is File) {
        await entity.copy(destPath);
      } else if (entity is Directory) {
        await _copyDirectory(entity, Directory(destPath));
      }
    }
  }

  static Future<void> _moveFile(File from, File to) async {
    try {
      await from.rename(to.path);
    } on FileSystemException {
      await from.copy(to.path);
      await from.delete();
    }
  }
}
