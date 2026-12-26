import 'package:flutter/foundation.dart';

import 'book_locator.dart';

/// One place a word or phrase occurs inside a book, as `QuarkBookSearchResults`
/// displays it (#4876).
///
/// [locator] points to the start of the match in the book's reading order, with
/// [BookLocator.offset] and [length] counted in Unicode code points (matching
/// `GET /api/v1/books/search`). [snippet] holds surrounding text on one line,
/// with [matchStart] and [matchEnd] marking the match inside it in code points.
@immutable
class BookSearchHit {
  /// Creates a search hit at [locator] with its [chapter] title and [snippet].
  const BookSearchHit({
    required this.locator,
    required this.length,
    required this.chapter,
    required this.snippet,
    required this.matchStart,
    required this.matchEnd,
  }) : assert(length >= 0, 'length cannot be negative'),
       assert(matchStart >= 0, 'matchStart cannot be negative'),
       assert(matchEnd >= matchStart, 'matchEnd cannot precede matchStart');

  /// Where the match starts: spine chapter, block index, and code-point offset
  /// within that block's text.
  final BookLocator locator;

  /// The match's length in Unicode code points within its block's text.
  final int length;

  /// The title of the chapter the hit falls under, or empty when unnamed.
  final String chapter;

  /// One-line text around the match.
  final String snippet;

  /// Inclusive start of the match inside [snippet], in Unicode code points.
  final int matchStart;

  /// Exclusive end of the match inside [snippet], in Unicode code points.
  final int matchEnd;

  /// Converts a Unicode code-point index [runeIndex] into a UTF-16 code-unit
  /// offset within [text], clamped to `[0, text.length]`.
  static int utf16OffsetForRune(String text, int runeIndex) {
    if (runeIndex <= 0 || text.isEmpty) return 0;
    var runes = 0;
    var utf16 = 0;
    final len = text.length;
    while (utf16 < len && runes < runeIndex) {
      final codeUnit = text.codeUnitAt(utf16);
      // A high surrogate followed by a low surrogate forms one code point.
      if (codeUnit >= 0xD800 &&
          codeUnit <= 0xDBFF &&
          utf16 + 1 < len &&
          text.codeUnitAt(utf16 + 1) >= 0xDC00 &&
          text.codeUnitAt(utf16 + 1) <= 0xDFFF) {
        utf16 += 2;
      } else {
        utf16 += 1;
      }
      runes++;
    }
    return utf16;
  }

  /// Returns a copy with [chapter] replaced when provided.
  BookSearchHit copyWith({String? chapter}) => BookSearchHit(
    locator: locator,
    length: length,
    chapter: chapter ?? this.chapter,
    snippet: snippet,
    matchStart: matchStart,
    matchEnd: matchEnd,
  );

  @override
  bool operator ==(Object other) =>
      other is BookSearchHit &&
      other.locator == locator &&
      other.length == length &&
      other.chapter == chapter &&
      other.snippet == snippet &&
      other.matchStart == matchStart &&
      other.matchEnd == matchEnd;

  @override
  int get hashCode =>
      Object.hash(locator, length, chapter, snippet, matchStart, matchEnd);

  @override
  String toString() =>
      'BookSearchHit($locator, length: $length, chapter: $chapter)';
}
