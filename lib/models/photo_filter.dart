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
