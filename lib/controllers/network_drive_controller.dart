import 'package:flutter/foundation.dart';
import 'package:quark/models/network_drive_models.dart';
import 'package:quark/services/network_drive_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';

/// Coordinates the Network drive section of Settings (#5442): loading
/// whether the drive is on and where it is reached, and an admin turning it
/// on or off. The device passwords beside it belong to `OpdsSetupController`
/// with `DeviceAppSetupConfig.networkDrive`.
///
/// Service calls arrive as injectable function parameters defaulting to
/// [NetworkDriveService], so unit tests pass fakes without a mocking library.
class NetworkDriveController extends ChangeNotifier with SafeNotifier {
  /// Creates a controller backed by [NetworkDriveService] unless overridden.
  NetworkDriveController({
    Future<NetworkDriveInfo> Function() getInfo = NetworkDriveService.getInfo,
    Future<bool> Function(bool enabled) setEnabled =
        NetworkDriveService.setEnabled,
  }) : _getInfo = getInfo,
       _setEnabled = setEnabled;

  final Future<NetworkDriveInfo> Function() _getInfo;
  final Future<bool> Function(bool enabled) _setEnabled;

  NetworkDriveInfo? _info;
  bool _isLoading = false;
  bool _isWorking = false;
  String? _error;

  /// The latest setup info, or null before the first load succeeds.
  NetworkDriveInfo? get info => _info;

  /// Whether an admin has turned the network drive on. False until loaded.
  bool get enabled => _info?.enabled ?? false;

  /// Whether the first load is still running, with nothing to show yet.
  bool get isLoading => _isLoading && _info == null;

  /// Whether a change to the switch is being saved.
  bool get isWorking => _isWorking;

  /// User-facing error from the last load or change, or null.
  String? get error => _error;

  /// Loads whether the drive is on and where it is reached.
  Future<void> load() async {
    _isLoading = true;
    notifyListeners();
    try {
      _info = await _getInfo();
      _error = null;
    } catch (error) {
      _error = Errors.message(error, 'load the network drive settings');
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  /// Turns the network drive on or off. Returns whether the Quark took it.
  Future<bool> setEnabled(bool enabled) async {
    final info = _info;
    if (_isWorking || info == null) return false;
    _isWorking = true;
    _error = null;
    notifyListeners();
    try {
      _info = info.withEnabled(await _setEnabled(enabled));
      return true;
    } catch (error) {
      _error = Errors.message(
        error,
        enabled ? 'turn the network drive on' : 'turn the network drive off',
      );
      return false;
    } finally {
      _isWorking = false;
      notifyListeners();
    }
  }
}
