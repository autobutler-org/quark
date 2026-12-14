import 'package:flutter/foundation.dart';
import 'package:quark/services/auth_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';

/// Holds state for adding the signed-in account's recovery-phrase wrap to its
/// existing chat identity and vault key (#3530).
///
/// Follows the same pattern as `NewRecoveryPhraseController`: takes
/// [addWrapRequest] as an injectable parameter so widget tests pass fakes
/// without a mocking library.
class AddRecoveryPhraseWrapController extends ChangeNotifier with SafeNotifier {
  /// Creates a controller talking to [AuthService.addRecoveryPhraseWrap]
  /// unless overridden.
  AddRecoveryPhraseWrapController({
    Future<void> Function({
          required String password,
          required String recoveryPhrase,
        })
        addWrapRequest =
        AuthService.addRecoveryPhraseWrap,
  }) : _addWrapRequest = addWrapRequest;

  final Future<void> Function({
    required String password,
    required String recoveryPhrase,
  })
  _addWrapRequest;

  bool _isWorking = false;
  String? _error;

  /// Whether a request is in flight.
  bool get isWorking => _isWorking;

  /// User-facing copy for the last failure, from [Errors], or null.
  String? get error => _error;

  /// Confirms [password] and [recoveryPhrase] and adds the recovery-phrase
  /// wraps for the account's existing chat and vault keys. Returns true on
  /// success; returns false and populates [error] on failure.
  Future<bool> submit({
    required String password,
    required String recoveryPhrase,
  }) async {
    if (_isWorking) return false;
    _isWorking = true;
    _error = null;
    notifyListeners();
    try {
      await _addWrapRequest(password: password, recoveryPhrase: recoveryPhrase);
      return true;
    } catch (error) {
      _error = Errors.message(error, 'save your recovery phrase backup');
      return false;
    } finally {
      _isWorking = false;
      notifyListeners();
    }
  }
}
