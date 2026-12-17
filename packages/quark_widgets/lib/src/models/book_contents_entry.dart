import 'package:flutter/foundation.dart';

/// One entry in a book's table of contents: its title, the chapter it points
/// at, and the entries nested under it.
///
/// `QuarkBookContents` draws a list of them, and [currentIn] says which one
/// the reader is in.
@immutable
class BookContentsEntry {
  /// Creates an entry pointing at [chapter], at [anchor] inside it.
  const BookContentsEntry({
    required this.title,
    required this.chapter,
    this.anchor = '',
    this.children = const [],
  });

  /// The entry's title as the book gives it.
  final String title;

  /// The index, in the book's reading order, of the chapter the entry points
  /// at; -1 for a heading that points nowhere.
  final int chapter;

  /// The element id inside the chapter the entry points at; empty for the
  /// chapter's start.
  final String anchor;

  /// The entries nested under this one.
  final List<BookContentsEntry> children;

  /// Every entry in [entries] and under them, in reading order, each with
  /// how deep it is nested: 0 for a top-level entry.
  static List<({BookContentsEntry entry, int depth})> flatten(
    List<BookContentsEntry> entries, [
    int depth = 0,
  ]) => [
    for (final entry in entries) ...[
      (entry: entry, depth: depth),
      ...flatten(entry.children, depth + 1),
    ],
  ];

  /// The index in [flat] of the entry a reader in [chapter] is in: the one
  /// pointing at the latest chapter not after [chapter]. When several point
  /// at it the most deeply nested wins, so a chapter beats the part it opens,
  /// and then the first. Null when every entry comes later.
  static int? currentIn(
    List<({BookContentsEntry entry, int depth})> flat,
    int chapter,
  ) {
    int? current;
    for (final (index, item) in flat.indexed) {
      final at = item.entry.chapter;
      if (at < 0 || at > chapter) continue;
      if (current == null) {
        current = index;
        continue;
      }
      final best = flat[current];
      if (at > best.entry.chapter ||
          (at == best.entry.chapter && item.depth > best.depth)) {
        current = index;
      }
    }
    return current;
  }

  @override
  bool operator ==(Object other) =>
      other is BookContentsEntry &&
      other.title == title &&
      other.chapter == chapter &&
      other.anchor == anchor &&
      listEquals(other.children, children);

  @override
  int get hashCode =>
      Object.hash(title, chapter, anchor, Object.hashAll(children));

  @override
  String toString() => 'BookContentsEntry($title, $chapter, $anchor)';
}
