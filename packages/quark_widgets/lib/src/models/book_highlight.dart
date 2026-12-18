import 'package:flutter/foundation.dart';

import 'book_highlight_color.dart';
import 'book_locator_range.dart';

/// A saved passage highlight (with an optional note) drawn by `QuarkBookView`
/// (#4870).
///
/// Pure data: the controller maps stored annotations (after any re-anchoring)
/// into [BookHighlight] entries handed to `QuarkBookView.highlights`.
@immutable
class BookHighlight {
  /// Creates a highlight spanning [range] in [color].
  const BookHighlight({
    required this.id,
    required this.range,
    required this.color,
    this.note = '',
    this.text = '',
  });

  /// Stable identifier for this highlight (the annotation's UUID).
  final String id;

  /// The half-open span of text this highlight covers in reading order.
  final BookLocatorRange range;

  /// One of the four reader highlight colors.
  final BookHighlightColor color;

  /// Optional note written on the passage; non-empty shows a margin marker.
  final String note;

  /// Plain text of the highlighted passage, used when copying from the edit
  /// menu.
  final String text;

  /// Whether this highlight carries a non-blank note.
  bool get hasNote => note.trim().isNotEmpty;

  @override
  bool operator ==(Object other) =>
      other is BookHighlight &&
      other.id == id &&
      other.range == range &&
      other.color == color &&
      other.note == note &&
      other.text == text;

  @override
  int get hashCode => Object.hash(id, range, color, note, text);

  @override
  String toString() =>
      'BookHighlight($id, $range, ${color.name}${hasNote ? ', note' : ''})';
}
