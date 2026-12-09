import 'package:flutter/foundation.dart';

/// One tag a person typed on photos: its name, how many photos carry it, and
/// whose it is.
///
/// Every account has its own tags. A tag with a null [ownerName] is the
/// viewer's own, which they may rename, remove, and apply. A tag with an
/// [ownerName] belongs to another account that can read the same photo, and
/// is shown read-only with that name.
@immutable
class PhotoTagItem {
  /// Creates a tag.
  const PhotoTagItem({
    required this.id,
    required this.name,
    this.count = 0,
    this.ownerName,
  });

  /// The tag's stable identifier, and what keys and callbacks carry.
  final String id;

  /// The name as its owner typed it.
  final String name;

  /// How many photos carry the tag. Shown by `PhotoTagList`.
  final int count;

  /// The username of the account that owns the tag, or null when the viewer
  /// owns it.
  final String? ownerName;

  /// Whether the viewer owns the tag, and so may change it.
  bool get isOwn => ownerName == null;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PhotoTagItem &&
          other.id == id &&
          other.name == name &&
          other.count == count &&
          other.ownerName == ownerName;

  @override
  int get hashCode => Object.hash(id, name, count, ownerName);
}
