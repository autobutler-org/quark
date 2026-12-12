import 'package:flutter/foundation.dart';
import 'package:quark/services/sessions_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// State behind the page a screen's QR code opens on the phone (#3435): ask,
/// approve the screen's code, then say it worked or why it didn't.
///
/// The approval call arrives as a parameter defaulting to
/// [SessionsService.approveDisplaySignIn], so a test passes a fake. Failures
/// stay raw; the page turns them into a sentence with `Errors`.
class DisplaySignInController extends ChangeNotifier with SafeNotifier {
  /// Creates the controller for the screen showing [code]. A missing or empty
  /// code starts out failed with [Errors.displayCodeMissing].
  DisplaySignInController({
    required String? code,
    Future<void> Function(String code) approve =
        SessionsService.approveDisplaySignIn,
  }) : _code = code?.trim() ?? '',
       _approve = approve {
    if (_code.isEmpty) {
      _status = DisplaySignInStatus.failed;
      _error = const MessageException(Errors.displayCodeMissing);
    }
  }

  final String _code;
  final Future<void> Function(String code) _approve;

  DisplaySignInStatus _status = DisplaySignInStatus.ready;
  Object? _error;

  /// Which step the prompt shows.
  DisplaySignInStatus get status => _status;

  /// Why signing in the screen failed, or null.
  Object? get error => _error;

  /// Signs the screen in. Ignored unless the prompt is asking.
  Future<void> approve() async {
    if (_status != DisplaySignInStatus.ready) return;
    _status = DisplaySignInStatus.approving;
    _error = null;
    notifyListeners();
    try {
      await _approve(_code);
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
