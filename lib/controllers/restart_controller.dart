import 'package:flutter/foundation.dart';
import 'package:quark/models/restart_status.dart';
import 'package:quark/models/update_status.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/services/health_service.dart';
import 'package:quark/services/restart_service.dart';
import 'package:quark/services/updates_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';

/// The one restart, offered by Settings > Maintenance (#4019) and its Updates
/// page (#5276): the whole device where the Quark can reboot it, and only the
/// Quark process elsewhere (#5930).
///
/// Going away for a few seconds and going away for a few minutes are waited
/// out differently. A process restart keeps serving for about two seconds, so
/// the controller waits [exitPause] and then asks for the installed version
/// until it answers, or [timeout] passes. A device also keeps answering while
/// it shuts down, so there an answer counts only once it comes from a new
/// process, or once an update that was waiting no longer is, within
/// [deviceTimeout].
///
/// Service calls arrive as function parameters defaulting to the real static
/// methods, so a test passes fakes and short durations without a mocking
/// library.
class RestartController extends ChangeNotifier with SafeNotifier {
  /// Creates a controller talking to the real services unless overridden.
  RestartController({
    Future<RestartStatus> Function() getStatus = RestartService.getStatus,
    Future<UpdateStatus> Function() getUpdateStatus = UpdatesService.getStatus,
    Future<void> Function() restart = RestartService.restart,
    Future<Object?> Function() getInstalledVersion =
        FilesService.getInstalledVersion,
    Future<String> Function() getInstanceId = _healthInstanceId,
    this.exitPause = const Duration(seconds: 3),
    this.pollInterval = const Duration(seconds: 1),
    this.timeout = const Duration(seconds: 90),
    this.devicePollInterval = const Duration(seconds: 3),
    this.requestTimeout = const Duration(seconds: 10),
    this.deviceTimeout = const Duration(minutes: 10),
  }) : _getStatus = getStatus,
       _getUpdateStatus = getUpdateStatus,
       _restart = restart,
       _getInstalledVersion = getInstalledVersion,
       _getInstanceId = getInstanceId;

  final Future<RestartStatus> Function() _getStatus;
  final Future<UpdateStatus> Function() _getUpdateStatus;
  final Future<void> Function() _restart;
  final Future<Object?> Function() _getInstalledVersion;
  final Future<String> Function() _getInstanceId;

  /// How long to wait after the request before asking whether the Quark is
  /// back: longer than the two seconds it keeps serving before it exits.
  final Duration exitPause;

  /// How often to ask whether the Quark is back.
  final Duration pollInterval;

  /// How long to keep asking before saying the Quark did not come back.
  final Duration timeout;

  /// How often to ask whether a restarted device is back.
  final Duration devicePollInterval;

  /// How long one request may take: a device that is off often answers nothing
  /// at all.
  final Duration requestTimeout;

  /// How long to keep asking a device. It checks an update for two minutes
  /// after it starts, and starts once more when it has to undo it.
  final Duration deviceTimeout;

  static Future<String> _healthInstanceId() async =>
      (await HealthService.getHealth()).instanceId;

  RestartStatus? _status;
  UpdateStatus? _updateStatus;
  bool _isWorking = false;
  bool _isRestarting = false;
  String? _outcome;
  String? _error;

  /// The last status the Quark sent, or null before the first load.
  RestartStatus? get status => _status;

  /// Whether the Quark can restart here. False until it says so.
  bool get isAvailable => _status?.available ?? false;

  /// Whether a restart takes the whole device down, not only the Quark.
  bool get restartsDevice => _status?.restartsDevice ?? false;

  /// Whether a downloaded update is waiting for the device to restart.
  bool get isUpdateWaiting => _updateStatus?.state == UpdatePhase.staged;

  /// Explanatory copy when restarting is disabled by multi-instance mode, or
  /// null otherwise.
  String? get unavailableReason {
    final status = _status;
    if (status == null || !status.isMultiInstanceUnavailable) return null;
    return Errors.restartUnavailable(status.reason);
  }

  /// Whether the restart request is in flight.
  bool get isWorking => _isWorking;

  /// Whether the Quark accepted a restart and has not come back since.
  bool get isRestarting => _isRestarting;

  /// Whether a restart is being asked for or waited out.
  bool get isBusy => _isWorking || _isRestarting;

  /// How the last restart ended, or null: that the Quark is back, and whether
  /// an update that was waiting was installed or undone.
  String? get outcome => _outcome;

  /// User-facing copy for the last failure, or null. Always from [Errors].
  String? get error => _error;

  /// What the admin reads before confirming a restart.
  String get confirmation => [
    restartsDevice
        ? 'The device will be off for a few minutes, and nobody can use Quark '
              'until it is back. Anything in progress, like an upload or a '
              'backup, will stop.'
        : 'Quark will be away for a few seconds. Anything in progress, like '
              'an upload or a backup, will stop.',
    // An older Quark restarts only itself, even with an update waiting.
    if (isUpdateWaiting)
      restartsDevice
          ? 'The update that is waiting will finish installing.'
          : 'The update that is waiting finishes installing only when the '
                'device itself is turned off and on.',
    if (_updateStatus?.busy ?? false)
      'Uploads or other tasks are running right now.',
  ].join('\n\n');

  /// Fetches what a restart would do, whether an update is waiting for it, and
  /// whether it would interrupt anything. A failure leaves the section hidden:
  /// the Updates tab already says when the Quark can't be reached.
  Future<void> load() async {
    try {
      _status = await _getStatus();
      if (isAvailable) _updateStatus = await _getUpdateStatus();
    } catch (error) {
      debugPrint('[restart_controller.dart] Error: $error');
    }
    notifyListeners();
  }

  /// Asks the Quark to restart and waits for it, or its device, to be back.
  Future<void> restart() async {
    if (isBusy) return;
    final device = restartsDevice;
    final updateWaiting = device && isUpdateWaiting;
    String? instanceId;
    _isWorking = true;
    _outcome = null;
    _error = null;
    notifyListeners();
    try {
      if (device && !updateWaiting) instanceId = await _getInstanceId();
      await _restart();
    } catch (error) {
      debugPrint('[restart_controller.dart] Failed to restart: $error');
      _error = Errors.message(error, 'restart');
    }
    _isWorking = false;
    _isRestarting = _error == null;
    notifyListeners();
    if (!_isRestarting) return;

    final String? outcome;
    if (updateWaiting) {
      outcome = await _pollDevice(_updateOutcome);
    } else if (device) {
      outcome = await _pollDevice(
        () async =>
            await _getInstanceId() == instanceId ? null : 'The device is back.',
      );
    } else {
      await Future<void>.delayed(exitPause);
      outcome = await _poll(pollInterval, timeout, () async {
        await _getInstalledVersion();
        return 'Quark is back.';
      });
    }
    if (isDisposed) return;
    _isRestarting = false;
    _outcome = outcome;
    if (outcome == null) {
      _error = device
          ? Errors.deviceRestartDidNotFinish
          : Errors.restartDidNotFinish;
    }
    notifyListeners();
  }

  /// How the update ended, or null while the device is still finishing it.
  Future<String?> _updateOutcome() async {
    final status = await _getUpdateStatus();
    if (status.state == UpdatePhase.staged ||
        status.state == UpdatePhase.checking) {
      return null;
    }
    _updateStatus = status;
    return status.state == UpdatePhase.rolledBack
        ? "The device is back. The update didn't start properly, so Quark went "
              'back to the previous version and kept your files safe.'
        : 'The device is back, and the update is installed.';
  }

  Future<String?> _pollDevice(Future<String?> Function() check) =>
      _poll(devicePollInterval, deviceTimeout, check);

  /// Runs [check] every [interval] until it has an answer; null when [limit]
  /// passes first.
  Future<String?> _poll(
    Duration interval,
    Duration limit,
    Future<String?> Function() check,
  ) async {
    final waited = Stopwatch()..start();
    while (!isDisposed && waited.elapsed < limit) {
      try {
        final answer = await check().timeout(requestTimeout);
        if (answer != null) return answer;
      } catch (_) {
        // Down while it restarts. Keep asking.
      }
      await Future<void>.delayed(interval);
    }
    return null;
  }
}
