import 'package:flutter/foundation.dart';

/// One album as the widgets need it: a name, a count, and its children.
///
/// The package's own view of an album, so no widget has to import the app's
/// model. Controllers map their album type into this at the edge, and map back
/// by [id] when a callback comes out.
@immutable
class AlbumItem {
  /// Creates an album node.
  const AlbumItem({
    required this.id,
    required this.name,
    this.parentId,
    this.itemCount = 0,
    this.isSystem = false,
    this.isFavorites = false,
    this.isCollection = false,
    this.isInbox = false,
    this.sharedBy,
    this.isSharedByMe = false,
    this.canAddPhotos = true,
    this.coverId,
    this.children = const [],
  });

  /// The album's stable identifier, and what callbacks are matched on.
  final int id;

  /// The album's display name.
  final String name;

  /// The parent album's [id], or null for a top-level album.
  final int? parentId;

  /// How many photos the album holds. Zero hides the count badge.
  final int itemCount;

  /// Whether the Quark maintains this album rather than the user, which is
  /// what suppresses rename and delete.
  final bool isSystem;

  /// Whether this is the favorites album, which gets its own glyph.
  final bool isFavorites;

  /// Whether this is a rule-based collection, whose rules choose its photos:
  /// it gets its own glyph, keeps its menu, and takes no photos by hand.
  final bool isCollection;

  /// Whether this is the To-Do collection, the photos that arrived on their
  /// own and are waiting to be looked at: it leads the list beside the
  /// system albums with an inbox glyph, and keeps a menu of its own.
  final bool isInbox;

  /// The username of the person who shared this album with the caller, or null
  /// for the caller's own albums (#1952).
  final String? sharedBy;

  /// Whether the caller owns this album and has shared it with at least one
  /// household member (#1952).
  final bool isSharedByMe;

  /// Whether the caller may add or remove photos in this album. False for
  /// view-only shared albums, system albums, and collections.
  final bool canAddPhotos;

  /// Whether another household member shared this album with the caller.
  bool get isSharedWithMe => sharedBy != null;

  /// The photo the album shows as its cover, as the caller identifies it,
  /// or null for none: the widget draws the album's glyph instead. A widget
  /// given a cover builder asks it for the picture; this is what tells it
  /// whether to ask, and what changes when the cover does.
  final String? coverId;

  /// Sub-albums, rendered under this one when it is expanded.
  final List<AlbumItem> children;

  /// How many photos this album holds, as a phrase: "1 photo", "4 photos".
  ///
  /// One place, because the count is rendered in more than one sheet and a
  /// plural that only agrees above one is the kind of detail that makes an
  /// app feel unfinished (#2061).
  String get photoCountLabel =>
      '$itemCount ${itemCount == 1 ? 'photo' : 'photos'}';

  /// Every album in [roots] and their descendants, parents before children,
  /// each paired with how deep it sits (zero for a root).
  ///
  /// For a widget that lists a whole tree flat with an indent, such as a
  /// picker sheet.
  static Iterable<(AlbumItem, int)> depthFirst(
    List<AlbumItem> roots, [
    int depth = 0,
  ]) sync* {
    for (final album in roots) {
      yield (album, depth);
      yield* depthFirst(album.children, depth + 1);
    }
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is AlbumItem &&
          other.id == id &&
          other.name == name &&
          other.parentId == parentId &&
          other.itemCount == itemCount &&
          other.isSystem == isSystem &&
          other.isFavorites == isFavorites &&
          other.isCollection == isCollection &&
          other.isInbox == isInbox &&
          other.sharedBy == sharedBy &&
          other.isSharedByMe == isSharedByMe &&
          other.canAddPhotos == canAddPhotos &&
          other.coverId == coverId &&
          listEquals(other.children, children);

  @override
  int get hashCode => Object.hash(
    id,
    name,
    parentId,
    itemCount,
    isSystem,
    isFavorites,
    isCollection,
    isInbox,
    sharedBy,
    isSharedByMe,
    canAddPhotos,
    coverId,
    Object.hashAll(children),
  );
}
