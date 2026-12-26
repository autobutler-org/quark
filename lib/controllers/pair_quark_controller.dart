import 'package:flutter/foundation.dart';
import 'package:quark/models/pairing_link.dart';
import 'package:quark/models/server_identity.dart';
import 'package:quark/services/identity_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// State behind the page a scanned or opened pairing link
/// (`<home address>/connect?id=<Quark ID>`) lands on (#4873).
///
/// Parses the link, challenges `GET /api/v1/identity` with a fresh random
/// challenge, verifies that the presented key's Quark ID matches `id` and that
/// its signature verifies, and only then saves the address and pins the public
/// key on its `HostEntry`. Any mismatch or verification error saves nothing
/// and sets [step] to [ConnectQuarkStep.failed].
class PairQuarkController extends ChangeNotifier with SafeNotifier {
  /// Creates the controller for the pairing route [uri].
  PairQuarkController({
    required Uri uri,
    Future<ServerIdentity> Function(PairingLink link) verifyPairing =
        IdentityService.verifyPairingLink,
    Future<void> Function(PairingLink link, ServerIdentity identity) saveQuark =
        IdentityService.savePairedQuarkHost,
    bool isWeb = kIsWeb,
  }) : _link = PairingLink.tryParseRoute(uri, isWeb: isWeb),
       _verifyPairing = verifyPairing,
       _saveQuark = saveQuark;

  final PairingLink? _link;
  final Future<ServerIdentity> Function(PairingLink link) _verifyPairing;
  final Future<void> Function(PairingLink link, ServerIdentity identity)
  _saveQuark;

  ConnectQuarkStep _step = ConnectQuarkStep.connecting;
  bool _done = false;
  bool _started = false;
  Object? _error;
  String? _quarkName;

  /// Current progress step rendered by `ConnectQuarkStatus`.
  ConnectQuarkStep get step => _step;

  /// True once the Quark's ID verified and its address and pin were saved.
  bool get done => _done;

  /// Why pairing failed, or null.
  Object? get error => _error;

  /// The name the verified Quark reported, or null before verification.
  String? get quarkName => _quarkName;

  /// Verifies and pins the Quark named by the link. Runs once.
  Future<void> pair() async {
    if (_started) return;
    _started = true;
    final link = _link;
    if (link == null) {
      return _fail(const MessageException(Errors.pairingLinkInvalid));
    }

    try {
      final identity = await _verifyPairing(link);
      if (isDisposed) return;
      await _saveQuark(link, identity);
      if (isDisposed) return;
      _quarkName = identity.displayName;
      _done = true;
      notifyListeners();
    } catch (error) {
      _fail(error);
    }
  }

  void _fail(Object error) {
    if (isDisposed) return;
    _error = error;
    _step = ConnectQuarkStep.failed;
    notifyListeners();
  }
}
