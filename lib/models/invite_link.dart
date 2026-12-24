import 'dart:convert';

import 'package:quark/models/connect_link.dart';
import 'package:quark/services/local_trust.dart';

/// What a family-member invitation QR code or link holds (#4450): how to reach
/// the household Quark on the home network, its certificate fingerprint to pin,
/// and the single-use invitation code.
///
/// The app deep link follows the same compact format as [ConnectLink]:
///
/// ```text
/// quark://app/invite?v=1&n=kitchen&h=kitchen.local&h=192.168.1.20&fp=<sha256>&c=<code>
/// ```
///
/// An invitation may also arrive as a web link (`https://kitchen.local/invite?c=<code>`)
/// or as a bare invitation code pasted into the app's invitation screen.
class InviteLink {
  /// Creates an invitation link.
  const InviteLink({
    required this.code,
    this.hosts = const [],
    this.name,
    this.scheme = 'https',
    this.port,
    this.certificateSha256,
  });

  /// The format version this app writes and reads.
  static const version = 1;

  /// The route path in both `quark://app/invite` and browser URLs.
  static const path = '/invite';

  /// The single-use invitation code.
  final String code;

  /// Home-network hosts the Quark answers on, best first. May be empty when
  /// the link came from the Quark's own browser URL or a pasted bare code.
  final List<String> hosts;

  /// The name to save the Quark under, or null for one derived from [hosts].
  final String? name;

  /// `https`, or `http` for a Quark serving plain HTTP.
  final String scheme;

  /// The port, or null for [scheme]'s default.
  final int? port;

  /// Lowercase hex SHA-256 of the Quark's certificate, or null.
  final String? certificateSha256;

  /// Whether this link carries home-network hosts for automatic Quark setup.
  bool get hasHosts => hosts.isNotEmpty;

  /// Full base URLs for each host in [hosts], in order.
  List<String> get addresses => [
    for (final host in hosts)
      Uri(scheme: scheme, host: host, port: port).toString(),
  ];

  /// Display name for the Quark: [name], else the first named host without
  /// `.local`, else the first host, else `'your Quark'`.
  String get displayName {
    if (name != null && name!.isNotEmpty) return name!;
    if (hosts.isEmpty) return 'your Quark';
    final named = hosts.where((h) => !_isIpv4(h));
    final host = named.isEmpty ? hosts.first : named.first;
    return host.endsWith('.local')
        ? host.substring(0, host.length - '.local'.length)
        : host;
  }

  /// Encodes this link as a `quark://app/invite?...` URI for a QR code or
  /// messaging app.
  Uri toAppUri() => Uri(
    scheme: ConnectLink.urlScheme,
    host: ConnectLink.urlHost,
    path: path,
    queryParameters: {
      'v': '$version',
      'n': ?name,
      if (hosts.isNotEmpty) 'h': hosts,
      if (scheme != 'https') 's': scheme,
      if (port != null) 'p': '$port',
      if (certificateSha256 != null) 'fp': _hexToBase64Url(certificateSha256!),
      'c': code,
    },
  );

  /// Whether [toAppUri] fits inside `QuarkQrCode`'s byte budget.
  bool get fitsQrCode =>
      utf8.encode(toAppUri().toString()).length <= ConnectLink.maxQrBytes;

  /// Parses a `/invite` route URI — either a `quark://app/invite?v=1&...` deep
  /// link with local hosts or a bare `/invite?c=<code>` link.
  ///
  /// Returns null when the URI has no valid invitation code, has an unknown
  /// version, or carries malformed port/fingerprint parameters.
  static InviteLink? parseRouteUri(Uri uri) {
    final query = uri.queryParametersAll;
    String? one(String key) {
      final value = query[key]?.firstOrNull?.trim();
      return value == null || value.isEmpty ? null : value;
    }

    final code = one('c');
    if (code == null || !_isCode(code)) return null;

    final rawVersion = one('v');
    if (rawVersion != null && rawVersion != '$version') return null;

    final rawHosts = query['h'] ?? const <String>[];
    final hosts = [
      for (final h in rawHosts)
        if (_isHost(h.trim())) h.trim().toLowerCase(),
    ].where(isLocalTrustHost).toList();
    // If the link explicitly carried hosts (a versioned deep link) and none
    // survived local-trust filtering, reject rather than half-read.
    if (rawHosts.isNotEmpty && hosts.isEmpty) return null;

    final scheme = one('s') ?? 'https';
    final portText = one('p');
    final port = portText == null ? null : int.tryParse(portText);
    final fpText = one('fp');
    final fingerprint = fpText == null ? null : _base64UrlToHex(fpText);
    if ((scheme != 'https' && scheme != 'http') ||
        (portText != null && (port == null || port < 1 || port > 65535)) ||
        (fpText != null && fingerprint == null)) {
      return null;
    }

    return InviteLink(
      code: code.toLowerCase(),
      hosts: hosts,
      name: one('n'),
      scheme: scheme,
      port: port,
      certificateSha256: fingerprint,
    );
  }

  /// Parses whatever an invited person pasted into the code box: a
  /// `quark://app/invite?...` link, an `http(s)://.../invite?c=<code>` link,
  /// or a bare invitation code. Returns null when the text is none of those.
  static InviteLink? parseInput(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    if (_isCode(trimmed)) {
      return InviteLink(code: trimmed.toLowerCase());
    }
    final uri = Uri.tryParse(trimmed);
    if (uri == null) return null;
    if (uri.scheme == ConnectLink.urlScheme && uri.path == path) {
      return parseRouteUri(uri);
    }
    if ((uri.scheme == 'https' || uri.scheme == 'http') &&
        uri.path == path &&
        uri.host.isNotEmpty) {
      final parsed = parseRouteUri(uri);
      if (parsed == null) return null;
      if (parsed.hasHosts) return parsed;
      final host = uri.host.toLowerCase();
      if (_isHost(host) && isLocalTrustHost(host)) {
        final defaultPort = uri.scheme == 'http' ? 80 : 443;
        return InviteLink(
          code: parsed.code,
          hosts: [host],
          name: parsed.name,
          scheme: uri.scheme,
          port: uri.hasPort && uri.port != defaultPort ? uri.port : null,
          certificateSha256: parsed.certificateSha256,
        );
      }
      return parsed;
    }
    return null;
  }

  /// Builds an [InviteLink] for a newly created invitation, dropping trailing
  /// fallback hosts if needed so the QR code always fits in [QuarkQrCode].
  static InviteLink forCreated({
    required String code,
    required List<String> hosts,
    required String quarkName,
    String? certificateSha256,
    Uri? origin,
  }) {
    final browserHost = origin?.host.toLowerCase() ?? '';
    final allHosts = [
      for (final h in hosts)
        if (_isHost(h.trim()) && isLocalTrustHost(h.trim().toLowerCase()))
          h.trim().toLowerCase(),
      if (browserHost.isNotEmpty &&
          browserHost != 'localhost' &&
          !browserHost.startsWith('127.') &&
          browserHost != '::1' &&
          _isHost(browserHost) &&
          isLocalTrustHost(browserHost) &&
          !hosts.map((h) => h.toLowerCase()).contains(browserHost))
        browserHost,
    ];
    final scheme = origin != null && origin.scheme == 'http' ? 'http' : 'https';
    final defaultPort = scheme == 'http' ? 80 : 443;
    final port = origin != null && origin.hasPort && origin.port != defaultPort
        ? origin.port
        : null;
    InviteLink build(List<String> subset) => InviteLink(
      code: code,
      hosts: subset,
      name: quarkName,
      scheme: scheme,
      port: port,
      certificateSha256: certificateSha256,
    );
    var kept = allHosts;
    while (kept.length > 1 && !build(kept).fitsQrCode) {
      kept = kept.sublist(0, kept.length - 1);
    }
    return build(kept);
  }

  static final _sha256Hex = RegExp(r'^[0-9a-f]{64}$');
  static final _codePattern = RegExp(r'^[a-zA-Z2-7]{16,64}$');
  static final _hostPattern = RegExp(
    r'^[a-zA-Z0-9]([a-zA-Z0-9.-]*[a-zA-Z0-9])?$',
  );

  static bool _isCode(String value) => _codePattern.hasMatch(value);
  static bool _isHost(String host) => _hostPattern.hasMatch(host);
  static bool _isIpv4(String host) =>
      RegExp(r'^\d{1,3}(\.\d{1,3}){3}$').hasMatch(host);

  static String _hexToBase64Url(String hex) {
    final h = hex.toLowerCase();
    return base64Url
        .encode([
          for (var i = 0; i + 1 < h.length; i += 2)
            int.parse(h.substring(i, i + 2), radix: 16),
        ])
        .replaceAll('=', '');
  }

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
}
