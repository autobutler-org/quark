import 'package:quark/models/auto_add_rule.dart';
import 'package:quark/models/collection_rules.dart';

/// A photo album as the Quark returns it, including the system album (Favorites) that users cannot rename or delete,
/// and rule-based collections (#3570), whose [rules] choose their photos. One collection, To-Do (#978), is also the
/// Quark's: it cannot be renamed, moved, deleted or converted. An ordinary album can
/// also fill itself by an [autoAdd] rule (#3568), on top of the photos picked into it by hand.
class PhotoAlbum {
  final int id;
  final String name;
  final int? parentId;
  final String? smartType;

  /// A collection's rules, null for an ordinary album.
  final CollectionRules? rules;

  /// The rule this ordinary album fills itself by, null for none (#3568).
  final AutoAddRule? autoAdd;

  /// Whether [autoAdd] is kept but adds nothing.
  final bool autoAddPaused;
  final DateTime createdAt;
  final DateTime updatedAt;
  final int itemCount;

  /// The photo the album shows as its cover (#4194): the one the account
  /// chose while the album holds it, else the photo added last. Null for an
  /// album with no photo to show, and for a collection.
  final ({String deviceSerial, String relPath})? cover;

  /// Username of the household member who shared this album with the caller,
  /// or null for the caller's own albums (#1952).
  final String? ownerUsername;

  /// The caller's role on an album shared with them (`viewer` or
  /// `contributor`), or null for the caller's own albums (#1952).
  final String? shareRole;

  /// How many household accounts this owned album is shared with (#1952).
  final int sharedWithCount;

  final List<PhotoAlbum> children;

  const PhotoAlbum({
    required this.id,
    required this.name,
    this.parentId,
    this.smartType,
    this.rules,
    this.autoAdd,
    this.autoAddPaused = false,
    required this.createdAt,
    required this.updatedAt,
    required this.itemCount,
    this.cover,
    this.ownerUsername,
    this.shareRole,
    this.sharedWithCount = 0,
    this.children = const [],
  });

  bool get isFavorites => smartType == 'favorites';

  /// Whether this is the To-Do collection (#978): the photos that arrived on
  /// their own, by a phone backing up or a Google Photos import, waiting to
  /// be looked at. The account changes how long they stay and takes photos
  /// out, but cannot rename, move, delete or convert it.
  bool get isToDo => smartType == 'todo';

  /// Whether rules choose this album's photos (#3570). A collection is the
  /// account's to rename, edit and delete, but takes no photo by hand.
  bool get isCollection => rules != null;

  /// Whether the Quark keeps this album and refuses every edit, as for
  /// Favorites. A collection started from a preset has a smart type but is
  /// not one.
  bool get isSystemAlbum => smartType != null && !isCollection;

  /// Whether the Quark picks this album's photos, so none can be added by
  /// hand: a system album or a collection.
  bool get fillsItself => isSystemAlbum || isCollection;

  /// Whether another household member shared this album with the caller (#1952).
  bool get isSharedWithMe => shareRole != null;

  /// Whether the caller owns this album and has shared it with someone (#1952).
  bool get isSharedByMe => !isSharedWithMe && sharedWithCount > 0;

  /// Whether the caller has contributor permission on a shared album (#1952).
  bool get isContributor => shareRole == 'contributor';

  /// Whether the caller may add or remove photos in this album (#1952).
  bool get canAddPhotos => !fillsItself && (!isSharedWithMe || isContributor);

  /// Whether the caller owns this album and can share it (#1952).
  bool get isShareable => !isSharedWithMe && !fillsItself;

  /// Whether the account chooses this album's cover and its order (#4194):
  /// an owned ordinary album, not Favorites, the inbox, a collection, or a
  /// shared-with-me album.
  bool get isArrangeable => !fillsItself && !isSharedWithMe;

  factory PhotoAlbum.fromJson(Map<String, dynamic> json) {
    return PhotoAlbum(
      id: json['id'] as int,
      name: json['name'] as String,
      parentId: json['parentId'] as int?,
      smartType: json['smartType'] as String?,
      rules: json['rules'] is Map<String, dynamic>
          ? CollectionRules.fromJson(json['rules'] as Map<String, dynamic>)
          : null,
      autoAdd: json['autoAdd'] is Map<String, dynamic>
          ? AutoAddRule.fromJson(json['autoAdd'] as Map<String, dynamic>)
          : null,
      autoAddPaused: json['autoAddPaused'] == true,
      createdAt: DateTime.parse(json['createdAt'] as String),
      updatedAt: DateTime.parse(json['updatedAt'] as String),
      itemCount: json['itemCount'] as int? ?? 0,
      cover: switch (json['cover']) {
        {'deviceSerial': final String serial, 'relPath': final String path} => (
          deviceSerial: serial,
          relPath: path,
        ),
        _ => null,
      },
      ownerUsername: json['ownerUsername'] as String?,
      shareRole: json['shareRole'] as String?,
      sharedWithCount: json['sharedWithCount'] as int? ?? 0,
      children:
          (json['children'] as List<dynamic>?)
              ?.map((c) => PhotoAlbum.fromJson(c as Map<String, dynamic>))
              .toList() ??
          [],
    );
  }

  /// The album and its [children] as [PhotoAlbum.fromJson] reads them, for
  /// the album tree a cold launch shows (#1781).
  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    if (parentId != null) 'parentId': parentId,
    if (smartType != null) 'smartType': smartType,
    if (rules case final rules?) 'rules': rules.toJson(),
    if (autoAdd case final autoAdd?) 'autoAdd': autoAdd.toJson(),
    if (autoAddPaused) 'autoAddPaused': true,
    'createdAt': createdAt.toIso8601String(),
    'updatedAt': updatedAt.toIso8601String(),
    'itemCount': itemCount,
    if (cover case final cover?)
      'cover': {'deviceSerial': cover.deviceSerial, 'relPath': cover.relPath},
    if (ownerUsername != null) 'ownerUsername': ownerUsername,
    if (shareRole != null) 'shareRole': shareRole,
    if (sharedWithCount > 0) 'sharedWithCount': sharedWithCount,
    if (children.isNotEmpty)
      'children': [for (final child in children) child.toJson()],
  };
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

  /// Whether the album's auto-add rule put the photo in it (#3568).
  final bool autoAdded;

  /// Whether the photo was added through a write-only guest upload link (#4183).
  final bool addedByGuest;

  /// Optional display name typed by the guest who uploaded this photo (#4183).
  final String? guestName;

  const PhotoAlbumItem({
    required this.id,
    required this.albumId,
    required this.deviceSerial,
    required this.relPath,
    required this.addedAt,
    this.takenAt,
    this.stackId,
    this.stackKind,
    this.autoAdded = false,
    this.addedByGuest = false,
    this.guestName,
  });

  factory PhotoAlbumItem.fromJson(Map<String, dynamic> json) {
    final rawGuest = json['guestName'] as String?;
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
      autoAdded: json['autoAdded'] == true,
      addedByGuest: json['addedByGuest'] == true,
      guestName: rawGuest != null && rawGuest.isNotEmpty ? rawGuest : null,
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
    if (autoAdded) 'autoAdded': true,
    if (addedByGuest) 'addedByGuest': true,
    if (guestName != null && guestName!.isNotEmpty) 'guestName': guestName,
  };
}
