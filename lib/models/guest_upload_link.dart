import 'package:quark/models/share_link.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// One guest's contribution summary returned on a guest upload link (#4183).
class GuestUploadContributorRecord {
  /// Creates a contributor record.
  const GuestUploadContributorRecord({
    required this.name,
    required this.photoCount,
    required this.totalBytes,
    this.lastUploadedAt,
  });

  /// Optional display name typed by the guest; empty when unnamed.
  final String name;

  /// Number of photos and videos added by this guest.
  final int photoCount;

  /// Total bytes added by this guest.
  final int totalBytes;

  /// When this guest last uploaded a photo, or null.
  final DateTime? lastUploadedAt;

  /// Maps onto the package widget's immutable value type.
  GuestUploadContributor toItem() => GuestUploadContributor(
    name: name,
    photoCount: photoCount,
    totalBytes: totalBytes,
  );

  /// Parses a contributor JSON object from `/api/v1/albums/{id}/guest-upload-links`.
  factory GuestUploadContributorRecord.fromJson(Map<String, dynamic> json) {
    final rawTime = json['lastUploadedAt'];
    return GuestUploadContributorRecord(
      name: json['name'] as String? ?? '',
      photoCount: (json['photoCount'] as num?)?.toInt() ?? 0,
      totalBytes: (json['totalBytes'] as num?)?.toInt() ?? 0,
      lastUploadedAt: rawTime is String && rawTime.isNotEmpty
          ? DateTime.tryParse(rawTime)?.toLocal()
          : null,
    );
  }
}

/// One write-only album guest upload link returned by
/// `/api/v1/albums/{id}/guest-upload-links` (#4183).
class GuestUploadLink {
  /// Creates a guest upload link record.
  const GuestUploadLink({
    required this.id,
    required this.albumId,
    required this.path,
    required this.deviceSerial,
    required this.relPath,
    required this.expiresAt,
    required this.expired,
    required this.createdAt,
    required this.lastAccessedAt,
    required this.maxUploads,
    required this.maxBytes,
    required this.uploadedCount,
    required this.uploadedBytes,
    this.contributors = const [],
  });

  /// Database identifier.
  final int id;

  /// Album this link adds photos into.
  final int albumId;

  /// Relative public path such as `/u/<token>`.
  final String path;

  /// Storage device serial; empty for internal storage.
  final String deviceSerial;

  /// Canonical folder path on [deviceSerial] where uploads land.
  final String relPath;

  /// When the link expires, or null when it never expires.
  final DateTime? expiresAt;

  /// Whether the Quark considers this link expired right now.
  final bool expired;

  /// When the link was created.
  final DateTime createdAt;

  /// When a guest last uploaded through this link, or null.
  final DateTime? lastAccessedAt;

  /// Maximum photo/video count allowed through this link.
  final int maxUploads;

  /// Maximum total bytes allowed through this link.
  final int maxBytes;

  /// Photos/videos uploaded through this link so far.
  final int uploadedCount;

  /// Total bytes uploaded through this link so far.
  final int uploadedBytes;

  /// Per-guest upload breakdown.
  final List<GuestUploadContributorRecord> contributors;

  /// Maps onto the package widget's immutable value type using [url] and [now].
  GuestUploadLinkItem toItem({required String url, DateTime? now}) =>
      GuestUploadLinkItem(
        id: id,
        url: url,
        folderPath: relPath,
        expiryText: formatShareLinkExpiry(
          expiresAt: expiresAt,
          expired: expired,
          now: now,
        ),
        isExpired:
            expired ||
            (expiresAt != null && !expiresAt!.isAfter(now ?? DateTime.now())),
        uploadedCount: uploadedCount,
        maxUploads: maxUploads,
        contributors: [for (final c in contributors) c.toItem()],
      );

  /// Parses a guest upload link JSON object.
  factory GuestUploadLink.fromJson(Map<String, dynamic> json) {
    DateTime? parseTime(Object? raw) {
      if (raw is! String || raw.isEmpty) return null;
      return DateTime.tryParse(raw)?.toLocal();
    }

    return GuestUploadLink(
      id: (json['id'] as num?)?.toInt() ?? 0,
      albumId: (json['albumId'] as num?)?.toInt() ?? 0,
      path: json['path'] as String? ?? '',
      deviceSerial: json['deviceSerial'] as String? ?? '',
      relPath: json['relPath'] as String? ?? '',
      expiresAt: parseTime(json['expiresAt']),
      expired: json['expired'] as bool? ?? false,
      createdAt: parseTime(json['createdAt']) ?? DateTime.now(),
      lastAccessedAt: parseTime(json['lastAccessedAt']),
      maxUploads: (json['maxUploads'] as num?)?.toInt() ?? 0,
      maxBytes: (json['maxBytes'] as num?)?.toInt() ?? 0,
      uploadedCount: (json['uploadedCount'] as num?)?.toInt() ?? 0,
      uploadedBytes: (json['uploadedBytes'] as num?)?.toInt() ?? 0,
      contributors: [
        for (final raw
            in (json['contributors'] as List? ?? const [])
                .whereType<Map<String, dynamic>>())
          GuestUploadContributorRecord.fromJson(raw),
      ],
    );
  }
}

/// Response wrapper from `GET /api/v1/albums/{id}/guest-upload-links` (#4183).
class GuestUploadLinksResult {
  /// Creates a listing result.
  const GuestUploadLinksResult({
    required this.albumId,
    required this.defaultFolder,
    required this.items,
  });

  /// Album identifier.
  final int albumId;

  /// Default folder suggested when creating a new guest upload link.
  final String defaultFolder;

  /// Existing guest upload links for the album, newest first.
  final List<GuestUploadLink> items;

  /// Parses a listing JSON object.
  factory GuestUploadLinksResult.fromJson(Map<String, dynamic> json) =>
      GuestUploadLinksResult(
        albumId: (json['albumId'] as num?)?.toInt() ?? 0,
        defaultFolder: json['defaultFolder'] as String? ?? '',
        items: [
          for (final raw
              in (json['items'] as List? ?? const [])
                  .whereType<Map<String, dynamic>>())
            GuestUploadLink.fromJson(raw),
        ],
      );
}
