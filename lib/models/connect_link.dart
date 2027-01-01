import 'dart:convert';

import 'package:quark/services/local_trust.dart';

/// What the QR code that connects a phone holds (#2345): how to reach a
/// Quark, the certificate to pin for it, and a code that signs the phone in.
///
/// It is a URL in the app's own scheme, so a phone's camera app opens it in
/// the Quark app:
///
/// ```text
/// quark://app/add-quark?v=1&n=quark&h=quark.local&h=192.168.1.20&fp=<sha256>&c=<code>
/// ```
///
/// - `v` is the format's version, 1. A link of a newer version is refused
///   rather than half read.
/// - `n` is the name to save the Quark under.
/// - `h` is a host the Quark answers on, repeated, best first: its `.local`
///   name, then its private IPv4 addresses for a phone that cannot resolve
///   `.local` names.
/// - `s` is the scheme, left out for `https`; `p` the port, left out for the
///   scheme's default.
/// - `fp` is the SHA-256 of the Quark's certificate in base64url without padding
///   (43 characters, to keep the code small enough to scan), pinned
///   before the first connection rather than trusted on first use.
/// - `c` is the one-time code from `POST /auth/connect-code`.
///
/// Every field but `v` and one `h` is optional, so a printed sticker that can
/// carry neither a certificate nor a code (phase 2 of #2345) is the same
/// format with fewer fields, and the same app reads both.
class ConnectLink {
  /// Creates a link to the Quark at [hosts].
  const ConnectLink({
    required this.hosts,
    this.name,
    this.scheme = 'https',
    this.port,
    this.certificateSha256,
    this.code,
  });

  /// The format version this app writes and reads.
  static const version = 1;

  /// The app's URL scheme, registered on Android and iOS.
  static const urlScheme = 'quark';

  /// The authority of every link; only the path is routed.
  static const urlHost = 'app';

  /// The path a link opens, the app's `AppRoutes.addQuark`.
  static const path = '/add-quark';

  /// The hosts the Quark answers on, best first. Never empty.
  final List<String> hosts;

  /// The name to save the Quark under, or null for one made from [hosts].
  final String? name;

  /// `https`, or `http` for a Quark serving plain HTTP.
  final String scheme;

  /// The port, or null for [scheme]'s default.
  final int? port;

  /// The lowercase hex SHA-256 of the Quark's certificate, or null.
  final String? certificateSha256;

  /// The one-time code that signs the phone in, or null.
  final String? code;

  /// The address to save for each of [hosts], in the same order:
  /// `https://quark.local`, `https://192.168.1.20:8443`.
  List<String> get addresses => [
    for (final host in hosts)
      Uri(scheme: scheme, host: host, port: port).toString(),
  ];

  /// [name], or the first host that is a name rather than an address, without
  /// its `.local`, or the first host.
  String get displayName {
    if (name != null && name!.isNotEmpty) return name!;
    final named = hosts.where((h) => !_isIpv4(h));
    final host = named.isEmpty ? hosts.first : named.first;
    return host.endsWith('.local')
        ? host.substring(0, host.length - '.local'.length)
        : host;
  }

  /// The link as a URL, for the QR code.
  Uri toUri() => Uri(
    scheme: urlScheme,
    host: urlHost,
    path: path,
    queryParameters: {
      'v': '$version',
      'n': ?name,
      'h': hosts,
      if (scheme != 'https') 's': scheme,
      if (port != null) 'p': '$port',
      if (certificateSha256 != null) 'fp': _hexToBase64Url(certificateSha256!),
      'c': ?code,
    },
  );

  /// Reads a link from [uri]'s query, as the app's `/connect` route receives
  /// it. Hosts that are not on the home network ([isLocalTrustHost]) are
  /// dropped. Null when it is not one this app can use: no host left, an unknown
  /// version, a scheme other than `http` or `https`, or a port or
  /// fingerprint that does not parse.
  static ConnectLink? parse(Uri uri) {
    final query = uri.queryParametersAll;
    String? one(String key) {
      final value = query[key]?.firstOrNull?.trim();
      return value == null || value.isEmpty ? null : value;
    }

    if (one('v') != '$version') return null;
    // Only hosts on the home network: the certificate pin is checked only
    // for those (`local_trust.dart`), and a QR code has no business pointing
    // the app anywhere else.
    final hosts = [
      for (final h in query['h'] ?? const <String>[])
        if (isBareHost(h.trim())) h.trim().toLowerCase(),
    ].where(isLocalTrustHost).toList();
    final scheme = one('s') ?? 'https';
    final portText = one('p');
    final port = portText == null ? null : int.tryParse(portText);
    final fpText = one('fp');
    final fingerprint = fpText == null ? null : _base64UrlToHex(fpText);
    if (hosts.isEmpty ||
        (scheme != 'https' && scheme != 'http') ||
        (portText != null && (port == null || port < 1 || port > 65535)) ||
        (fpText != null && fingerprint == null)) {
      return null;
    }
    return ConnectLink(
      hosts: hosts,
      name: one('n'),
      scheme: scheme,
      port: port,
      certificateSha256: fingerprint,
      code: one('c'),
    );
  }

  /// The longest link a QR code holds (`QuarkQrCode`): byte mode, level M,
  /// version 10.
  static const maxQrBytes = 213;

  /// Whether [toUri] fits in a QR code.
  bool get fitsQrCode => utf8.encode(toUri().toString()).length <= maxQrBytes;

  static final _sha256Hex = RegExp(r'^[0-9a-f]{64}$');

  static String _hexToBase64Url(String hex) {
    final h = hex.toLowerCase();
    return base64Url
        .encode([
          for (var i = 0; i + 1 < h.length; i += 2)
            int.parse(h.substring(i, i + 2), radix: 16),
        ])
        .replaceAll('=', '');
  }

  /// The lowercase hex of a 32-byte base64url, without padding, [text], or null.
  static String? _base64UrlToHex(String text) {
    if (text.length != 43) return null;
    try {
      final bytes = base64Url.decode('$text=');
      final hex = [
        for (final b in bytes) b.toRadixString(16).padLeft(2, '0'),
      ].join();
      return _sha256Hex.hasMatch(hex) ? hex : null;
    } on FormatException {
      return null;
    }
  }

  static final _hostPattern = RegExp(
    r'^[a-zA-Z0-9]([a-zA-Z0-9.-]*[a-zA-Z0-9])?$',
  );

  /// Whether [host] is a bare host name or IPv4 address: nothing that could
  /// smuggle a path, user info or port into the address built from it.
  static bool isBareHost(String host) => _hostPattern.hasMatch(host);

  static bool _isIpv4(String host) =>
      RegExp(r'^\d{1,3}(\.\d{1,3}){3}$').hasMatch(host);
}
