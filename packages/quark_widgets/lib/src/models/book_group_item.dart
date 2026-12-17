import 'package:flutter/foundation.dart';

/// One author or one series in a library, as `QuarkBookAuthorRow` and
/// `QuarkBookSeriesCard` show it: a name, how many books it has, and whether
/// one of them has a cover to show.
///
/// [id] is the caller's stable name for the group, unique in its list; the
/// widgets key each group with it.
@immutable
class BookGroupItem {
  /// Describes the author or series called [name].
  const BookGroupItem({
    required this.id,
    required this.name,
    this.bookCount = 0,
    this.hasCover = false,
  });

  /// The caller's stable identity for the group, used in keys.
  final String id;

  /// The author's or the series' name, as the reader sees it.
  final String name;

  /// How many books it has.
  final int bookCount;

  /// Whether one of its books has a cover to ask the cover builder for.
  /// False draws the placeholder without asking.
  final bool hasCover;

  /// The count in words: "1 book", "12 books".
  String get countLabel => bookCount == 1 ? '1 book' : '$bookCount books';

  @override
  bool operator ==(Object other) =>
      other is BookGroupItem &&
      other.id == id &&
      other.name == name &&
      other.bookCount == bookCount &&
      other.hasCover == hasCover;

  @override
  int get hashCode => Object.hash(id, name, bookCount, hasCover);
}
