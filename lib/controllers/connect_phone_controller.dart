import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:quark/models/connect_link.dart';
import 'package:quark/services/sessions_service.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';

/// State behind the browser's Connect a phone page (#2345): makes a connect
/// code, turns it into the [ConnectLink] the QR code shows, and counts down
/// until it runs out.
///
/// A code that runs out is not replaced by itself. Each one signs whoever
/// scans it in, so a new one is made only when the user asks with [load].
///
/// The link's scheme and port are the browser's own ([origin]), since that is
/// how this Quark is being served. Its hosts are the ones the Quark reports,
/// then the browser's host when it is on the home network and not this
/// machine's loopback.
///
/// The call arrives as a parameter defaulting to
/// [SessionsService.createConnectCode], and the clock as [now], so a test
/// passes fakes. A failure stays raw; the page turns it into a sentence with
/// `Errors`.
class ConnectPhoneController extends ChangeNotifier with SafeNotifier {
  /// Creates the controller for a browser at [origin], [Uri.base] by default.
  ConnectPhoneController({
    Future<ConnectCode> Function() create = SessionsService.createConnectCode,
    Uri? origin,
    DateTime Function() now = DateTime.now,
  }) : _create = create,
       _origin = origin ?? Uri.base,
       _now = now;

  final Future<ConnectCode> Function() _create;
  final Uri _origin;
  final DateTime Function() _now;

  Timer? _ticker;
  DateTime? _expiresAt;
  String? _link;
  Duration? _remaining;
  bool _isLoading = false;
  Object? _error;

  /// What the QR code holds, null until a code has been made.
  String? get link => _link;

  /// How long the code has left, [Duration.zero] once it ran out.
  Duration? get remaining => _remaining;

  /// Whether a code is on its way.
  bool get isLoading => _isLoading;

  /// Why the last code could not be made, or null.
  Object? get error => _error;

  /// Makes a new code, replacing the one shown.
  Future<void> load() async {
    if (_isLoading) return;
    _ticker?.cancel();
    _isLoading = true;
    _error = null;
    _link = null;
    _remaining = null;
    notifyListeners();
    try {
      final code = await _create();
      if (isDisposed) return;
      _link = linkFor(code, _origin).toUri().toString();
      _expiresAt = _now().add(code.expiresIn);
      _ticker = Timer.periodic(const Duration(seconds: 1), (_) => _tick());
      _tick();
    } catch (error) {
      if (isDisposed) return;
      _error = error;
    } finally {
      if (!isDisposed) {
        _isLoading = false;
        notifyListeners();
      }
    }
  }

  /// The link for [code] as served at [origin], with as many of its hosts as
  /// fit in a QR code.
  @visibleForTesting
  static ConnectLink linkFor(ConnectCode code, Uri origin) {
    final browserHost = origin.host.toLowerCase();
    final hosts = [
      ...code.hosts,
      if (browserHost.isNotEmpty &&
          browserHost != 'localhost' &&
          !browserHost.startsWith('127.') &&
          browserHost != '::1' &&
          !code.hosts.contains(browserHost))
        browserHost,
    ];
    final scheme = origin.scheme == 'http' ? 'http' : 'https';
    ConnectLink link(List<String> hosts) => ConnectLink(
      hosts: hosts,
      scheme: scheme,
      port: origin.hasPort && origin.port != (scheme == 'http' ? 80 : 443)
          ? origin.port
          : null,
      certificateSha256: code.certificateSha256,
      code: code.code,
    );
    // A QR code holds ConnectLink.maxQrBytes: the last, least likely hosts
    // go first, and the `.local` name always stays.
    var kept = hosts;
    while (kept.length > 1 && !link(kept).fitsQrCode) {
      kept = kept.sublist(0, kept.length - 1);
    }
    return link(kept);
  }

  void _tick() {
    final expiresAt = _expiresAt;
    if (expiresAt == null || isDisposed) return;
    final left = expiresAt.difference(_now());
    _remaining = left.isNegative ? Duration.zero : left;
    if (_remaining == Duration.zero) _ticker?.cancel();
    notifyListeners();
  }

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }
}
