import 'package:flutter/foundation.dart';
import 'package:quark/models/connect_link.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/auth_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// State behind the page a connect QR code opens in the app on a phone
/// (#2345): find the Quark, save it with its certificate pinned, and sign in
/// with the code.
///
/// The hosts in the code are tried in order, and the first that answers is
/// saved: the `.local` name, then the addresses for a phone that cannot
/// resolve it. Finding one sends nothing secret, and its certificate is
/// pinned before the code is sent, so the code reaches only the Quark that
/// made the QR code. A Quark already saved at that address is switched to
/// and keeps its pin.
///
/// [done] turns true once the phone is signed in; the page then moves on. A
/// code that no longer works leaves the Quark saved and the step at
/// [ConnectQuarkStep.signIn], with the reason in [error].
///
/// The calls arrive as parameters defaulting to [AuthService.isReachable],
/// [useConnectedQuark] and [AuthService.redeemConnectCode], so a test passes
/// fakes. Failures stay raw; the page turns them into a sentence with
/// `Errors`.
class ConnectController extends ChangeNotifier with SafeNotifier {
  /// Creates the controller for the link the app was opened with, [uri].
  ConnectController({
    required Uri uri,
    Future<bool> Function(String address) isReachable = AuthService.isReachable,
    Future<void> Function(ConnectLink link, String address) useQuark =
        useConnectedQuark,
    Future<void> Function(String code) redeem = AuthService.redeemConnectCode,
    bool isWeb = kIsWeb,
  }) : _link = ConnectLink.parse(uri),
       _isReachable = isReachable,
       _useQuark = useQuark,
       _redeem = redeem,
       _isWeb = isWeb;

  final ConnectLink? _link;
  final Future<bool> Function(String address) _isReachable;
  final Future<void> Function(ConnectLink link, String address) _useQuark;
  final Future<void> Function(String code) _redeem;
  final bool _isWeb;

  ConnectQuarkStep _step = ConnectQuarkStep.connecting;
  bool _done = false;
  bool _started = false;
  Object? _error;

  /// Which step the page shows.
  ConnectQuarkStep get step => _step;

  /// Whether the phone is signed in.
  bool get done => _done;

  /// Why the phone is not signed in, or null.
  Object? get error => _error;

  /// The name of the Quark the code points at, or null for a code the app
  /// cannot read.
  String? get quarkName => _link?.displayName;

  /// Connects. Runs once.
  Future<void> connect() async {
    if (_started) return;
    _started = true;
    final link = _link;
    if (link == null || _isWeb) {
      return _fail(
        MessageException(
          link == null ? Errors.connectLinkInvalid : Errors.connectNeedsApp,
        ),
      );
    }

    String? address;
    for (final candidate in link.addresses) {
      if (await _isReachable(candidate)) {
        address = candidate;
        break;
      }
      if (isDisposed) return;
    }
    if (address == null) {
      return _fail(
        MessageException(
          await unreachableMessage(
            link.addresses,
            otherwise: Errors.connectUnreachable,
          ),
        ),
      );
    }
    try {
      await _useQuark(link, address);
    } catch (error) {
      return _fail(error);
    }

    final code = link.code;
    try {
      if (code != null) await _redeem(code);
      if (isDisposed) return;
      _done = code != null;
      if (!_done) _step = ConnectQuarkStep.signIn;
    } catch (error) {
      if (isDisposed) return;
      _error = error;
      _step = ConnectQuarkStep.signIn;
    }
    notifyListeners();
  }

  void _fail(Object error) {
    if (isDisposed) return;
    _error = error;
    _step = ConnectQuarkStep.failed;
    notifyListeners();
  }
}

/// Saves the Quark [link] points at under [address], with its certificate
/// pinned, and makes it the active Quark; one already saved there is switched
/// to, and pinned only if it has no pin yet ([AppSettings.pinCertificate]).
Future<void> useConnectedQuark(ConnectLink link, String address) async {
  final settings = AppSettings.instance;
  final fingerprint = link.certificateSha256;
  final saved = settings.hosts.indexWhere(
    (h) => normalizeHostAddress(h.hostAddress) == address,
  );
  if (saved < 0) {
    await settings.addHost(
      HostEntry(name: link.displayName, hostAddress: address),
      certificateSha256: fingerprint,
    );
    return;
  }
  if (fingerprint != null) await settings.pinCertificate(address, fingerprint);
  await settings.setActiveIndex(saved);
}
