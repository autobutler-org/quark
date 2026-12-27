/// Per-host persistence and lifecycle state for the embedded tailnet node
/// (#3784).
///
/// Each host has its own tsnet state directory and its own enrollment. Sharing
/// them would let a second enrollment overwrite the first host's node identity,
/// or keep dialing the first host's tailnet address.
library;

import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:tailnet_flutter/services/enrollment_store.dart';
import 'package:tailnet_flutter/services/file_enrollment_store.dart';
import 'package:tailnet_flutter/services/tunnel_exception.dart';
import 'package:tailnet_flutter/services/tunnel_resume.dart';

/// What a start of the native node came to: the proxy's port and the token it
/// asks for, or the [error] that kept it from starting.
typedef TunnelStart = ({int port, String token, TunnelException? error});

/// Starts the native node.
typedef StartNativeTunnel =
    Future<TunnelStart> Function({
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
  /// Creates a manager that keeps node state under [rootDir] and enrollments in
  /// [store], by default a [FileEnrollmentStore] under the same directory.
  TunnelSessionManager({
    required Future<Directory> Function() rootDir,
    EnrollmentStore? store,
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
       _store = store ?? FileEnrollmentStore(rootDir),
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
  final EnrollmentStore _store;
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

  /// Whether this manager has a node running.
  bool get running => _running;

  /// The running node's proxy port, or 0.
  int get port => _port;

  /// The host the running node was started for, or null.
  String? get activeHost => _activeHost;

  /// The enrollment the running node was started with, or null.
  TunnelConfig? get config => _config;

  /// Generates a random tailnet device hostname when enrolling a new node.
  static String defaultHostname() {
    final rand = Random.secure();
    final hex = List.generate(
      4,
      (_) => rand.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
    final prefix = Platform.isMacOS
        ? 'mac'
        : Platform.isLinux || Platform.isWindows
        ? Platform.operatingSystem
        : 'phone';
    return '$prefix-$hex';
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
      final dir = FileEnrollmentStore.hostDir(root, host);
      await _migrateLegacyIfNeeded(root, dir, upstream: upstream, host: host);
      if (!await _hasState(dir)) return null;
      await _ensureDir(root, dir, host);
      final cfg = await _refreshed(
        host,
        upstream: upstream,
        certSha256: certSha256,
      );
      if (isStopped()) return null;
      if (!_running) {
        final error = await _start(
          host: host,
          stateDir: statePath(dir),
          config: cfg,
          authKey: '',
          allowAlreadyRunning: true,
          background: background,
        );
        if (error != null) return null;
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
        final dir = FileEnrollmentStore.hostDir(root, host);
        await _migrateLegacyIfNeeded(root, dir, upstream: upstream, host: host);
        // The first key comes from enroll. Until that has left state on disk
        // there is nothing here to rejoin.
        if (!await _hasState(dir)) return;
        await _ensureDir(root, dir, host);
        final cfg = await _refreshed(
          host,
          upstream: upstream,
          certSha256: certSha256,
        );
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
  /// when the bridge reports a node is already running), this throws a
  /// [TunnelException] and keeps the enrollment already saved for [host]. An
  /// enrollment that cannot be saved stops the node and throws
  /// [TunnelErrorCode.stateUnavailable].
  ///
  /// Node state belongs to the control server that issued it, so a new
  /// [controlUrl] starts from an empty state directory. The old one is put
  /// back when enrolling fails: a phone away from home keeps the node it has.
  Future<void> enroll({
    required String controlUrl,
    required String authKey,
    required String upstream,
    String certSha256 = '',
    String host = '',
  }) {
    return _serialized(() async {
      final root = await _rootDir();
      final dir = FileEnrollmentStore.hostDir(root, host);
      await _ensureDir(root, dir, host);
      final saved = await _store.read(host);
      final next = TunnelConfig(
        controlUrl: controlUrl,
        hostname: _hostnameOf(saved),
        upstream: upstream,
        certSha256: certSha256,
      );
      if (_running) await _stop();
      final state = Directory(statePath(dir));
      final previous = Directory('${state.path}.previous');
      final isMoving =
          saved != null &&
          saved.controlUrl.isNotEmpty &&
          saved.controlUrl != controlUrl;
      if (isMoving) {
        if (await previous.exists()) await previous.delete(recursive: true);
        if (await state.exists()) await state.rename(previous.path);
      }
      var isEnrolled = false;
      try {
        final error = await _start(
          host: host,
          stateDir: state.path,
          config: next,
          authKey: authKey,
          allowAlreadyRunning: false,
        );
        if (error != null) throw error;
        try {
          await _store.write(host, next);
        } catch (error) {
          await _stop();
          throw TunnelException(
            TunnelErrorCode.stateUnavailable,
            'saving the enrollment: $error',
          );
        }
        isEnrolled = true;
      } finally {
        if (isMoving && !isEnrolled && await previous.exists()) {
          if (await state.exists()) await state.delete(recursive: true);
          await previous.rename(state.path);
        }
      }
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
        await _store.clear();
        return;
      }
      if (_running && (_activeHost == host || _activeHost == null)) {
        await _stop();
      }
      // Another engine's background run may still have this state open.
      await _stopBackgroundNative();
      final root = await _rootDir();
      final dir = FileEnrollmentStore.hostDir(root, host);
      if (await dir.exists()) {
        await dir.delete(recursive: true);
      }
      await _store.delete(host);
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
        final dir = FileEnrollmentStore.hostDir(root, host);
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

  /// Starts the node, returning why it did not start or null when it did.
  Future<TunnelException?> _start({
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
    await FileEnrollmentStore.restrictDirectory(state);
    final (:port, :token, :error) = await _startNative(
      stateDir: stateDir,
      controlUrl: config.controlUrl,
      authKey: authKey,
      hostname: config.hostname,
      upstream: config.upstream,
      certSha256: config.certSha256,
      allowAlreadyRunning: allowAlreadyRunning,
      background: background,
    );
    if (error == null) {
      _port = port;
      _running = true;
      _background = background;
      _activeHost = host;
      _config = config;
      _onStarted?.call(port, token, config);
    }
    _log?.call(error == null ? 'started on $port' : 'start failed: $error');
    return error;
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

  /// The name [saved] gave this device, or a new one.
  String _hostnameOf(TunnelConfig? saved) =>
      saved == null || saved.hostname.isEmpty
      ? _generateHostname()
      : saved.hostname;

  Future<void> _ensureDir(Directory root, Directory dir, String host) async {
    await root.create(recursive: true);
    await FileEnrollmentStore.restrictDirectory(root);
    if (host.isNotEmpty) {
      final hostsDir = Directory('${root.path}/hosts');
      await hostsDir.create(recursive: true);
      await FileEnrollmentStore.restrictDirectory(hostsDir);
    }
    await dir.create(recursive: true);
    await FileEnrollmentStore.restrictDirectory(dir);
  }

  /// The enrollment saved for [host] with a new upstream or certificate pin.
  ///
  /// When that changes it, saves it and stops a node that runs with the old
  /// one, so the caller starts it again.
  Future<TunnelConfig> _refreshed(
    String host, {
    required String upstream,
    required String certSha256,
  }) async {
    final saved = await _store.read(host);
    final next =
        (saved ??
                const TunnelConfig(controlUrl: '', hostname: '', upstream: ''))
            .updated(
              hostname: _hostnameOf(saved),
              upstream: upstream,
              certSha256: certSha256,
            );
    if (next == saved) return next;
    if (_running) await _stop();
    await _store.write(host, next);
    return next;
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
    final legacyCfg = await FileEnrollmentStore.readFrom(root);
    if (legacyCfg == null) return;
    if (!_sameUpstream(legacyCfg.upstream, upstream)) return;

    await _ensureDir(root, targetDir, host);
    // Saved before the state moves: a crash in between runs this again.
    await _store.write(
      host,
      legacyCfg.updated(hostname: _hostnameOf(legacyCfg)),
    );
    final legacyState = Directory(statePath(root));
    final targetState = Directory(statePath(targetDir));
    if (await targetState.exists()) {
      await targetState.delete(recursive: true);
    }
    await _moveDirectory(legacyState, targetState);
    await FileEnrollmentStore.restrictDirectory(targetState);

    final legacyConfig = FileEnrollmentStore.configFile(root);
    if (await legacyConfig.exists()) await legacyConfig.delete();
    _log?.call('migrated legacy state');
  }

  Future<void> _discardMatchingLegacy(
    Directory root, {
    required String upstream,
    required String host,
  }) async {
    if (host.isEmpty || upstream.isEmpty) return;
    final legacyCfg = await FileEnrollmentStore.readFrom(root);
    if (legacyCfg == null || !_sameUpstream(legacyCfg.upstream, upstream)) {
      return;
    }
    final legacyState = Directory(statePath(root));
    if (await legacyState.exists()) {
      await legacyState.delete(recursive: true);
    }
    final legacyConfig = FileEnrollmentStore.configFile(root);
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
}
