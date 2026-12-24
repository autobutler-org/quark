import 'package:flutter/foundation.dart';

/// Preset photo count limits for an album guest upload link (#4183).
///
/// The default is [twoHundred]: generous enough for a birthday party or family
/// gathering while keeping a single public link safely bounded.
enum GuestUploadLimit {
  /// Accepts up to 50 photos or videos.
  fifty(count: 50, label: '50 photos'),

  /// Accepts up to 200 photos or videos (the default).
  twoHundred(count: 200, label: '200 photos'),

  /// Accepts up to 500 photos or videos.
  fiveHundred(count: 500, label: '500 photos');

  const GuestUploadLimit({required this.count, required this.label});

  /// Maximum number of photos/videos sent as `maxUploads`.
  final int count;

  /// Plain-language label shown on choice chips.
  final String label;
}

/// One guest's upload summary for an album guest upload link (#4183).
@immutable
class GuestUploadContributor {
  /// Creates a contributor summary.
  const GuestUploadContributor({
    required this.photoCount,
    this.name = '',
    this.totalBytes = 0,
  });

  /// Optional display name typed by the guest; empty means unnamed.
  final String name;

  /// Number of photos and videos added by this guest.
  final int photoCount;

  /// Total bytes added by this guest.
  final int totalBytes;

  /// Plain display name shown to the album owner (`A guest` when unnamed).
  String get displayName => name.trim().isEmpty ? 'A guest' : name.trim();

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is GuestUploadContributor &&
          other.name == name &&
          other.photoCount == photoCount &&
          other.totalBytes == totalBytes;

  @override
  int get hashCode => Object.hash(name, photoCount, totalBytes);
}

/// Immutable view model for one album guest upload link rendered by
/// `GuestUploadSheet` (#4183).
@immutable
class GuestUploadLinkItem {
  /// Creates a guest upload link item.
  const GuestUploadLinkItem({
    required this.id,
    required this.url,
    required this.folderPath,
    required this.expiryText,
    required this.isExpired,
    required this.uploadedCount,
    required this.maxUploads,
    this.contributors = const [],
  });

  /// Database identifier used for extend and remove callbacks and widget keys.
  final int id;

  /// Full upload URL ready to copy and send to guests.
  final String url;

  /// Album folder where uploaded photos land on disk.
  final String folderPath;

  /// Plain-language expiry text such as `'Expires in 6 days'` or `'Expired'`.
  final String expiryText;

  /// Whether this link has passed its expiration time.
  final bool isExpired;

  /// Total photos and videos uploaded through this link so far.
  final int uploadedCount;

  /// Maximum number of photos and videos allowed through this link.
  final int maxUploads;

  /// Breakdown of who added how many photos through this link.
  final List<GuestUploadContributor> contributors;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is GuestUploadLinkItem &&
          other.id == id &&
          other.url == url &&
          other.folderPath == folderPath &&
          other.expiryText == expiryText &&
          other.isExpired == isExpired &&
          other.uploadedCount == uploadedCount &&
          other.maxUploads == maxUploads &&
          listEquals(other.contributors, contributors);

  @override
  int get hashCode => Object.hash(
    id,
    url,
    folderPath,
    expiryText,
    isExpired,
    uploadedCount,
    maxUploads,
    Object.hashAll(contributors),
  );
}
