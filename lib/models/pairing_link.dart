// cspell:ignore EFGH IJKL MNOP
import 'package:flutter/foundation.dart';
import 'package:quark/models/connect_link.dart';
import 'package:quark/models/server_identity.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/local_trust.dart';

/// A Quark pairing link shown under Settings › Network › Connect a device
/// (#3217, #4873, #6091). It comes in two forms:
///
/// ```text
/// https://quark.local/connect?id=ABCD-EFGH-IJKL-MNOP
/// quark://app/connect?h=quark.local&id=ABCD-EFGH-IJKL-MNOP
/// ```
///
/// The first is the Quark's home address with its ID, written out for a
/// laptop's browser. The second is the QR code ([toAppUri]): a link in the
/// app's own scheme, so a phone's camera opens it in the Quark app rather than
/// a browser. `h` is the home host, `s` the scheme when it is not `https` and
/// `p` the port when it is not the scheme's default, as in [ConnectLink].
///
/// Both carry only the Quark's home address and its Quark ID — never a sign-in
/// code, session or key. Pasting one into an add-host form or opening it by
/// scanning its QR code verifies `/api/v1/identity` against [quarkId] before
/// saving [address].
@immutable
class PairingLink {
  /// Creates a pairing link for [address] expecting [quarkId].
  const PairingLink({required this.address, required this.quarkId});

  /// The path both forms open, the app's `AppRoutes.connect`.
  static const path = '/connect';

  /// The Quark's origin address to save (e.g. `https://quark.local`, or `'/'`
  /// on web when opened on the same origin).
  final String address;

  /// The normalized Quark ID (`XXXX-XXXX-XXXX-XXXX`) from the `id` query
  /// parameter.
  final String quarkId;

  /// Whether [raw] looks like an attempt to paste a `/connect` pairing link,
  /// even if its `id` parameter is missing or malformed. Used by input forms
  /// so a broken pairing link shows a pairing-link error instead of being
  /// saved verbatim as a host address.
  static bool looksLikePairingLink(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return false;
    final uri = Uri.tryParse(normalizeHostAddress(trimmed));
    if (uri == null) return false;
    final path = uri.path.replaceAll(RegExp(r'/+$'), '');
    return path == '/connect';
  }

  /// Parses a pasted pairing link such as
  /// `https://quark.local/connect?id=ABCD-EFGH-IJKL-MNOP` (or schemeless
  /// `quark.local/connect?id=ABCD-EFGH-IJKL-MNOP`). Returns null when [raw]
  /// is not a valid pairing link.
  static PairingLink? tryParse(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    final normalized = normalizeHostAddress(trimmed);
    final uri = Uri.tryParse(normalized);
    if (uri == null) return null;
    return tryParseRoute(uri, isWeb: false);
  }

  /// Parses a pairing link from a routed [uri]: `/connect?id=...` on web, an
  /// absolute `https://quark.local/connect?id=...`, or the app link
  /// `quark://app/connect?h=quark.local&id=...` a scanned code opens.
  ///
  /// When [uri] is relative and [isWeb] is true, [address] is `'/'`, targeting
  /// the same origin the browser loaded the page from, and `h` is ignored.
  /// Returns null when the path is not `/connect`, the scheme is not `http`,
  /// `https` or the app's, the host is missing off web, an app link's `h` is
  /// not on the home network ([isLocalTrustHost]) or its `s` or `p` does not
  /// parse, or `id` is not a valid Quark ID.
  static PairingLink? tryParseRoute(Uri uri, {required bool isWeb}) {
    final routePath = uri.path.replaceAll(RegExp(r'/+$'), '');
    if (routePath != path) return null;
    final id = normalizeQuarkId(uri.queryParameters['id']);
    if (id == null) return null;

    final isAppLink =
        uri.scheme.toLowerCase() == ConnectLink.urlScheme &&
        uri.host.toLowerCase() == ConnectLink.urlHost;
    if (isAppLink || (!uri.hasScheme && !isWeb)) {
      final address = _appLinkAddress(uri);
      return address == null
          ? null
          : PairingLink(address: address, quarkId: id);
    }

    if (uri.hasScheme) {
      final scheme = uri.scheme.toLowerCase();
      if ((scheme != 'https' && scheme != 'http') || uri.host.isEmpty) {
        return null;
      }
      return PairingLink(
        address: _origin(scheme, uri.host, uri.hasPort ? uri.port : null),
        quarkId: id,
      );
    }

    if (isWeb) {
      return PairingLink(address: '/', quarkId: id);
    }
    return null;
  }

  /// The link as the QR code holds it, in the app's own scheme, or null when
  /// [address] has no host on the home network to put in it (#6091).
  Uri? toAppUri() {
    final origin = Uri.tryParse(address);
    if (origin == null ||
        (origin.scheme != 'https' && origin.scheme != 'http') ||
        !ConnectLink.isBareHost(origin.host) ||
        !isLocalTrustHost(origin.host)) {
      return null;
    }
    final canonical = Uri.parse(
      _origin(origin.scheme, origin.host, origin.hasPort ? origin.port : null),
    );
    return Uri(
      scheme: ConnectLink.urlScheme,
      host: ConnectLink.urlHost,
      path: path,
      queryParameters: {
        'h': origin.host.toLowerCase(),
        if (origin.scheme != 'https') 's': origin.scheme,
        if (canonical.hasPort) 'p': '${canonical.port}',
        'id': quarkId,
      },
    );
  }

  /// The origin an app link's `h`, `s` and `p` name, or null when they do not
  /// name one on the home network: a code has no business pointing the app
  /// anywhere else.
  static String? _appLinkAddress(Uri uri) {
    final query = uri.queryParameters;
    final host = query['h']?.trim().toLowerCase() ?? '';
    final scheme = query['s']?.trim().toLowerCase() ?? 'https';
    final portText = query['p']?.trim();
    final port = portText == null ? null : int.tryParse(portText);
    if (!ConnectLink.isBareHost(host) ||
        !isLocalTrustHost(host) ||
        (scheme != 'https' && scheme != 'http') ||
        (portText != null && (port == null || port < 1 || port > 65535))) {
      return null;
    }
    return _origin(scheme, host, port);
  }

  /// `scheme://host[:port]`, leaving out [port] when it is [scheme]'s default.
  static String _origin(String scheme, String host, int? port) {
    final isDefaultPort =
        port == null ||
        (scheme == 'https' && port == 443) ||
        (scheme == 'http' && port == 80);
    return Uri(
      scheme: scheme,
      host: host,
      port: isDefaultPort ? null : port,
    ).toString();
  }

  @override
  bool operator ==(Object other) =>
      other is PairingLink &&
      other.address == address &&
      other.quarkId == quarkId;

  @override
  int get hashCode => Object.hash(address, quarkId);

  @override
  String toString() => 'PairingLink(address: $address, quarkId: $quarkId)';
}
