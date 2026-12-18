import 'package:flutter/foundation.dart';

import 'book_locator_range.dart';

/// Text a reader has selected in a `QuarkBookView`: where it begins and ends
/// as a [BookLocatorRange], and the plain [text] it covers.
@immutable
class BookSelection {
  /// Creates a book selection covering [range] with plain text [text].
  const BookSelection({required this.range, required this.text});

  /// Where the selection begins and ends in the book's block stream.
  final BookLocatorRange range;

  /// The selected plain text, with paragraphs separated by blank lines.
  final String text;

  @override
  bool operator ==(Object other) =>
      other is BookSelection && other.range == range && other.text == text;

  @override
  int get hashCode => Object.hash(range, text);

  @override
  String toString() => 'BookSelection($range, "${text.length} chars")';
}
