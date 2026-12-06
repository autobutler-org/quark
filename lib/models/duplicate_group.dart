/// One group from `GET /api/v0/photos/duplicates` (#1666): photos that are the
/// same file ([isExact]) or only look alike.
class DuplicateGroup {
  const DuplicateGroup({
    required this.isExact,
    required this.photos,
    this.maxDistance,
  });

  /// Whether every copy shares one content hash.
  final bool isExact;

  /// The copies, sorted by device, then path.
  final List<DuplicateCopy> photos;

  /// The largest Hamming distance between any two copies' perceptual hashes,
  /// out of 64 bits: 0 for identical copies, higher the less alike. Null when
  /// the Quark did not send it.
  final int? maxDistance;

  factory DuplicateGroup.fromJson(Map<String, dynamic> json) => DuplicateGroup(
    isExact: json['kind'] == 'exact',
    maxDistance: (json['maxDistance'] as num?)?.toInt(),
    photos: [
      for (final p in (json['photos'] as List<dynamic>? ?? const []))
        DuplicateCopy.fromJson(p as Map<String, dynamic>),
    ],
  );
}

/// One copy in a [DuplicateGroup], with what the signed-in account has done
/// with it, so deleting it can say what moves to the copy kept (#4185).
class DuplicateCopy {
  const DuplicateCopy({
    required this.deviceSerial,
    required this.relPath,
    this.favorite = false,
    this.albumIds = const [],
  });

  /// The drive the copy is on, empty for the internal one.
  final String deviceSerial;

  /// The copy's path in the drive's files.
  final String relPath;

  /// Whether the account has favorited this copy.
  final bool favorite;

  /// The account's albums that hold this copy, Favorites left out.
  final List<int> albumIds;

  factory DuplicateCopy.fromJson(Map<String, dynamic> json) => DuplicateCopy(
    deviceSerial: json['deviceSerial'] as String? ?? '',
    relPath: json['relPath'] as String? ?? '',
    favorite: json['favorite'] as bool? ?? false,
    albumIds: [
      for (final id in (json['albumIds'] as List<dynamic>? ?? const []))
        (id as num).toInt(),
    ],
  );
}
