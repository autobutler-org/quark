import 'package:flutter/foundation.dart';
import 'package:quark/models/ssh_access_status.dart';
import 'package:quark/services/ssh_access_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';

/// The SSH access section of the settings page (#2131): its status and every
/// change an admin can make.
///
/// Service calls arrive as function parameters defaulting to the real static
/// methods, so a test passes fakes without a mocking library.
class SshAccessController extends ChangeNotifier with SafeNotifier {
  /// Creates a controller talking to the real [SshAccessService] unless
  /// overridden.
  SshAccessController({
    Future<SshAccessStatus> Function() getStatus = SshAccessService.getStatus,
    Future<void> Function(bool enabled) setEnabled =
        SshAccessService.setEnabled,
    Future<void> Function(String key) addKey = SshAccessService.addKey,
    Future<void> Function(String fingerprint) removeKey =
        SshAccessService.removeKey,
  }) : _getStatus = getStatus,
       _setEnabled = setEnabled,
       _addKey = addKey,
       _removeKey = removeKey;

  final Future<SshAccessStatus> Function() _getStatus;
  final Future<void> Function(bool enabled) _setEnabled;
  final Future<void> Function(String key) _addKey;
  final Future<void> Function(String fingerprint) _removeKey;

  SshAccessStatus? _status;
  bool _isLoading = false;
  bool _isWorking = false;
  String? _error;

  /// The last status the Quark sent, or null before the first load.
  SshAccessStatus? get status => _status;

  /// Whether the status is being fetched.
  bool get isLoading => _isLoading;

  /// Whether a change is in flight. The section disables its controls.
  bool get isWorking => _isWorking;

  /// User-facing copy for the last failure, or null. Always from [Errors].
  String? get error => _error;

  /// Whether the section has anything to show. False on a shared host
  /// (#5458), where SSH access belongs to the computer and not to the Quark.
  bool get isOffered => !(_status?.isSharedHost ?? false);

  /// Why SSH access can't be managed, or null when it can (or the status is
  /// not known yet).
  String? get unavailableReason {
    final status = _status;
    if (status == null || status.available) return null;
    return Errors.sshUnavailable(status.reason);
  }

  /// Fetches the status.
  Future<void> load() async {
    _isLoading = true;
    notifyListeners();
    try {
      _status = await _getStatus();
      _error = null;
    } catch (error) {
      _error = Errors.message(error, 'load SSH access');
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  /// Turns SSH access on or off. True on success.
  Future<bool> setEnabled(bool enabled) => _change(
    () => _setEnabled(enabled),
    enabled ? 'turn on SSH access' : 'turn off SSH access',
  );

  /// Allows [key] to sign in. True on success.
  Future<bool> addKey(String key) => _change(() => _addKey(key), 'add the key');

  /// Stops the key with [fingerprint] signing in. True on success.
  Future<bool> removeKey(String fingerprint) =>
      _change(() => _removeKey(fingerprint), 'remove the key');

  /// Runs [request], then reloads the status.
  /// [action] names what was attempted, for [Errors.message].
  Future<bool> _change(Future<void> Function() request, String action) async {
    _isWorking = true;
    _error = null;
    notifyListeners();
    try {
      await request();
      _status = await _getStatus();
      return true;
    } catch (error) {
      _error = Errors.message(error, action);
      return false;
    } finally {
      _isWorking = false;
      notifyListeners();
    }
  }
}
