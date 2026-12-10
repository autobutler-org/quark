import 'package:flutter/foundation.dart';

/// What narrows a photo listing (#3567): the account's favorites, its tags,
/// and a file name search. Everything ANDs: a photo is listed when it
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

  /// Whether nothing is filtered.
  bool get isEmpty => !favorites && tagIds.isEmpty && q.trim().isEmpty;

  /// The listing's query parameters: `favorite=true`, one `tag=<id>` per tag,
  /// and `q`. A filter not in use is left out. Ids travel in the URL, never
  /// tag names, so the request log records no name.
  Map<String, Object> get queryParameters => {
    if (favorites) 'favorite': 'true',
    if (tagIds.isNotEmpty) 'tag': [for (final id in tagIds) '$id'],
    if (q.trim().isNotEmpty) 'q': q.trim(),
  };

  /// This filter with each given field replaced.
  PhotoFilter copyWith({bool? favorites, List<int>? tagIds, String? q}) =>
      PhotoFilter(
        favorites: favorites ?? this.favorites,
        tagIds: tagIds ?? this.tagIds,
        q: q ?? this.q,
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

  /// This filter with neither favorites nor tags, keeping the search.
  PhotoFilter get withoutNarrowing => PhotoFilter(q: q);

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
          other.q == q;

  @override
  int get hashCode => Object.hash(favorites, Object.hashAll(tagIds), q);
}
