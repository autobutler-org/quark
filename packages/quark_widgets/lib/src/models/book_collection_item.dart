import 'package:flutter/foundation.dart';

/// One of a reader's book collections — a shelf they made, such as "Book
/// club" — as `QuarkBookCollectionCard` and `QuarkBookCollectionSheet` show
/// it.
///
/// [id] is the caller's stable name for the collection, unique in the list;
/// the widgets key each collection with it.
@immutable
class BookCollectionItem {
  /// Describes the collection called [name].
  const BookCollectionItem({
    required this.id,
    required this.name,
    this.bookCount = 0,
    this.hasCover = false,
  });

  /// The caller's stable identity for the collection, used in keys.
  final String id;

  /// What the reader called the collection.
  final String name;

  /// How many books are in it.
  final int bookCount;

  /// Whether one of its books has a cover to ask the cover builder for.
  /// False draws the placeholder without asking.
  final bool hasCover;

  /// The count in words: "No books", "1 book", "12 books".
  String get countLabel => switch (bookCount) {
    0 => 'No books',
    1 => '1 book',
    _ => '$bookCount books',
  };

  @override
  bool operator ==(Object other) =>
      other is BookCollectionItem &&
      other.id == id &&
      other.name == name &&
      other.bookCount == bookCount &&
      other.hasCover == hasCover;

  @override
  int get hashCode => Object.hash(id, name, bookCount, hasCover);
}
