import 'package:flutter/foundation.dart';

/// What a household member may do with a shared photo album (#1952).
enum AlbumShareRole {
  /// View and download every photo in the album, without changing it.
  viewer(
    apiValue: 'viewer',
    label: 'Can view',
    description: 'Can look at and download photos in this album.',
  ),

  /// View and download photos, and add or remove photos in the album.
  contributor(
    apiValue: 'contributor',
    label: 'Can add photos',
    description: 'Can also add and remove photos in this album.',
  );

  /// Creates a role with its wire spelling and plain-English copy.
  const AlbumShareRole({
    required this.apiValue,
    required this.label,
    required this.description,
  });

  /// The spelling the Quark API accepts and returns.
  final String apiValue;

  /// Plain-English label shown in the share dialog.
  final String label;

  /// One-sentence explanation shown beside the choice.
  final String description;

  /// Parses [raw] from the Quark API, defaulting to [viewer] for unknown
  /// spellings.
  static AlbumShareRole fromApi(String? raw) =>
      raw == contributor.apiValue ? contributor : viewer;
}

/// One household account an album can be shared with.
@immutable
class AlbumSharePerson {
  /// Creates a household account option.
  const AlbumSharePerson({required this.id, required this.username});

  /// The account's stable ID.
  final int id;

  /// The account's username.
  final String username;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is AlbumSharePerson && other.id == id && other.username == username;

  @override
  int get hashCode => Object.hash(id, username);
}

/// One household member an album is currently shared with.
@immutable
class AlbumShareEntry {
  /// Creates a current share entry.
  const AlbumShareEntry({
    required this.userId,
    required this.username,
    required this.role,
  });

  /// The recipient's account ID.
  final int userId;

  /// The recipient's username.
  final String username;

  /// What this person can do in the album.
  final AlbumShareRole role;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is AlbumShareEntry &&
          other.userId == userId &&
          other.username == username &&
          other.role == role;

  @override
  int get hashCode => Object.hash(userId, username, role);
}
