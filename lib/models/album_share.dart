import 'package:quark_widgets/quark_widgets.dart';

/// One household member's share on a photo album as returned by
/// `/api/v1/albums/{id}/shares` (#1952).
class AlbumShare {
  const AlbumShare({
    required this.userId,
    required this.username,
    required this.role,
    required this.createdAt,
  });

  /// The recipient's account ID.
  final int userId;

  /// The recipient's username.
  final String username;

  /// The recipient's role on the album (`viewer` or `contributor`).
  final AlbumShareRole role;

  /// When the album was shared with this account.
  final DateTime createdAt;

  factory AlbumShare.fromJson(Map<String, dynamic> json) => AlbumShare(
    userId: json['userId'] as int,
    username: json['username'] as String,
    role: AlbumShareRole.fromApi(json['role'] as String?),
    createdAt: DateTime.parse(json['createdAt'] as String),
  );

  /// Maps this wire record onto the package widget's [AlbumShareEntry].
  AlbumShareEntry toEntry() =>
      AlbumShareEntry(userId: userId, username: username, role: role);
}

/// The complete share list for one photo album (#1952).
class AlbumShares {
  const AlbumShares({required this.albumId, required this.shares});

  /// The shared album's ID.
  final int albumId;

  /// Household accounts that currently have access to the album.
  final List<AlbumShare> shares;

  factory AlbumShares.fromJson(Map<String, dynamic> json) => AlbumShares(
    albumId: json['albumId'] as int,
    shares: [
      for (final item in (json['shares'] as List<dynamic>? ?? const []))
        AlbumShare.fromJson(item as Map<String, dynamic>),
    ],
  );
}
