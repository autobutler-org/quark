/// A photo a tag goes on or comes off: its drive's serial, empty for the
/// internal one, and its path on that drive.
typedef PhotoTagTarget = ({String serial, String relPath});

/// One of the signed-in account's photo tags, as `GET /api/v0/photos/tags`
/// lists it (#3567). Every account has its own tags; a person types them,
/// and nothing is inferred from a photo.
class PhotoTag {
  const PhotoTag({required this.id, required this.name, this.count = 0});

  final int id;

  /// The name as the account typed it.
  final String name;

  /// How many photos the account can read carry the tag. The Quark sends no
  /// count after a create, a rename or an apply, so those read as 0 until the
  /// tags are listed again.
  final int count;

  factory PhotoTag.fromJson(Map<String, dynamic> json) => PhotoTag(
    id: (json['id'] as num?)?.toInt() ?? 0,
    name: json['name'] as String? ?? '',
    count: (json['count'] as num?)?.toInt() ?? 0,
  );
}

/// One tag on one photo, from any account that can read the photo, as
/// `GET /api/v0/photos/tags/photo` lists it. Another account's tag is shown
/// read-only with its [owner]; only a tag that is [mine] can be changed.
class PhotoTagOnPhoto {
  const PhotoTagOnPhoto({
    required this.id,
    required this.name,
    required this.owner,
    required this.mine,
  });

  final int id;
  final String name;

  /// The username of the account that owns the tag.
  final String owner;

  /// Whether the signed-in account owns the tag.
  final bool mine;

  factory PhotoTagOnPhoto.fromJson(Map<String, dynamic> json) =>
      PhotoTagOnPhoto(
        id: (json['id'] as num?)?.toInt() ?? 0,
        name: json['name'] as String? ?? '',
        owner: json['owner'] as String? ?? '',
        mine: json['mine'] as bool? ?? false,
      );
}

/// What `POST /api/v0/photos/tags/apply` did.
class PhotoTagsApplied {
  const PhotoTagsApplied({
    this.tagged = 0,
    this.skipped = 0,
    this.tags = const [],
  });

  /// How many photos were changed.
  final int tagged;

  /// How many photos were left alone because the account cannot read them.
  final int skipped;

  /// The tags the apply added by name, new ones included, with their ids.
  final List<PhotoTag> tags;

  factory PhotoTagsApplied.fromJson(Map<String, dynamic> json) =>
      PhotoTagsApplied(
        tagged: (json['tagged'] as num?)?.toInt() ?? 0,
        skipped: (json['skipped'] as num?)?.toInt() ?? 0,
        tags: (json['tags'] as List? ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(PhotoTag.fromJson)
            .toList(growable: false),
      );
}
