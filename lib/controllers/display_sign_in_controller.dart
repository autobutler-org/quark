import 'package:flutter/foundation.dart';
import 'package:quark/services/sessions_service.dart';
import 'package:quark/services/settings_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// State behind the page a screen's QR code opens on the phone (#3435): ask,
/// approve the screen's code, then say it worked or why it didn't. The code
/// signs the screen in, or with `unlock` lets a screen already signed in
/// change album or sign out (#4722).
///
/// It also reads whether several people may use one screen (#3438), so the
/// prompt can say that anyone in front of a shared screen can show this
/// account's albums.
///
/// The calls arrive as parameters defaulting to
/// [SessionsService.approveDisplaySignIn] and [SettingsService.getSharedScreens],
/// so a test passes fakes. Failures stay raw; the page turns them into a
/// sentence with `Errors`.
class DisplaySignInController extends ChangeNotifier with SafeNotifier {
  /// Creates the controller for the screen showing [code]. A missing or empty
  /// code starts out failed with [Errors.displayCodeMissing].
  DisplaySignInController({
    required String? code,
    bool unlock = false,
    Future<void> Function(String code, {bool unlock}) approve =
        SessionsService.approveDisplaySignIn,
    Future<bool> Function() readShared = SettingsService.getSharedScreens,
  }) : _code = code?.trim() ?? '',
       _unlock = unlock,
       _approve = approve,
       _readShared = readShared {
    if (_code.isEmpty) {
      _status = DisplaySignInStatus.failed;
      _error = const MessageException(Errors.displayCodeMissing);
    }
  }

  final String _code;
  final bool _unlock;
  final Future<void> Function(String code, {bool unlock}) _approve;
  final Future<bool> Function() _readShared;

  DisplaySignInStatus _status = DisplaySignInStatus.ready;
  Object? _error;
  bool _shared = false;

  /// Which step the prompt shows.
  DisplaySignInStatus get status => _status;

  /// Why signing in the screen failed, or null.
  Object? get error => _error;

  /// Whether several people may use one screen, so others may be signed in
  /// to it too. False until [load] learns otherwise.
  bool get shared => _shared;

  /// Reads whether screens are shared. A failure leaves [shared] false: the
  /// prompt then says what a screen with one person on it does.
  Future<void> load() async {
    try {
      final shared = await _readShared();
      if (isDisposed) return;
      _shared = shared;
      notifyListeners();
    } catch (error) {
      debugPrint('[display_sign_in_controller.dart] load failed: $error');
    }
  }

  /// Signs the screen in, or unlocks it. Ignored unless the prompt is
  /// asking.
  Future<void> approve() async {
    if (_status != DisplaySignInStatus.ready) return;
    _status = DisplaySignInStatus.approving;
    _error = null;
    notifyListeners();
    try {
      await _approve(_code, unlock: _unlock);
      if (isDisposed) return;
      _status = DisplaySignInStatus.done;
    } catch (error) {
      if (isDisposed) return;
      _status = DisplaySignInStatus.failed;
      _error = error;
    }
    notifyListeners();
  }
}
