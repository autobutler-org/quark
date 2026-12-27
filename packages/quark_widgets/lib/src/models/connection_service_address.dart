/// Reads the address of a connection service from what a person typed, pasted
/// or scanned.
abstract final class ConnectionServiceAddress {
  /// The query parameter of a connection service's QR code that holds its
  /// address: `quark://app/settings/network?connect=https://connect.example`.
  static const linkParam = 'connect';

  /// The service's `https` address without a trailing slash, or null when
  /// [raw] holds none. A bare host gets `https://`, and a QR code's link
  /// gives the address inside it. Plain `http`, a username, a query or a
  /// fragment is refused, as the Quark refuses them.
  static String? parse(String raw) {
    var text = raw.trim();
    final link = Uri.tryParse(text);
    if (link != null && link.scheme == 'quark') {
      text = link.queryParameters[linkParam]?.trim() ?? '';
    }
    if (text.isEmpty) return null;
    if (!text.contains('://')) text = 'https://$text';
    final uri = Uri.tryParse(text);
    if (uri == null ||
        uri.scheme != 'https' ||
        !_host.hasMatch(uri.host) ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment) {
      return null;
    }
    return uri.toString().replaceFirst(RegExp(r'/+$'), '');
  }

  static final _host = RegExp(
    r'^[a-z0-9]([a-z0-9.-]*[a-z0-9])?$',
    caseSensitive: false,
  );
}
