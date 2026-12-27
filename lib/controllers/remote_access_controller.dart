import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:quark/services/remote_access_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/remote_access_config.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Remote access on Settings › Network (#2857, #4152): the Quark's status,
/// turning it on and off, and the stage the setup sheet is at.
///
/// While remote access is on but the Quark has not joined its private
/// network, the controller re-reads the status every
/// [RemoteAccessConfig.statusPollInterval], so Connecting… turns into On (or
/// Couldn't connect) without a reload. The poll stops once it settles.
///
/// Service calls arrive as function parameters defaulting to the real static
/// methods, so a test passes fakes without a mocking library.
class RemoteAccessController extends ChangeNotifier with SafeNotifier {
  /// Creates a controller talking to the real [RemoteAccessService] unless
  /// overridden.
  RemoteAccessController({
    Future<RemoteAccessStatus> Function() getStatus =
        RemoteAccessService.getStatus,
    Future<RemoteAccessStatus> Function() enable = RemoteAccessService.enable,
    Future<RemoteAccessStatus> Function() disable = RemoteAccessService.disable,
    Future<RemoteAccessStatus> Function({
          required RemoteAccessMode mode,
          String? controlUrl,
          String? provisioningUrl,
          String? authKey,
        })
        configure =
        RemoteAccessService.configure,
    Duration pollInterval = RemoteAccessConfig.statusPollInterval,
  }) : _getStatus = getStatus,
       _enable = enable,
       _disable = disable,
       _configure = configure,
       _pollInterval = pollInterval;

  final Future<RemoteAccessStatus> Function() _getStatus;
  final Future<RemoteAccessStatus> Function() _enable;
  final Future<RemoteAccessStatus> Function() _disable;
  final Future<RemoteAccessStatus> Function({
    required RemoteAccessMode mode,
    String? controlUrl,
    String? provisioningUrl,
    String? authKey,
  })
  _configure;
  final Duration _pollInterval;

  RemoteAccessStatus? _status;
  bool _isLoading = false;
  bool _isWorking = false;
  String? _error;
  Object? _loadFailure;
  Timer? _poll;

  /// The last status the Quark sent, or null before the first load.
  RemoteAccessStatus? get status => _status;

  /// What remote access is doing, as the panel shows it.
  RemoteAccessState get state => stateOf(_status);

  /// Why remote access can't be managed on this Quark, or null when it can.
  String? get unavailableReason => unavailableReasonOf(_status);

  /// Whether the status is being read for the first time.
  bool get isLoading => _isLoading;

  /// Whether turning remote access on or off is in flight.
  bool get isWorking => _isWorking;

  /// Why the status could not be read, from [Errors], or null.
  String? get error => _error;

  /// What the last [load] threw, or null when it succeeded, so the page can
  /// tell an unreachable Quark from any other failure.
  Object? get loadFailure => _loadFailure;

  /// Where the setup sheet is: turning on, then connecting, then done. A
  /// failure sends the sheet away, so it never needs a stage of its own.
  RemoteAccessSetupStage get setupStage {
    if (_isWorking) return RemoteAccessSetupStage.preparing;
    return switch (state) {
      RemoteAccessState.connecting => RemoteAccessSetupStage.connecting,
      RemoteAccessState.on => RemoteAccessSetupStage.done,
      RemoteAccessState.off ||
      RemoteAccessState.failing => RemoteAccessSetupStage.intro,
    };
  }

  /// Why remote access can't be managed for [status], or null when available.
  static String? unavailableReasonOf(RemoteAccessStatus? status) {
    if (status == null || status.available) return null;
    return Errors.remoteAccessUnavailable(status.reason);
  }

  /// [status] as a [RemoteAccessState]. On requires enrollment, not only the
  /// stored flag. [RemoteAccessStatus.needsSetup] is off, so the setup sheet
  /// stays reachable (#3611). Connected is a separate fact that can lag a
  /// real on or never arrive (#1815).
  static RemoteAccessState stateOf(RemoteAccessStatus? status) {
    if (status == null ||
        !status.available ||
        status.needsSetup ||
        !status.enabled) {
      return RemoteAccessState.off;
    }
    if (status.error != null) return RemoteAccessState.failing;
    if (!status.connected) return RemoteAccessState.connecting;
    return RemoteAccessState.on;
  }

  /// Reads the status.
  Future<void> load() async {
    _isLoading = true;
    _error = null;
    notifyListeners();
    try {
      _set(await _getStatus());
      _loadFailure = null;
    } catch (error) {
      debugPrint('[remote_access_controller.dart] Load failed: $error');
      _loadFailure = error;
      _error = Errors.message(error, 'load remote access');
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  /// Forgets the status, for when no Quark is set.
  void clear() {
    _status = null;
    _error = null;
    _loadFailure = null;
    _isLoading = false;
    _syncPoll();
    notifyListeners();
  }

  /// Turns remote access on. Null on success, else what to tell the user.
  Future<String?> enable() => _change(_enable, 'turn on remote access');

  /// Turns remote access off for everyone. Null on success, else what to
  /// tell the user.
  Future<String?> disable() => _change(_disable, 'turn off remote access');

  /// Moves the Quark to the connection service at [address] (#5660). Null on
  /// success, else what to tell the user.
  ///
  /// Without a [key] the service has to hand keys out itself, at `/provision`
  /// as Autobutler's and the published recipe (`deploy/headscale`) do. That
  /// is also what lets phones pair with it on their own.
  Future<String?> useService(String address, {String? key}) => _switch(
    () => _configure(
      mode: RemoteAccessMode.customHeadscale,
      controlUrl: address,
      provisioningUrl: key == null ? '$address/provision' : null,
      authKey: key,
    ),
  );

  /// Moves the Quark to a network the household already has, on the server at
  /// [address] or Tailscale's own when null. Without a [key] an admin signs
  /// the Quark in at [RemoteAccessStatus.authUrl]. Null on success, else what
  /// to tell the user.
  Future<String?> useOwnNetwork({String? address, String? key}) => _switch(
    () => _configure(
      mode: RemoteAccessMode.customTailnet,
      controlUrl: address,
      authKey: key,
    ),
  );

  /// Moves the Quark back to Autobutler's service. Null on success, else what
  /// to tell the user.
  Future<String?> useStandardService() =>
      _switch(() => _configure(mode: RemoteAccessMode.autobutler));

  /// Runs [call]. The Quark keeps the new choice even when it could not join,
  /// so a failure reads the status again to show what it is on now.
  Future<String?> _switch(Future<RemoteAccessStatus> Function() call) async {
    final failure = await _change(
      call,
      'switch the connection service',
      describe: Errors.connectionService,
    );
    if (failure != null && !isDisposed) await _pollOnce();
    return failure;
  }

  Future<String?> _change(
    Future<RemoteAccessStatus> Function() call,
    String action, {
    String Function(Object error)? describe,
  }) async {
    _isWorking = true;
    notifyListeners();
    try {
      _set(await call());
      return null;
    } catch (error) {
      debugPrint('[remote_access_controller.dart] $action failed: $error');
      return describe?.call(error) ?? Errors.message(error, action);
    } finally {
      _isWorking = false;
      notifyListeners();
    }
  }

  void _set(RemoteAccessStatus status) {
    if (status.error != null) {
      // A diagnostic from the network layer: for the log, never the screen.
      debugPrint('[remote_access_controller.dart] Failing: ${status.error}');
    }
    _status = status;
    _error = null;
    _syncPoll();
  }

  /// Polls while remote access is on and not yet connected, and stops
  /// otherwise.
  void _syncPoll() {
    final status = _status;
    if (isDisposed ||
        status == null ||
        !status.available ||
        status.needsSetup ||
        !status.enabled ||
        status.connected) {
      _poll?.cancel();
      _poll = null;
      return;
    }
    _poll ??= Timer.periodic(_pollInterval, (_) => _pollOnce());
  }

  /// One quiet read: no loader, and a failure keeps the last status on
  /// screen for the next tick to replace.
  Future<void> _pollOnce() async {
    try {
      final status = await _getStatus();
      if (isDisposed) return;
      _set(status);
      notifyListeners();
    } catch (error) {
      debugPrint('[remote_access_controller.dart] Poll failed: $error');
    }
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }
}
