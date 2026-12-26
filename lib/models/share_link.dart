/// An expiring public share link returned by `/api/v1/shares` (#1338).
class ShareLink {
  /// Creates a share link record.
  const ShareLink({
    required this.id,
    required this.path,
    required this.deviceSerial,
    required this.relPath,
    required this.name,
    required this.isDir,
    required this.hasPassword,
    required this.expiresAt,
    required this.expired,
    required this.createdAt,
    required this.lastAccessedAt,
    required this.accessCount,
    required this.createdBy,
    required this.createdByUsername,
  });

  /// Database identifier.
  final int id;

  /// Relative public path such as `/s/<token>`.
  final String path;

  /// Storage device serial; empty for built-in storage.
  final String deviceSerial;

  /// Canonical file or folder path on [deviceSerial].
  final String relPath;

  /// Base name of the shared file or folder.
  final String name;

  /// Whether the shared item is a folder.
  final bool isDir;

  /// Whether a password is required to open the link.
  final bool hasPassword;

  /// When the link expires, or null when it never expires.
  final DateTime? expiresAt;

  /// Whether the Quark considers this link expired right now.
  final bool expired;

  /// When the link was created.
  final DateTime createdAt;

  /// When the link was last opened, or null if never opened.
  final DateTime? lastAccessedAt;

  /// Number of times the link has been downloaded.
  final int accessCount;

  /// User id of the account that created the link.
  final int createdBy;

  /// Username of the account that created the link.
  final String createdByUsername;

  /// Parses a share link JSON object from `/api/v1/shares`.
  factory ShareLink.fromJson(Map<String, dynamic> json) {
    DateTime? parseTime(Object? raw) {
      if (raw is! String || raw.isEmpty) return null;
      return DateTime.tryParse(raw)?.toLocal();
    }

    return ShareLink(
      id: (json['id'] as num?)?.toInt() ?? 0,
      path: json['path'] as String? ?? '',
      deviceSerial: json['deviceSerial'] as String? ?? '',
      relPath: json['relPath'] as String? ?? '',
      name: json['name'] as String? ?? '',
      isDir: json['isDir'] as bool? ?? false,
      hasPassword: json['hasPassword'] as bool? ?? false,
      expiresAt: parseTime(json['expiresAt']),
      expired: json['expired'] as bool? ?? false,
      createdAt: parseTime(json['createdAt']) ?? DateTime.now(),
      lastAccessedAt: parseTime(json['lastAccessedAt']),
      accessCount: (json['accessCount'] as num?)?.toInt() ?? 0,
      createdBy: (json['createdBy'] as num?)?.toInt() ?? 0,
      createdByUsername: json['createdByUsername'] as String? ?? '',
    );
  }
}

/// Formats a share link's expiry into plain, friendly words for non-technical
/// users (#1338).
String formatShareLinkExpiry({
  required DateTime? expiresAt,
  required bool expired,
  DateTime? now,
}) {
  if (expiresAt == null) return 'Never expires';
  final current = now ?? DateTime.now();
  if (expired || !expiresAt.isAfter(current)) return 'Expired';
  final remaining = expiresAt.difference(current);
  if (remaining.inMinutes < 60) {
    final mins = remaining.inMinutes.clamp(1, 59);
    return mins == 1 ? 'Expires in 1 minute' : 'Expires in $mins minutes';
  }
  if (remaining.inHours < 24) {
    final hours = remaining.inHours;
    return hours == 1 ? 'Expires in 1 hour' : 'Expires in $hours hours';
  }
  final days = (remaining.inHours / 24).ceil();
  return days == 1 ? 'Expires tomorrow' : 'Expires in $days days';
}
