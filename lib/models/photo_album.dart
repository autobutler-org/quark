/// A photo album as the Quark returns it, including the system albums (Favorites and the inbox) that users cannot
/// rename or delete.
class PhotoAlbum {
  final int id;
  final String name;
  final int? parentId;
  final String? smartType;
  final DateTime createdAt;
  final DateTime updatedAt;
  final int itemCount;
  final List<PhotoAlbum> children;

  const PhotoAlbum({
    required this.id,
    required this.name,
    this.parentId,
    this.smartType,
    required this.createdAt,
    required this.updatedAt,
    required this.itemCount,
    this.children = const [],
  });

  bool get isFavorites => smartType == 'favorites';
  bool get isSystemAlbum => smartType != null;

  factory PhotoAlbum.fromJson(Map<String, dynamic> json) {
    return PhotoAlbum(
      id: json['id'] as int,
      name: json['name'] as String,
      parentId: json['parentId'] as int?,
      smartType: json['smartType'] as String?,
      createdAt: DateTime.parse(json['createdAt'] as String),
      updatedAt: DateTime.parse(json['updatedAt'] as String),
      itemCount: json['itemCount'] as int? ?? 0,
      children:
          (json['children'] as List<dynamic>?)
              ?.map((c) => PhotoAlbum.fromJson(c as Map<String, dynamic>))
              .toList() ??
          [],
    );
  }
}

class PhotoAlbumItem {
  final int id;
  final int albumId;
  final String deviceSerial;
  final String relPath;
  final DateTime addedAt;

  /// When the photo was taken, from its EXIF data. Sent only under the
  /// date-taken sort, and only once the Quark has read it (#2592).
  final DateTime? takenAt;

  /// The RAW+JPEG pair or burst among the album's photos this one belongs
  /// to, null for none (#4184), and its kind, `raw` or `burst`.
  final String? stackId;
  final String? stackKind;

  const PhotoAlbumItem({
    required this.id,
    required this.albumId,
    required this.deviceSerial,
    required this.relPath,
    required this.addedAt,
    this.takenAt,
    this.stackId,
    this.stackKind,
  });

  factory PhotoAlbumItem.fromJson(Map<String, dynamic> json) {
    return PhotoAlbumItem(
      id: json['id'] as int,
      albumId: json['albumId'] as int,
      deviceSerial: json['deviceSerial'] as String,
      relPath: json['relPath'] as String,
      addedAt: DateTime.parse(json['addedAt'] as String),
      takenAt: json['takenAt'] == null
          ? null
          : DateTime.parse(json['takenAt'] as String),
      stackId: json['stackId'] as String?,
      stackKind: json['stackKind'] as String?,
    );
  }

  /// The item as [PhotoAlbumItem.fromJson] reads it, for a kept album's
  /// copy of its listing (#4222).
  Map<String, dynamic> toJson() => {
    'id': id,
    'albumId': albumId,
    'deviceSerial': deviceSerial,
    'relPath': relPath,
    'addedAt': addedAt.toIso8601String(),
    if (takenAt != null) 'takenAt': takenAt!.toIso8601String(),
    if (stackId != null) 'stackId': stackId,
    if (stackKind != null) 'stackKind': stackKind,
  };
}
