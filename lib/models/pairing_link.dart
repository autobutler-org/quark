// cspell:ignore EFGH IJKL MNOP
import 'package:flutter/foundation.dart';
import 'package:quark/models/server_identity.dart';
import 'package:quark/services/app_settings.dart';

/// A Quark pairing link (`<home address>/connect?id=<Quark ID>`) shown under
/// Quark admin › Network › Connect a device (#3217, #4873).
///
/// The link carries only the Quark's home address and its Quark ID — nothing
/// secret. Pasting it into an add-host form or opening it by scanning its QR
/// code verifies `/api/v0/identity` against [quarkId] before saving [address].
@immutable
class PairingLink {
  /// Creates a pairing link for [address] expecting [quarkId].
  const PairingLink({required this.address, required this.quarkId});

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

  /// Parses a pairing link from a routed [uri] (such as `/connect?id=...` on
  /// web or an absolute `https://quark.local/connect?id=...`).
  ///
  /// When [uri] is relative and [isWeb] is true, [address] is `'/'`, targeting
  /// the same origin the browser loaded the page from. Returns null when the
  /// path is not `/connect`, the scheme is not `http`/`https`, the host is
  /// missing off web, or `id` is not a valid Quark ID.
  static PairingLink? tryParseRoute(Uri uri, {required bool isWeb}) {
    final path = uri.path.replaceAll(RegExp(r'/+$'), '');
    if (path != '/connect') return null;
    final id = normalizeQuarkId(uri.queryParameters['id']);
    if (id == null) return null;

    if (uri.hasScheme) {
      final scheme = uri.scheme.toLowerCase();
      if ((scheme != 'https' && scheme != 'http') || uri.host.isEmpty) {
        return null;
      }
      final isDefaultPort =
          !uri.hasPort ||
          (scheme == 'https' && uri.port == 443) ||
          (scheme == 'http' && uri.port == 80);
      final origin = Uri(
        scheme: scheme,
        host: uri.host,
        port: isDefaultPort ? null : uri.port,
      ).toString();
      return PairingLink(address: origin, quarkId: id);
    }

    if (isWeb) {
      return PairingLink(address: '/', quarkId: id);
    }
    return null;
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
