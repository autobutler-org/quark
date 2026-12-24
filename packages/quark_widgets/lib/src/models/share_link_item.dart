/// One expiring public share link rendered by `ShareLinksCard` or
/// `ShareSheet` (#1338).
class ShareLinkItem {
  /// Creates an immutable share link item.
  const ShareLinkItem({
    required this.id,
    required this.url,
    required this.name,
    required this.expiryText,
    this.location,
    this.isDir = false,
    this.hasPassword = false,
    this.isExpired = false,
    this.accessCount = 0,
    this.createdBy,
  });

  /// Stable identifier used for widget keys and callbacks.
  final int id;

  /// Full URL a recipient opens in a browser.
  final String url;

  /// Display name of the shared file or folder.
  final String name;

  /// Plain-language expiry status such as `"Expires in 6 days"`,
  /// `"Never expires"`, or `"Expired"`.
  final String expiryText;

  /// Optional folder path or location line shown in the management list.
  final String? location;

  /// Whether the shared target is a folder (downloaded as a zip).
  final bool isDir;

  /// Whether recipients must enter a password to open the link.
  final bool hasPassword;

  /// Whether the link has passed its expiry time.
  final bool isExpired;

  /// How many times the link has been opened.
  final int accessCount;

  /// Optional username of the person who created the link (shown to admins
  /// when another account created it).
  final String? createdBy;
}
