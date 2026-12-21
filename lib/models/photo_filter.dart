import 'package:flutter/foundation.dart';
import 'package:quark_widgets/quark_widgets.dart' show PhotoMediaType;

/// What narrows a photo listing (#3567): the account's favorites, its tags,
/// a file name search, one kind of media (#4178), the media type view the
/// sidebar opened, and the household's shared library (#4181), the Shared
/// library view. Everything ANDs: a photo is listed when it
/// passes every filter set here.
///
/// #3496's metadata filters (date range, camera, place) join as more fields
/// and more entries in [queryParameters].
@immutable
class PhotoFilter {
  const PhotoFilter({
    this.favorites = false,
    this.tagIds = const [],
    this.q = '',
    this.kind,
    this.shared = false,
  });

  /// No filter: every photo the account can read.
  static const none = PhotoFilter();

  /// Keeps only the account's favorites.
  final bool favorites;

  /// Keeps only photos that carry every one of these tags, in the order they
  /// were chosen.
  final List<int> tagIds;

  /// Keeps only photos whose file name contains this, ignoring case. Empty
  /// matches every name.
  final String q;

  /// Keeps only this kind of media, or every kind for null.
  final PhotoMediaType? kind;

  /// Keeps only photos in the household's shared library.
  final bool shared;

  /// Whether nothing is filtered.
  bool get isEmpty =>
      !favorites &&
      tagIds.isEmpty &&
      q.trim().isEmpty &&
      kind == null &&
      !shared;

  /// The listing's query parameters: `favorite=true`, one `tag=<id>` per tag,
  /// `q`, `kind`, and `under=shared`. A filter not in use is left out. Ids travel in the URL, never
  /// tag names, so the request log records no name.
  Map<String, Object> get queryParameters => {
    if (favorites) 'favorite': 'true',
    if (tagIds.isNotEmpty) 'tag': [for (final id in tagIds) '$id'],
    if (q.trim().isNotEmpty) 'q': q.trim(),
    if (kind case final kind?) 'kind': kind.id,
    if (shared) 'under': 'shared',
  };

  /// This filter with each given field replaced. [withKind] replaces the
  /// kind, which can be cleared.
  PhotoFilter copyWith({
    bool? favorites,
    List<int>? tagIds,
    String? q,
    bool? shared,
  }) => PhotoFilter(
    favorites: favorites ?? this.favorites,
    tagIds: tagIds ?? this.tagIds,
    q: q ?? this.q,
    kind: kind,
    shared: shared ?? this.shared,
  );

  /// This filter keeping only [kind] of media, or every kind for null.
  PhotoFilter withKind(PhotoMediaType? kind) => PhotoFilter(
    favorites: favorites,
    tagIds: tagIds,
    q: q,
    kind: kind,
    shared: shared,
  );

  /// This filter also keeping photos tagged [id]. Unchanged when it already
  /// does.
  PhotoFilter withTag(int id) =>
      tagIds.contains(id) ? this : copyWith(tagIds: [...tagIds, id]);

  /// This filter no longer asking for the tag [id].
  PhotoFilter withoutTag(int id) => copyWith(
    tagIds: [
      for (final tag in tagIds)
        if (tag != id) tag,
    ],
  );

  /// The id `PhotoFilterBar` carries for the favorites filter.
  static const favoritesItemId = 'favorites';

  /// The id `PhotoFilterBar` carries for the filter by tag [id].
  static String tagItemId(int id) => 'tag:$id';

  /// This filter without the one `PhotoFilterBar` names [itemId]: the
  /// favorites filter, or one tag. Unchanged for an id it does not know.
  PhotoFilter withoutItem(String itemId) {
    if (itemId == favoritesItemId) return copyWith(favorites: false);
    final tag = itemId.startsWith('tag:')
        ? int.tryParse(itemId.substring(4))
        : null;
    return tag == null ? this : withoutTag(tag);
  }

  /// This filter with neither favorites nor tags, keeping the search and the
  /// media type or Shared library view, which the sidebar shows and leaves.
  PhotoFilter get withoutNarrowing =>
      PhotoFilter(q: q, kind: kind, shared: shared);

  /// This filter asking only for the tags among [ids], for when a tag it
  /// asked for has been removed. Unchanged when every one is still there.
  PhotoFilter keepingTags(Iterable<int> ids) {
    final kept = ids.toSet();
    return tagIds.every(kept.contains)
        ? this
        : copyWith(
            tagIds: [
              for (final id in tagIds)
                if (kept.contains(id)) id,
            ],
          );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PhotoFilter &&
          other.favorites == favorites &&
          listEquals(other.tagIds, tagIds) &&
          other.q == q &&
          other.kind == kind &&
          other.shared == shared;

  @override
  int get hashCode =>
      Object.hash(favorites, Object.hashAll(tagIds), q, kind, shared);
}
