import 'dart:async';
import 'dart:developer' as developer;

import 'package:flutter/foundation.dart';
import 'package:quark/services/app_tunnel.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/auth_service.dart';
import 'package:quark/services/device_pairing_store.dart';
import 'package:quark/services/remote_access_service.dart';
import 'package:quark/utils/connection_config.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/remote_access_config.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:tailnet_flutter/tailnet_flutter.dart';

/// Picks the address the app reaches the active Quark on: its home address,
/// its remote-access address, or neither (#1880).
///
/// A check probes the home address first and the remote-access address
/// second, with the timeouts in [ConnectionConfig]. While either works it
/// checks again every [ConnectionConfig.recheckInterval], so a phone on the
/// remote address moves back home once the home address answers again, and
/// one at home notices having left. While neither answers it retries with a
/// doubling backoff.
///
/// Each successful home check also re-reads `GET /settings/remote-access` and
/// records the Quark's remote address on its [HostEntry], or clears it once
/// remote access is off. That is how an address saved before remote access
/// existed learns one.
///
/// [baseUrl] is what `apiBaseUrl` reads, so every request the app makes
/// follows the switch. [mode] feeds the app bar's [ConnectionIndicator].
///
/// On every native platform (#1881, #4097, #5676, #5677), the remote address
/// is the on-device proxy in front of the Quark's tailnet URL. [embeddedProxy]
/// returns that proxy. Where this build has no on-device node (web), the
/// Quark's private tailnet address is not probed: a browser cannot reach it
/// (#2877, #3779). A proxy the node returns is still probed.
/// While a home check succeeds and this device has no saved pairing, it asks
/// the Quark for a key, [enroll] starts the node, and only then is the pairing
/// stored, so the proxy is up before the device leaves home (#2876). Coming
/// back from the background keeps a node that still answers through its
/// proxy, restarts one that does not, and then checks again (#3882).
/// [whenResumed] lets a page hold its refresh until that check settles, and
/// [whenSettled] also covers the first check of a launch or a newly chosen
/// Quark. An overlay or system prompt is not a return.
///
/// Setting up heals itself (#3776). A stored pairing whose node does not run,
/// or whose key the Quark no longer accepts, is dropped on the next check at
/// home and the phone pairs again in that same check. So is one made before
/// the Quark re-enrolled (remote access switched off and on), which the
/// Quark's new address gives away (#3612). [phoneRemoteAccess] and
/// [phoneRemoteAccessDetail] say where that stands in words a user reads,
/// including the Quark's own refusals, and [setupLog] keeps each step for
/// diagnostics.
///
/// A Quark can move to another connection service (#5660). At home the stored
/// pairing's control server gives that away, even when the Quark's address
/// stays the same, and the phone pairs again there. Away from home, while the
/// old connection still works, [remoteAccessUpdateReady] says so and
/// [updateRemoteAccess] pairs over it, only when the user asks. When the
/// connection service itself stops answering, [connectionServiceUnreachable]
/// turns true after [ConnectionConfig.serviceUnreachableChecks] checks.
///
/// A Quark on the household's own network ([HostEntry.ownTailnet]) never adds
/// this device: the device reaches the remote address over its own network
/// connection, on every platform, and only over https with the certificate
/// pinned at home.
///
/// Pausing remote access on this phone stops only this phone's node. It is
/// remembered across a restart, and it never calls the Quark.
///
/// Signing out calls [forgetDevice], which stops the node and drops this
/// phone's pairing, so the next account to sign in pairs afresh (#3785).
///
/// A phone backup run woken in the background asks for a connection of its own
/// with [connectForRun] and gives it back with [endRun] (#5566). Nothing has
/// called [start] there, so there are no timers, no pairing and no checks
/// after the first.
///
/// Service calls arrive as function parameters defaulting to the real ones,
/// so a test passes fakes and never touches the network.
class ConnectionController extends ChangeNotifier {
  /// Creates a controller talking to the real services unless overridden.
  ConnectionController({
    Future<bool> Function(String address) probe = AuthService.isReachable,
    Future<bool> Function(String address) isTooOld = AuthService.isTooOld,
    Future<RemoteAccessStatus?> Function() readRemoteAccess = _appRemoteAccess,
    HostEntry? Function() activeHost = _appActiveHost,
    Future<void> Function(String hostAddress, String? remoteAddress)
        saveRemoteAddress =
        _appSaveRemoteAddress,
    Future<void> Function(String hostAddress, bool ownTailnet) saveOwnTailnet =
        _appSaveOwnTailnet,
    Future<bool> Function(String controlUrl) isServiceReachable =
        RemoteAccessService.isServiceReachable,
    Future<void> Function(String hostAddress, String household, String nodeName)
        saveSupportInfo =
        _appSaveSupportInfo,
    Listenable? activeHostChanges,
    Future<String?> Function(String upstream, {String host}) embeddedProxy =
        _appProxyUrl,
    bool? hasOnDeviceNode,
    Future<void> Function(String upstream, {String host}) warmEmbeddedTunnel =
        _appWarm,
    Future<void> Function({String host}) forgetEmbeddedTunnel = _appForget,
    Future<String?> Function(String upstream, {String host}) backgroundProxy =
        _appBackgroundProxyUrl,
    Future<void> Function() stopBackgroundTunnel = _appStopBackground,
    Future<void> Function() reconnectEmbeddedTunnel = _appReconnect,
    void Function(void Function(Future<void> reconnected) onResume)
        watchEmbeddedTunnel =
        _appWatchLifecycle,
    Future<PairedDevice> Function() pairDevice = RemoteAccessService.pairDevice,
    Future<StoredPairing?> Function(String host) readPairing =
        DevicePairingStore.readPairing,
    Future<void> Function(String host, StoredPairing pairing) savePairing =
        DevicePairingStore.savePairing,
    Future<void> Function(String host) clearPairing =
        DevicePairingStore.clearPairing,
    Future<StoredPause?> Function(String host) readPause =
        DevicePairingStore.readPause,
    Future<StoredPause?> Function(String host) requirePause =
        DevicePairingStore.requirePause,
    Future<void> Function(String host, StoredPause pause) savePause =
        DevicePairingStore.savePause,
    Future<void> Function(String host) clearPause =
        DevicePairingStore.clearPause,
    Future<void> Function({
          required String controlUrl,
          required String authKey,
          required String upstream,
          String host,
        })
        enroll =
        _appEnroll,
    Future<TunnelStatus?> Function() nodeStatus = _appNodeStatus,
    DateTime Function() now = DateTime.now,
  }) : _probe = probe,
       _isTooOld = isTooOld,
       _readRemoteAccess = readRemoteAccess,
       _activeHost = activeHost,
       _saveRemoteAddress = saveRemoteAddress,
       _saveOwnTailnet = saveOwnTailnet,
       _isServiceReachable = isServiceReachable,
       _saveSupportInfo = saveSupportInfo,
       _embeddedProxy = embeddedProxy,
       _hasOnDeviceNode = hasOnDeviceNode ?? EmbeddedTunnel.isSupported,
       _warmEmbeddedTunnel = warmEmbeddedTunnel,
       _forgetEmbeddedTunnel = forgetEmbeddedTunnel,
       _backgroundProxy = backgroundProxy,
       _stopBackgroundTunnel = stopBackgroundTunnel,
       _reconnectEmbeddedTunnel = reconnectEmbeddedTunnel,
       _watchEmbeddedTunnel = watchEmbeddedTunnel,
       _pairDevice = pairDevice,
       _readPairing = readPairing,
       _savePairing = savePairing,
       _clearPairing = clearPairing,
       _readPause = readPause,
       _requirePause = requirePause,
       _savePause = savePause,
       _clearPause = clearPause,
       _enroll = enroll,
       _nodeStatus = nodeStatus,
       _now = now,
       _activeHostChanges =
           activeHostChanges ?? AppSettings.instance.activeHostNotifier;

  /// The app's one controller.
  static final ConnectionController instance = ConnectionController();

  final Future<bool> Function(String address) _probe;

  /// Whether an address the probe gave up on is a Quark too old for this app.
  final Future<bool> Function(String address) _isTooOld;
  final Future<RemoteAccessStatus?> Function() _readRemoteAccess;
  final HostEntry? Function() _activeHost;
  final Future<void> Function(String hostAddress, String? remoteAddress)
  _saveRemoteAddress;

  /// Records on the saved entry whether the Quark is on the household's own
  /// network (#5660).
  final Future<void> Function(String hostAddress, bool ownTailnet)
  _saveOwnTailnet;

  /// Whether the connection service this phone paired through answers.
  final Future<bool> Function(String controlUrl) _isServiceReachable;

  /// Caches the Quark's support ID on its saved entry (#4543). Empty means
  /// the Quark did not report that half, and the saved one is kept.
  final Future<void> Function(
    String hostAddress,
    String household,
    String nodeName,
  )
  _saveSupportInfo;

  /// Replaces a tailnet URL with the on-device proxy in front of it.
  final Future<String?> Function(String upstream, {String host}) _embeddedProxy;

  /// Whether this platform runs an on-device node. False on web (#3779),
  /// and in a test that says so. A proxy from [_embeddedProxy] is probed either
  /// way.
  final bool _hasOnDeviceNode;

  /// Starts the on-device node, or stops it when the upstream is empty.
  final Future<void> Function(String upstream, {String host})
  _warmEmbeddedTunnel;

  /// Stops the on-device node and deletes its state.
  final Future<void> Function({String host}) _forgetEmbeddedTunnel;

  /// [_embeddedProxy] on a node that lasts only as long as a background run.
  final Future<String?> Function(String upstream, {String host})
  _backgroundProxy;

  /// Ends the node [_backgroundProxy] started, and no other.
  final Future<void> Function() _stopBackgroundTunnel;

  /// Restarts the app's own node if it no longer works.
  final Future<void> Function() _reconnectEmbeddedTunnel;

  /// Registers the check on a return to the foreground. Called once from
  /// [start].
  final void Function(void Function(Future<void> reconnected) onResume)
  _watchEmbeddedTunnel;

  final Future<PairedDevice> Function() _pairDevice;
  final Future<StoredPairing?> Function(String host) _readPairing;
  final Future<void> Function(String host, StoredPairing pairing) _savePairing;
  final Future<void> Function(String host) _clearPairing;
  final Future<StoredPause?> Function(String host) _readPause;

  /// [_readPause], throwing when the phone does not let it be read.
  final Future<StoredPause?> Function(String host) _requirePause;
  final Future<void> Function(String host, StoredPause pause) _savePause;
  final Future<void> Function(String host) _clearPause;
  final Future<void> Function({
    required String controlUrl,
    required String authKey,
    required String upstream,
    String host,
  })
  _enroll;

  /// This phone's node, or null where the app does not embed one.
  final Future<TunnelStatus?> Function() _nodeStatus;
  final DateTime Function() _now;

  /// Fires when the active Quark changes; [AppSettings.activeHostNotifier]
  /// unless a test passes its own.
  final Listenable _activeHostChanges;

  ConnectionMode? _mode;
  String? _remoteHost;
  String? _remoteUrl;
  Timer? _timer;
  Timer? _pauseTimer;
  StoredPause? _pause;
  PhoneRemoteAccess _phone = PhoneRemoteAccess.notSetUp;
  String? _phoneDetail;
  final List<String> _setupLog = [];

  /// Whether a home probe has failed since the current pause. "Until I'm
  /// back" waits for that, then clears on the next probe that succeeds.
  /// Clearing on a probe that is already succeeding would end the pause
  /// before the phone has left.
  bool _awaySincePause = false;
  int _generation = 0;
  Duration _backoff = ConnectionConfig.offlineBackoffInitial;
  bool _started = false;

  /// When [reportRemoteAccessUnavailable] last started a check.
  DateTime? _lastUnavailableCheck;

  RemoteAccessStatus? _quarkStatus;
  DateTime? _quarkStatusAt;
  PairingOutcome? _lastPairing;
  DateTime? _lastPairingAt;
  bool _rePairOnHold = false;
  PhoneNodeState? _nodeState;
  DateTime? _nodeConnectedAt;
  DateTime? _nodeFailedAt;
  bool _testing = false;
  bool _updateReady = false;
  bool _updating = false;
  int _serviceMisses = 0;
  bool _tooOld = false;
  PhoneConnectionTest? _lastTest;

  /// Whether [connectForRun] has asked for a background node that [endRun]
  /// still has to stop.
  bool _hasRunNode = false;

  /// The end of the last background node, going on or done.
  Future<void>? _endingRun;

  /// Completes once the check after a return to the app has settled [mode].
  /// Null while no return is being checked.
  Completer<void>? _resuming;

  /// Completes once the first check of the active Quark has settled [mode].
  /// Null before [start] and once it has.
  Completer<void>? _firstCheck;

  /// Set once the node is back after a return; the next [_set] completes it.
  Completer<void>? _resumeCheck;

  /// What the app was doing when automatic pairing failed, for [Errors].
  static String get _pairAction => 'set up remote access on ${thisDevice()}';

  /// How long "For 1 hour" lasts.
  static const _hour = Duration(hours: 1);

  /// How many steps [setupLog] keeps.
  static const _setupLogLength = 50;

  /// How the active Quark is reached, or null before the first check and
  /// when no Quark is configured.
  ConnectionMode? get mode => _mode;

  /// Whether remote access is paused on this phone only.
  bool get remoteAccessPaused => _pause != null;

  /// Whether this phone's remote access switch reads on: not paused, and
  /// paired or on the way to it. A phone that never paired reads off.
  bool get remoteAccessOnThisPhone =>
      _pause == null && _phone != PhoneRemoteAccess.notSetUp;

  /// Which pause is in effect, or null when this phone is not paused.
  DevicePauseChoice? get pauseChoice => _pause?.choice;

  /// When an hour-long pause ends, or null for any other pause and when not
  /// paused.
  DateTime? get pauseUntil => _pause?.until;

  /// Where remote access on this phone stands.
  PhoneRemoteAccess get phoneRemoteAccess => _phone;

  /// [phoneRemoteAccess] in a sentence for the user, or null while paused
  /// and when the state says it all. Away from home with no pairing this is
  /// [Errors.finishRemoteAccessAtHome].
  String? get phoneRemoteAccessDetail => _pause != null
      ? null
      : _phoneDetail ?? (_mode == ConnectionMode.local ? null : _finishAtHome);

  /// Why this phone's remote access is not working, in [Errors]' words, or
  /// null while it is not [PhoneRemoteAccess.notWorking].
  String? get pairingError =>
      _phone == PhoneRemoteAccess.notWorking ? _phoneDetail : null;

  /// What to tell a user the Quark is out of reach for when it is because
  /// this phone never paired, or null. Only set while offline.
  ///
  /// On the household's own network it says to turn that on here instead, and
  /// for a Quark that answers but is too old, that it needs an update.
  String? get offlineReason => _mode != ConnectionMode.offline
      ? null
      : quarkTooOld
      ? Errors.quarkTooOldForApp
      : ownTailnet && _pause == null
      ? Errors.ownNetworkNeeded()
      : _finishAtHome;

  /// The latest setup steps, oldest first, each stamped with its time. For
  /// the diagnostics a user can send (#3613); never shown as status.
  List<String> get setupLog => List.unmodifiable(_setupLog);

  /// What the Quark last said about its own remote access, read at home, or
  /// null before the first read since the app started (#3613).
  RemoteAccessStatus? get quarkStatus => _quarkStatus;

  /// When [quarkStatus] was read.
  DateTime? get quarkStatusAt => _quarkStatusAt;

  /// How the last attempt to pair this phone ended, or null before one
  /// since the app started (#3613).
  PairingOutcome? get lastPairing => _lastPairing;

  /// When [lastPairing] happened.
  DateTime? get lastPairingAt => _lastPairingAt;

  /// Whether this phone dropped a pairing the Quark no longer accepts and is
  /// waiting until it is home to pair again (#3613).
  bool get rePairOnHold => _rePairOnHold;

  /// What this phone's own remote access was doing when last read, or null
  /// before the first read.
  PhoneNodeState? get nodeState => _nodeState;

  /// When this phone last reached the Quark through remote access, or its
  /// node last read as connected.
  DateTime? get nodeConnectedAt => _nodeConnectedAt;

  /// When this phone's remote access last failed to start or was refused.
  DateTime? get nodeFailedAt => _nodeFailedAt;

  /// Whether the Quark is on a network the household runs itself, so this
  /// device reaches it over its own network connection (#5660).
  bool get ownTailnet => _activeHost()?.ownTailnet ?? false;

  /// Whether the Quark moved to another connection service while this phone
  /// is away from home and still connected, so [updateRemoteAccess] can move
  /// the phone too (#5660).
  bool get remoteAccessUpdateReady =>
      _updateReady && _mode == ConnectionMode.remote;

  /// Whether [updateRemoteAccess] is running.
  bool get isUpdatingRemoteAccess => _updating;

  /// Whether the connection service has not answered this phone over
  /// repeated checks away from home (#5660).
  bool get connectionServiceUnreachable =>
      _mode == ConnectionMode.offline &&
      _pause == null &&
      _serviceMisses >= ConnectionConfig.serviceUnreachableChecks;

  /// Whether the Quark answers but is too old for this app, which can't use it
  /// until it is updated (#5792).
  bool get quarkTooOld => _mode == ConnectionMode.offline && _tooOld;

  /// Whether [testConnection] is running.
  bool get isTesting => _testing;

  /// The last [testConnection] result, or null before the first.
  PhoneConnectionTest? get lastTest => _lastTest;

  String? get _finishAtHome =>
      _phone == PhoneRemoteAccess.notSetUp && _pause == null
      ? Errors.finishRemoteAccessAtHome
      : null;

  /// The remote-access address requests go to instead of the active host's
  /// own, or null to use the active host's.
  ///
  /// Tied to the host it was chosen for, so a switch of Quark never sends a
  /// request to the previous one's remote address, even before the next
  /// check has run.
  String? get baseUrl {
    if (_mode != ConnectionMode.remote) return null;
    final host = _activeHost()?.hostAddress;
    return host != null && host == _remoteHost ? _remoteUrl : null;
  }

  /// Checks now, and again whenever the active Quark changes.
  ///
  /// Does nothing on web: the Quark serves the web app itself, so the page is
  /// already on whichever address the browser used and there is nothing to
  /// switch.
  void start() {
    if (kIsWeb || _started) return;
    _started = true;
    _firstCheck = Completer<void>();
    _watchEmbeddedTunnel(_onResume);
    appTunnel
      ..onUnavailable = reportRemoteAccessUnavailable
      ..healthProbe = _probe;
    _activeHostChanges.addListener(_onHostChanged);
    unawaited(_restore().then((_) => check()));
  }

  /// Holds [whenResumed] until the node is back and a check has settled
  /// [mode]. Not [check]'s whole future: at home that goes on to read the
  /// Quark's remote-access settings, which a page need not wait for.
  void _onResume(Future<void> reconnected) {
    final done = _resuming ?? Completer<void>();
    _resuming = done;
    unawaited(
      done.future.then((_) {
        if (identical(_resuming, done)) _resuming = null;
      }),
    );
    unawaited(() async {
      try {
        await reconnected;
      } catch (_) {
        // A restart that failed leaves the check to say offline.
      }
      _resumeCheck = done;
      await check();
      if (!done.isCompleted) done.complete();
    }());
  }

  /// Completes once the connection check after a return to the app has
  /// settled, at once when none is running, and in any case within
  /// [ConnectionConfig.resumeSettleTimeout]. [AutoRefreshMixin] waits on it so
  /// a page does not refresh against a proxy that is still being checked or
  /// restarted (#3882).
  Future<void> whenResumed() {
    final resuming = _resuming;
    if (resuming == null) return Future<void>.value();
    return resuming.future.timeout(
      ConnectionConfig.resumeSettleTimeout,
      onTimeout: () {},
    );
  }

  /// Completes once [mode] stands for the active Quark as it is reached now:
  /// after the first check since [start] or a change of Quark, and after the
  /// one [whenResumed] waits for. At once when neither is running, and in any
  /// case within [ConnectionConfig.resumeSettleTimeout] (#5564).
  Future<void> whenSettled() => Future.wait([
    whenResumed(),
    if (_firstCheck case final first?)
      first.future.timeout(
        ConnectionConfig.resumeSettleTimeout,
        onTimeout: () {},
      ),
  ]);

  /// Finds a way to the active Quark for a run the phone woke in the
  /// background (#5566): its home address first, then remote access. [mode]
  /// and [baseUrl] say how it went. The caller calls [endRun] once the run is
  /// over, however it ends.
  ///
  /// With no app on screen the remote connection is the run's own. It is not
  /// tried while remote access is paused on this phone, when the phone does
  /// not say whether it is, or before this phone has paired. When the app is
  /// still in memory, its connection is checked and used instead.
  Future<void> connectForRun() async {
    if (kIsWeb) return;
    if (_started) return _checkForRun();
    final generation = ++_generation;
    bool isCurrent() => generation == _generation;
    final host = _activeHost();
    if (host == null) return;
    if (await _reaches(host.hostAddress, ConnectionConfig.lanProbeTimeout)) {
      if (isCurrent()) _set(ConnectionMode.local);
      return;
    }
    if (!isCurrent()) return;
    _set(ConnectionMode.offline);
    final remote = host.remoteAddress;
    if (remote == null || remote.isEmpty) return;
    if (await _isPausedForRun(host.hostAddress) || !isCurrent()) return;
    String? proxy;
    if (host.ownTailnet) {
      proxy = await _remoteRoute(host);
    } else {
      _hasRunNode = true;
      try {
        proxy = await _backgroundProxy(remote, host: host.hostAddress);
      } catch (error) {
        _log('remote access did not start for a background run: $error');
      }
    }
    for (
      var attempt = 0;
      proxy != null &&
          isCurrent() &&
          attempt < ConnectionConfig.runRemoteProbeAttempts;
      attempt++
    ) {
      if (!await _reaches(proxy, ConnectionConfig.remoteProbeTimeout)) continue;
      if (!isCurrent()) return;
      _set(ConnectionMode.remote, host: host.hostAddress, url: proxy);
      return;
    }
    // Nothing answered, so there is nothing to keep it running for.
    if (isCurrent()) await endRun();
  }

  /// Ends the connection [connectForRun] made for a run, also while it is
  /// still connecting, and completes once it is gone. The app's own
  /// connection is never touched.
  ///
  /// [mode] stays as it is: a request still going fails at once on the closed
  /// connection rather than starting over at an address that cannot answer.
  Future<void> endRun() async {
    if (_started) return;
    _generation++;
    if (_hasRunNode) {
      _hasRunNode = false;
      _endingRun = _stopBackgroundTunnel();
    }
    // A second caller waits for the same end.
    await _endingRun;
  }

  /// Clears background-run state left by [connectForRun] between tests.
  @visibleForTesting
  void resetForTest() {
    if (_started) return;
    _generation++;
    _mode = null;
    _remoteHost = null;
    _remoteUrl = null;
    _hasRunNode = false;
    _endingRun = null;
  }

  /// [connectForRun] with the app in memory: the check a return to the app
  /// makes, since its node may not have outlived the time it was suspended.
  Future<void> _checkForRun() {
    _onResume(_reconnectEmbeddedTunnel());
    return whenSettled();
  }

  /// Whether remote access is paused for a background run. A pause that
  /// cannot be read counts as one, and nothing here changes what is stored.
  Future<bool> _isPausedForRun(String host) async {
    try {
      final pause = await _requirePause(host);
      if (pause == null) return false;
      final until = pause.until;
      return pause.choice != DevicePauseChoice.hour ||
          (until != null && until.isAfter(_now()));
    } catch (error) {
      _log('could not read whether remote access is paused: $error');
      return true;
    }
  }

  void _onHostChanged() {
    _firstCheck ??= Completer<void>();
    _timer?.cancel();
    final generation = ++_generation;
    _backoff = ConnectionConfig.offlineBackoffInitial;
    _pauseTimer?.cancel();
    _pause = null;
    _awaySincePause = false;
    _updateReady = false;
    _serviceMisses = 0;
    _tooOld = false;
    _forgetDiagnostics();
    unawaited(() async {
      // Stop any running node from the previous Quark before restoring or
      // probing the newly selected one (#3784).
      try {
        await _warmEmbeddedTunnel('');
      } catch (_) {}
      if (generation != _generation) return;
      await _restore();
      if (generation != _generation) return;
      await check();
    }());
  }

  /// Reads the active Quark's pause and whether this phone paired with it.
  Future<void> _restore() async {
    await _restorePause();
    final host = _activeHost()?.hostAddress;
    final stored = host == null ? null : await _readPairing(host);
    _setPhone(
      stored == null && !ownTailnet
          ? PhoneRemoteAccess.notSetUp
          : PhoneRemoteAccess.ready,
    );
  }

  /// Probes the active Quark's addresses and settles [mode] and [baseUrl].
  ///
  /// A check started later wins: one still waiting on a probe when the host
  /// changes or another check starts drops its answer. One asked for during
  /// [updateRemoteAccess], which takes the connection down for a moment, is
  /// left to the check that ends it.
  Future<void> check() async {
    if (_updating) return;
    _timer?.cancel();
    final generation = ++_generation;
    bool isCurrent() => generation == _generation;

    final host = _activeHost();
    if (host == null) {
      _set(null);
      return;
    }
    // Only an hour that has already run out is cleared here. Awaiting when
    // there is nothing to clear would let a later check steal the first
    // probe from one that is still starting.
    if (_timedPauseElapsed()) {
      await _forgetPause(host.hostAddress);
      if (!isCurrent()) return;
    }

    if (await _reaches(host.hostAddress, ConnectionConfig.lanProbeTimeout)) {
      if (!isCurrent()) return;
      _serviceMisses = 0;
      _set(ConnectionMode.local);
      if (_pause?.choice == DevicePauseChoice.untilHome && _awaySincePause) {
        await _forgetPause(host.hostAddress);
      }
      if (!isCurrent()) return;
      _settled(generation);
      await _learnRemoteAddress(host, generation, isCurrent);
      return;
    }
    if (!isCurrent()) return;

    // Away from home with this phone paused: the node stays stopped, and the
    // remote address is not probed.
    if (_pause?.choice == DevicePauseChoice.untilHome) _awaySincePause = true;
    if (_pause != null) {
      _set(ConnectionMode.offline);
      unawaited(_checkAge([host.hostAddress], isCurrent));
      _settled(generation);
      return;
    }

    final remote = await _remoteRoute(host);
    if (!isCurrent()) return;
    if (remote != null &&
        await _reaches(remote, ConnectionConfig.remoteProbeTimeout)) {
      if (!isCurrent()) return;
      _nodeConnectedAt = _now();
      _serviceMisses = 0;
      _set(ConnectionMode.remote, host: host.hostAddress, url: remote);
      _settled(generation);
      await _lookForUpdate(host, isCurrent);
      return;
    }
    if (!isCurrent()) return;

    _set(ConnectionMode.offline);
    unawaited(_checkService(host, isCurrent));
    unawaited(_checkAge([host.hostAddress, ?remote], isCurrent));
    _schedule(generation, _backoff);
    final doubled = _backoff * 2;
    _backoff = doubled > ConnectionConfig.offlineBackoffMax
        ? ConnectionConfig.offlineBackoffMax
        : doubled;
  }

  /// Where requests to [host] go away from home, or null when this device has
  /// no way there. May throw what the on-device node throws.
  Future<String?> _remoteRoute(HostEntry host) async {
    final remote = host.remoteAddress;
    if (remote == null || remote.isEmpty) return null;
    if (host.ownTailnet) {
      // Any device on whatever network this one is on could answer at that
      // address, so only a certificate check says it is the Quark (#5660).
      return Uri.tryParse(remote)?.scheme == 'https' ? remote : null;
    }
    final proxy = await _embeddedProxy(remote, host: host.hostAddress);
    if (proxy != null && proxy.isNotEmpty) return proxy;
    // No on-device node means this device cannot reach the Quark's private
    // tailnet address. Probe only a proxy the node hands back, which is
    // how a future desktop node (#2877) says it can reach the Quark.
    return _hasOnDeviceNode ? remote : null;
  }

  /// Away from home on a working connection, asks the Quark whether it has
  /// moved to another connection service since this phone paired (#5660).
  /// Only looks: the user decides when to call [updateRemoteAccess].
  Future<void> _lookForUpdate(HostEntry host, bool Function() isCurrent) async {
    if (!_hasOnDeviceNode) return;
    final stored = await _readPairing(host.hostAddress);
    if (!isCurrent() || (stored == null && !host.ownTailnet)) return;
    final RemoteAccessStatus? status;
    try {
      status = await _readRemoteAccess();
    } catch (_) {
      return;
    }
    if (status == null || !isCurrent()) return;
    final isReady =
        status.connected &&
        status.mode != RemoteAccessMode.customTailnet &&
        _hasMoved(stored, status);
    if (isReady == _updateReady) return;
    _updateReady = isReady;
    notifyListeners();
  }

  /// Whether [status] names another connection service than [stored] was made
  /// on. A Quark too old to name one has not moved.
  static bool _hasMoved(StoredPairing? stored, RemoteAccessStatus status) {
    final controlUrl = status.controlUrl;
    return controlUrl != null && stored?.controlUrl != controlUrl;
  }

  /// Counts the checks in a row in which the connection service this phone
  /// paired through did not answer (#5660).
  Future<void> _checkService(HostEntry host, bool Function() isCurrent) async {
    if (host.ownTailnet || host.remoteAddress == null) return;
    final stored = await _readPairing(host.hostAddress);
    if (stored == null || !isCurrent()) return;
    final answers = await _isServiceReachable(stored.controlUrl);
    if (!isCurrent()) return;
    final before = connectionServiceUnreachable;
    _serviceMisses = answers ? 0 : _serviceMisses + 1;
    if (before != connectionServiceUnreachable) notifyListeners();
  }

  /// Asks whether one of [addresses], none of which passed the probe, is a
  /// Quark too old for this app (#5792).
  Future<void> _checkAge(
    List<String> addresses,
    bool Function() isCurrent,
  ) async {
    final answers = await Future.wait(addresses.map(_isTooOld));
    final tooOld = answers.contains(true);
    if (!isCurrent() || tooOld == _tooOld) return;
    _tooOld = tooOld;
    notifyListeners();
  }

  /// Pairs this phone with the connection service the Quark moved to, over
  /// the connection it still has (#5660). Null once it has, or when there is
  /// nothing to do; otherwise what to tell the user, with the old connection
  /// left as it was.
  Future<String?> updateRemoteAccess() async {
    final host = _activeHost();
    if (host == null || _updating || !remoteAccessUpdateReady) return null;
    _timer?.cancel();
    final generation = ++_generation;
    bool isCurrent() => generation == _generation;
    _updating = true;
    notifyListeners();
    String? failure;
    try {
      if (await _pair(host.hostAddress, generation, isCurrent)) {
        _updateReady = false;
        final paired = await _readPairing(host.hostAddress);
        await _saveOwnTailnet(host.hostAddress, false);
        if (paired != null) {
          await _saveRemoteAddress(host.hostAddress, paired.quarkAddress);
        }
      } else if (isCurrent()) {
        failure = _phoneDetail ?? Errors.deviceRemoteAccessDidNotStart();
        // What this phone had before still stands.
        _setPhone(PhoneRemoteAccess.ready);
      }
    } finally {
      _updating = false;
      notifyListeners();
      await check();
    }
    return failure;
  }

  /// A request through the remote-access proxy got no answer from the Quark:
  /// the tunnel dial failed or timed out, or no response headers came in time
  /// (#3884). The routine check may still think the route is fine, so check
  /// now rather than at the next [ConnectionConfig.recheckInterval].
  ///
  /// Only while started and on the remote address, and at most once per
  /// [ConnectionConfig.unavailableRecheckGap]: every request on a screen
  /// fails at once, and each check restarts the one before it.
  void reportRemoteAccessUnavailable() {
    if (!_started || _mode != ConnectionMode.remote) return;
    final now = _now();
    final last = _lastUnavailableCheck;
    if (last != null &&
        now.difference(last) < ConnectionConfig.unavailableRecheckGap) {
      return;
    }
    _lastUnavailableCheck = now;
    unawaited(check());
  }

  /// Resets the offline backoff and schedules the next routine check.
  void _settled(int generation) {
    _backoff = ConnectionConfig.offlineBackoffInitial;
    _schedule(generation, ConnectionConfig.recheckInterval);
  }

  void _schedule(int generation, Duration after) {
    _timer?.cancel();
    _timer = Timer(after, () {
      if (generation == _generation) unawaited(check());
    });
  }

  Future<bool> _reaches(String address, Duration timeout) async {
    try {
      return await _probe(address).timeout(timeout);
    } catch (_) {
      // A timeout and a refusal both mean the address is not answering.
      return false;
    }
  }

  /// Records the Quark's current remote-access address on [host], and its
  /// support ID whenever the Quark reports one.
  ///
  /// Runs only right after a home check succeeds, so the request goes to the
  /// home address and the answer is about this Quark. A Quark that is enabled
  /// but not connected yet keeps whatever address it had; one with remote
  /// access off loses it.
  Future<void> _learnRemoteAddress(
    HostEntry host,
    int generation,
    bool Function() isCurrent,
  ) async {
    final RemoteAccessStatus? status;
    try {
      status = await _readRemoteAccess();
    } catch (_) {
      return;
    }
    if (status == null || !isCurrent()) return;
    _quarkStatus = status;
    _quarkStatusAt = _now();
    notifyListeners();
    // The support ID is only ever replaced by a new value, never cleared:
    // it is what a user reads to support when remote access is broken.
    final household = status.household ?? '';
    final nodeName = status.nodeName ?? '';
    if ((household.isNotEmpty && household != host.household) ||
        (nodeName.isNotEmpty && nodeName != host.nodeName)) {
      await _saveSupportInfo(host.hostAddress, household, nodeName);
      if (!isCurrent()) return;
    }
    final url = status.remoteUrl;
    // A Quark too old to say, or with remote access off, is on no such
    // network.
    final ownTailnet =
        status.enabled && status.mode == RemoteAccessMode.customTailnet;
    // An address from the other kind of network means nothing on this one.
    final remote = !status.enabled
        ? null
        : status.connected && url != null && url.isNotEmpty
        ? url
        : ownTailnet == host.ownTailnet
        ? host.remoteAddress
        : null;
    if (ownTailnet != host.ownTailnet) {
      await _saveOwnTailnet(host.hostAddress, ownTailnet);
    }
    if (remote != host.remoteAddress) {
      await _saveRemoteAddress(host.hostAddress, remote);
    }
    if (!isCurrent()) return;
    await _ensureDeviceNode(host, remote, status, generation, isCurrent);
  }

  /// Stops this phone's node while it is paused or has nothing to reach,
  /// keeps a working pairing running, and otherwise pairs and starts the
  /// node.
  ///
  /// A stored pairing whose node is not running, or whose key the Quark no
  /// longer accepts, is dropped and replaced in this same check: the phone
  /// is home, which is the one place it can pair.
  Future<void> _ensureDeviceNode(
    HostEntry host,
    String? remote,
    RemoteAccessStatus status,
    int generation,
    bool Function() isCurrent,
  ) async {
    if (!isCurrent()) return;
    if (_pause != null || remote == null || remote.isEmpty) {
      await _warmEmbeddedTunnel('', host: host.hostAddress);
      if (_pause != null || !isCurrent()) return;
      if (!status.enabled) {
        _setPhone(PhoneRemoteAccess.notSetUp, Errors.quarkRemoteAccessOff);
      } else {
        _setPhone(
          PhoneRemoteAccess.settingUp,
          Errors.quarkRemoteAccessNotConnected,
        );
      }
      return;
    }
    if (kIsWeb) {
      await _warmEmbeddedTunnel(remote, host: host.hostAddress);
      return;
    }
    var stored = await _readPairing(host.hostAddress);
    if (!isCurrent()) return;
    if (status.mode == RemoteAccessMode.customTailnet) {
      // The household adds devices to its own network itself, so a pairing
      // left from another service leads nowhere (#5660).
      if (stored != null) {
        _log(
          'the Quark is on the household\'s own network; dropping the '
          'pairing',
        );
        await _clearPairing(host.hostAddress);
        await _forgetEmbeddedTunnel(host: host.hostAddress);
        if (!isCurrent()) return;
      }
      final isJoined =
          Uri.tryParse(remote)?.scheme == 'https' &&
          await _reaches(remote, ConnectionConfig.remoteProbeTimeout);
      if (!isCurrent()) return;
      if (isJoined) _nodeConnectedAt = _now();
      _setPhone(
        PhoneRemoteAccess.ready,
        isJoined ? null : Errors.ownNetworkNeeded(),
      );
      return;
    }
    // A Quark switched off and on enrolls afresh and comes back on a new
    // address, while this phone's node stays on the old one and still says
    // Running (#3612). The pairing is from before that, so pair again now.
    // One that moved to another connection service can come back on the same
    // address, so the service is compared as well (#5660).
    final quarkUrl = status.remoteUrl;
    if (stored != null &&
        status.connected &&
        quarkUrl != null &&
        quarkUrl.isNotEmpty &&
        (stored.quarkAddress != quarkUrl || _hasMoved(stored, status))) {
      _log(
        'the Quark is at $quarkUrl on ${status.controlUrl} since this phone '
        'paired with ${stored.quarkAddress} on ${stored.controlUrl}; dropping '
        'the pairing',
      );
      await _clearPairing(host.hostAddress);
      _rePairOnHold = true;
      await _warmEmbeddedTunnel('', host: host.hostAddress);
      if (!isCurrent()) return;
      stored = null;
    }
    if (stored != null) {
      await _warmEmbeddedTunnel(remote, host: host.hostAddress);
      if (!isCurrent()) return;
      final node = await _nodeStatus();
      if (!isCurrent()) return;
      _noteNode(node);
      final state = node?.state;
      final rejected =
          state == TunnelState.needsLogin ||
          state == TunnelState.needsMachineAuth;
      final running =
          node == null ||
          state == TunnelState.running ||
          state == TunnelState.starting;
      if (!rejected && running) {
        _setPhone(PhoneRemoteAccess.ready);
        return;
      }
      _log(
        rejected
            ? 'the Quark rejected this phone\'s key; dropping the pairing'
            : 'the node is $state with a stored pairing '
                  '(${node?.error}); dropping the pairing',
      );
      await _clearPairing(host.hostAddress);
      _rePairOnHold = true;
      await _warmEmbeddedTunnel('', host: host.hostAddress);
      if (!isCurrent()) return;
      _setPhone(
        PhoneRemoteAccess.notWorking,
        rejected
            ? Errors.deviceRemoteAccessRejected()
            : Errors.deviceRemoteAccessDidNotStart(),
      );
    }
    if (!status.connected) {
      _notePairing(PairingOutcome.quarkNotConnected);
      _setPhone(
        PhoneRemoteAccess.settingUp,
        Errors.quarkRemoteAccessNotConnected,
      );
      return;
    }
    if (await _pair(host.hostAddress, generation, isCurrent)) {
      await _warmEmbeddedTunnel(remote, host: host.hostAddress);
    }
  }

  /// Asks the Quark for a key, starts the node, and stores the pairing once
  /// the node runs. False means it did not pair, with the reason on
  /// [phoneRemoteAccessDetail]: a 409 and a node that did not start wait for
  /// the next check, and a 503 waits [RemoteAccessConfig.statusPollInterval].
  Future<bool> _pair(
    String host,
    int generation,
    bool Function() isCurrent,
  ) async {
    _setPhone(PhoneRemoteAccess.settingUp);
    _log('asking the Quark for a key');
    final PairedDevice paired;
    try {
      paired = await _pairDevice();
    } catch (error) {
      if (!isCurrent()) return false;
      _log('the Quark did not pair this phone: $error');
      switch (error) {
        case ApiException(statusCode: 409):
          _notePairing(PairingOutcome.quarkRefused);
          _setPhone(
            PhoneRemoteAccess.notWorking,
            Errors.quarkRefusedThisDevice(),
          );
        case ApiException(statusCode: 503):
          _notePairing(PairingOutcome.quarkStillConnecting);
          _setPhone(
            PhoneRemoteAccess.settingUp,
            Errors.quarkRemoteAccessNotConnected,
          );
          _schedule(generation, RemoteAccessConfig.statusPollInterval);
        default:
          _notePairing(PairingOutcome.failed);
          _setPhone(
            PhoneRemoteAccess.notWorking,
            Errors.message(error, _pairAction),
          );
      }
      return false;
    }
    if (!isCurrent()) return false;
    _log('starting this phone\'s node');
    try {
      await _enroll(
        controlUrl: paired.controlUrl,
        authKey: paired.authKey,
        upstream: paired.quarkAddress,
        host: host,
      );
    } catch (error) {
      if (!isCurrent()) return false;
      // Nothing was stored, so the next check at home pairs again.
      _log('the node did not start: $error');
      _notePairing(PairingOutcome.nodeDidNotStart);
      _nodeFailedAt = _now();
      await _warmEmbeddedTunnel('', host: host);
      _setPhone(
        PhoneRemoteAccess.notWorking,
        Errors.deviceRemoteAccessDidNotStart(),
      );
      return false;
    }
    if (!isCurrent()) return false;
    await _savePairing(
      host,
      StoredPairing(
        authKey: paired.authKey,
        controlUrl: paired.controlUrl,
        quarkAddress: paired.quarkAddress,
      ),
    );
    if (!isCurrent()) return false;
    _rePairOnHold = false;
    _notePairing(PairingOutcome.paired);
    _setPhone(PhoneRemoteAccess.ready);
    return true;
  }

  /// Stops this phone's node, deletes its state, and drops the pairing saved
  /// for the active Quark (#3785).
  ///
  /// Signing out and deleting the account call it, so a phone that changes
  /// hands keeps no way onto the household's tailnet, and the next account to
  /// sign in pairs for itself the next time it is home. A check already in
  /// flight is dropped, so it cannot start the node again; a started
  /// controller checks again after [ConnectionConfig.recheckInterval].
  Future<void> forgetDevice() async {
    _timer?.cancel();
    _generation++;
    _rePairOnHold = false;
    _updateReady = false;
    _setPhone(PhoneRemoteAccess.notSetUp);
    if (_mode == ConnectionMode.remote) _set(ConnectionMode.offline);
    final host = _activeHost()?.hostAddress;
    await _forgetEmbeddedTunnel(host: host ?? '');
    if (host != null) await _clearPairing(host);
    if (_started) _schedule(_generation, ConnectionConfig.recheckInterval);
  }

  /// Pauses remote access on this phone only. Nothing is sent to the Quark.
  Future<void> pause(DevicePauseChoice choice) async {
    _timer?.cancel();
    _generation++;
    _awaySincePause = false;
    final until = choice == DevicePauseChoice.hour ? _now().add(_hour) : null;
    _pause = StoredPause(choice: choice, until: until);
    final host = _activeHost()?.hostAddress;
    if (host != null) await _savePause(host, _pause!);
    _armPauseTimer();
    if (_mode == ConnectionMode.remote) _set(ConnectionMode.offline);
    notifyListeners();
    await _warmEmbeddedTunnel('', host: host ?? '');
    _schedule(_generation, ConnectionConfig.recheckInterval);
  }

  /// Ends this phone's pause and starts its node again.
  Future<void> resumeRemoteAccess() async {
    final host = _activeHost()?.hostAddress;
    await _forgetPause(host);
    final remote = _activeHost()?.remoteAddress;
    if (remote != null && remote.isNotEmpty && !ownTailnet) {
      await _warmEmbeddedTunnel(remote, host: host ?? '');
    }
    await check();
  }

  Future<void> _restorePause() async {
    final host = _activeHost()?.hostAddress;
    if (host == null) return;
    final stored = await _readPause(host);
    if (stored == null) return;
    final until = stored.until;
    if (stored.choice == DevicePauseChoice.hour &&
        (until == null || !until.isAfter(_now()))) {
      await _clearPause(host);
      return;
    }
    _pause = stored;
    _armPauseTimer();
    notifyListeners();
  }

  /// Whether an hour-long pause has reached its time.
  bool _timedPauseElapsed() {
    final pause = _pause;
    final until = pause?.until;
    if (pause?.choice != DevicePauseChoice.hour || until == null) return false;
    return !until.isAfter(_now());
  }

  Future<void> _forgetPause(String? host) async {
    _pauseTimer?.cancel();
    _pause = null;
    _awaySincePause = false;
    if (host != null) await _clearPause(host);
    notifyListeners();
  }

  void _armPauseTimer() {
    _pauseTimer?.cancel();
    final until = _pause?.until;
    if (until == null) return;
    final remaining = until.difference(_now());
    if (remaining <= Duration.zero) {
      final host = _activeHost()?.hostAddress;
      if (host != null) unawaited(_forgetPause(host));
      return;
    }
    _pauseTimer = Timer(remaining, () {
      unawaited(resumeRemoteAccess());
    });
  }

  /// Runs a home check and a remote check now, and reads this phone's node
  /// (#3613). It changes nothing: the route the app uses is still [check]'s.
  ///
  /// The remote check goes through this phone's own remote access, so it is
  /// skipped, and left null, while paused, before the Quark has a remote
  /// address, and where the device has no on-device node and none answers.
  Future<PhoneConnectionTest> testConnection() async {
    _testing = true;
    notifyListeners();
    try {
      final host = _activeHost();
      final home =
          host != null &&
          await _reaches(host.hostAddress, ConnectionConfig.lanProbeTimeout);
      bool? remote;
      if (host != null && _pause == null) {
        String? address;
        try {
          address = await _remoteRoute(host);
        } catch (_) {
          address = _hasOnDeviceNode ? host.remoteAddress : null;
        }
        if (address != null) {
          remote = await _reaches(address, ConnectionConfig.remoteProbeTimeout);
          if (remote) _nodeConnectedAt = _now();
        }
      }
      try {
        _noteNode(await _nodeStatus());
      } catch (_) {
        // A node that cannot be read keeps the last state on screen.
      }
      final result = PhoneConnectionTest(
        home: home,
        remote: remote,
        at: _now(),
      );
      _log(
        'connection test: home ${home ? 'answered' : 'no answer'}, '
        'remote ${remote == null
            ? 'not tried'
            : remote
            ? 'answered'
            : 'no answer'}',
      );
      _lastTest = result;
      return result;
    } finally {
      _testing = false;
      notifyListeners();
    }
  }

  /// Records what this phone's node said, and when it was last connected or
  /// refused.
  void _noteNode(TunnelStatus? node) {
    final state = PhoneNodeState.of(node);
    _nodeState = state;
    if (state == PhoneNodeState.connected) _nodeConnectedAt = _now();
    if (state == PhoneNodeState.needsSignIn) _nodeFailedAt = _now();
    notifyListeners();
  }

  void _notePairing(PairingOutcome outcome) {
    _lastPairing = outcome;
    _lastPairingAt = _now();
  }

  /// Forgets what was learned about the previous Quark.
  void _forgetDiagnostics() {
    _quarkStatus = null;
    _quarkStatusAt = null;
    _lastPairing = null;
    _lastPairingAt = null;
    _rePairOnHold = false;
    _nodeState = null;
    _nodeConnectedAt = null;
    _nodeFailedAt = null;
    _lastTest = null;
  }

  /// Moves this phone to [state], logging the change.
  void _setPhone(PhoneRemoteAccess state, [String? detail]) {
    if (state == _phone && detail == _phoneDetail) return;
    _phone = state;
    _phoneDetail = detail;
    _log('this phone is ${state.name}${detail == null ? '' : ': $detail'}');
    notifyListeners();
  }

  /// Records one setup step for [setupLog] and the platform log.
  void _log(String step) {
    developer.log(step, name: 'quark.remote_access');
    _setupLog.add('${_now().toUtc().toIso8601String()} $step');
    if (_setupLog.length > _setupLogLength) _setupLog.removeAt(0);
  }

  void _set(ConnectionMode? mode, {String? host, String? url}) {
    final resumed = _resumeCheck;
    _resumeCheck = null;
    if (resumed != null && !resumed.isCompleted) resumed.complete();
    _firstCheck?.complete();
    _firstCheck = null;
    assert(() {
      developer.log(
        'check settled: ${mode?.name ?? 'none'}',
        name: 'quark.remote_access',
      );
      return true;
    }());
    if (mode == _mode && host == _remoteHost && url == _remoteUrl) return;
    _mode = mode;
    _remoteHost = host;
    _remoteUrl = url;
    notifyListeners();
  }

  @override
  void dispose() {
    _generation++;
    _timer?.cancel();
    _pauseTimer?.cancel();
    if (_started) {
      _activeHostChanges.removeListener(_onHostChanged);
    }
    if (appTunnel.onUnavailable == reportRemoteAccessUnavailable) {
      appTunnel.onUnavailable = null;
    }
    if (appTunnel.healthProbe == _probe) appTunnel.healthProbe = null;
    _resumeCheck = null;
    _firstCheck?.complete();
    _firstCheck = null;
    final resuming = _resuming;
    if (resuming != null && !resuming.isCompleted) resuming.complete();
    super.dispose();
  }

  static HostEntry? _appActiveHost() => AppSettings.instance.activeHostEntry;

  /// The status only a signed-in user can read; null without a session, so
  /// the check sends nothing the Quark would refuse.
  static Future<RemoteAccessStatus?> _appRemoteAccess() async =>
      AppSettings.instance.sessionToken == null
      ? null
      : RemoteAccessService.getStatus();

  // The node holds the Quark to the certificate this app trusts it by at home,
  // whichever control server the tailnet uses (#5655).

  static String _pinFor(String host) =>
      AppSettings.instance.tunnelCertificateFor(host);

  static Future<String?> _appProxyUrl(String upstream, {String host = ''}) =>
      appTunnel.proxyUrl(upstream, certSha256: _pinFor(host), host: host);

  static Future<String?> _appBackgroundProxyUrl(
    String upstream, {
    String host = '',
  }) => appTunnel.backgroundProxyUrl(
    upstream,
    certSha256: _pinFor(host),
    host: host,
  );

  static Future<void> _appWarm(String upstream, {String host = ''}) =>
      appTunnel.warm(upstream, certSha256: _pinFor(host), host: host);

  static Future<void> _appForget({String host = ''}) =>
      appTunnel.forget(host: host);

  static Future<void> _appStopBackground() => appTunnel.stopBackground();

  static Future<void> _appReconnect() => appTunnel.reconnect();

  static void _appWatchLifecycle(
    void Function(Future<void> reconnected) onResume,
  ) => appTunnel.watchLifecycle(onResume);

  static Future<void> _appEnroll({
    required String controlUrl,
    required String authKey,
    required String upstream,
    String host = '',
  }) => appTunnel.enroll(
    controlUrl: controlUrl,
    authKey: authKey,
    upstream: upstream,
    certSha256: _pinFor(host),
    host: host,
  );

  static Future<void> _appSaveRemoteAddress(
    String hostAddress,
    String? remoteAddress,
  ) => AppSettings.instance.setRemoteAddress(hostAddress, remoteAddress);

  static Future<void> _appSaveOwnTailnet(String hostAddress, bool ownTailnet) =>
      AppSettings.instance.setOwnTailnet(hostAddress, ownTailnet);

  static Future<void> _appSaveSupportInfo(
    String hostAddress,
    String household,
    String nodeName,
  ) => AppSettings.instance.setSupportInfo(
    hostAddress,
    household: household,
    nodeName: nodeName,
  );

  /// The embedded node's status, or null where the app does not embed one,
  /// so a desktop build never drops its pairing over a node it has not got.
  static Future<TunnelStatus?> _appNodeStatus() async =>
      EmbeddedTunnel.isSupported ? appTunnel.status() : null;
}

/// Where remote access on this phone stands (#3776), as the switch and its
/// card show it. A pause is separate: [ConnectionController.remoteAccessPaused].
enum PhoneRemoteAccess {
  /// This phone has not paired with the Quark.
  notSetUp,

  /// Pairing is under way, or waiting on the Quark.
  settingUp,

  /// Paired, with the node running.
  ready,

  /// Pairing or the node failed; the detail says why and what happens next.
  notWorking,
}

/// How the last attempt to pair this phone with its Quark ended (#3613).
enum PairingOutcome {
  /// The Quark gave a key and this phone's remote access started.
  paired,

  /// The Quark refused (409): remote access off, no household, or a network
  /// the owner runs.
  quarkRefused,

  /// The Quark said it is still connecting (503).
  quarkStillConnecting,

  /// The Quark's remote access was not connected, so the phone did not ask.
  quarkNotConnected,

  /// The Quark gave a key, but this phone's remote access did not start.
  nodeDidNotStart,

  /// Anything else, such as no answer.
  failed,
}

/// This phone's own remote access, in our words (#3613).
enum PhoneNodeState {
  /// Not running.
  stopped,

  /// Starting up or signing in.
  starting,

  /// Connected.
  connected,

  /// Refused: its key is no longer accepted, and it needs setting up again.
  needsSignIn,

  /// This device has no remote access of its own.
  none;

  /// [node]'s state, or [none] when there is no node.
  static PhoneNodeState of(TunnelStatus? node) => switch (node?.state) {
    null => none,
    TunnelState.running => connected,
    TunnelState.starting => starting,
    TunnelState.needsLogin || TunnelState.needsMachineAuth => needsSignIn,
    TunnelState.stopped || TunnelState.unknown => stopped,
  };
}

/// The result of [ConnectionController.testConnection].
class PhoneConnectionTest {
  /// Creates a result.
  const PhoneConnectionTest({
    required this.home,
    required this.remote,
    required this.at,
  });

  /// Whether the Quark answered at its home address.
  final bool home;

  /// Whether it answered through remote access, or null when that was not
  /// tried.
  final bool? remote;

  /// When the test ran.
  final DateTime at;
}
