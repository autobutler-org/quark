import 'package:flutter/foundation.dart';
import 'package:quark/services/auth_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';

/// Coordinates TOTP two-factor authentication status, enrollment, and disable
/// flows for the Settings Account tab (#1341).
class TotpController extends ChangeNotifier with SafeNotifier {
  /// Creates a controller backed by [AuthService] unless overridden in tests.
  TotpController({
    Future<TotpStatus> Function() getStatusRequest = AuthService.getTotpStatus,
    Future<TotpSetupData> Function({required String password}) setupRequest =
        AuthService.setupTotp,
    Future<TotpStatus> Function({required String code}) verifyRequest =
        AuthService.verifyTotp,
    Future<TotpStatus> Function({
          required String password,
          required String code,
        })
        disableRequest =
        AuthService.disableTotp,
  }) : _getStatusRequest = getStatusRequest,
       _setupRequest = setupRequest,
       _verifyRequest = verifyRequest,
       _disableRequest = disableRequest;

  final Future<TotpStatus> Function() _getStatusRequest;
  final Future<TotpSetupData> Function({required String password})
  _setupRequest;
  final Future<TotpStatus> Function({required String code}) _verifyRequest;
  final Future<TotpStatus> Function({
    required String password,
    required String code,
  })
  _disableRequest;

  bool _isLoadingStatus = false;
  bool _isWorking = false;
  bool _enabled = false;
  DateTime? _enabledAt;
  String? _statusError;
  String? _dialogError;
  TotpSetupData? _setupData;

  /// Whether the initial or refreshed status request is in flight.
  bool get isLoadingStatus => _isLoadingStatus;

  /// Whether a setup, verify, or disable request is in flight.
  bool get isWorking => _isWorking;

  /// Whether TOTP two-factor authentication is currently enabled.
  bool get enabled => _enabled;

  /// When TOTP was enabled, or null when disabled.
  DateTime? get enabledAt => _enabledAt;

  /// User-facing copy when loading status failed, or null.
  String? get statusError => _statusError;

  /// User-facing copy for the last dialog action failure, or null.
  String? get dialogError => _dialogError;

  /// Active setup secret and `otpauth://` URI waiting for 6-digit verification.
  TotpSetupData? get setupData => _setupData;

  /// Loads the signed-in account's current TOTP status.
  Future<void> loadStatus() async {
    if (_isLoadingStatus) return;
    _isLoadingStatus = true;
    _statusError = null;
    notifyListeners();
    try {
      final status = await _getStatusRequest();
      _enabled = status.enabled;
      _enabledAt = status.enabledAt;
    } catch (error) {
      _statusError = Errors.message(
        error,
        'load two-factor authentication status',
      );
    } finally {
      _isLoadingStatus = false;
      notifyListeners();
    }
  }

  /// Clears transient dialog error and pending setup payload before opening or
  /// after dismissing a setup/disable dialog.
  void clearDialogState() {
    _dialogError = null;
    _setupData = null;
    notifyListeners();
  }

  /// Verifies [password] and starts TOTP setup, populating [setupData].
  Future<bool> startSetup({required String password}) async {
    if (_isWorking) return false;
    _isWorking = true;
    _dialogError = null;
    notifyListeners();
    try {
      _setupData = await _setupRequest(password: password);
      return true;
    } catch (error) {
      _dialogError = Errors.message(error, 'start two-factor setup');
      return false;
    } finally {
      _isWorking = false;
      notifyListeners();
    }
  }

  /// Verifies the 6-digit [code] against the pending setup secret and enables
  /// two-factor authentication on success.
  Future<bool> verifySetup({required String code}) async {
    if (_isWorking) return false;
    _isWorking = true;
    _dialogError = null;
    notifyListeners();
    try {
      final status = await _verifyRequest(code: code);
      _enabled = status.enabled;
      _enabledAt = status.enabledAt;
      _setupData = null;
      _statusError = null;
      return true;
    } catch (error) {
      _dialogError = Errors.message(error, 'verify the authenticator code');
      return false;
    } finally {
      _isWorking = false;
      notifyListeners();
    }
  }

  /// Disables TOTP two-factor authentication after confirming [password] and
  /// [code].
  Future<bool> disable({required String password, required String code}) async {
    if (_isWorking) return false;
    _isWorking = true;
    _dialogError = null;
    notifyListeners();
    try {
      final status = await _disableRequest(password: password, code: code);
      _enabled = status.enabled;
      _enabledAt = status.enabledAt;
      _statusError = null;
      return true;
    } catch (error) {
      _dialogError = Errors.message(error, 'disable two-factor authentication');
      return false;
    } finally {
      _isWorking = false;
      notifyListeners();
    }
  }
}
