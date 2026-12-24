import 'package:flutter/foundation.dart';

import 'book_locator_range.dart';

/// Live spoken highlight ranges painted behind text in `QuarkBookView` while
/// Read Aloud is active (#4912).
///
/// [sentenceRange] marks the sentence currently being spoken with a soft tint.
/// [wordRange], when non-null, paints a crisper tint over the single word being
/// spoken; on devices or voices that do not emit word-boundary events,
/// [wordRange] stays null and the reader sees steady sentence-by-sentence
/// highlighting.
@immutable
class BookReadAloudHighlight {
  /// Creates a read-aloud highlight for [sentenceRange] and optional
  /// [wordRange].
  const BookReadAloudHighlight({this.sentenceRange, this.wordRange});

  /// The full sentence currently being spoken, or null when nothing is active.
  final BookLocatorRange? sentenceRange;

  /// The single word currently being spoken, or null when only sentence-level
  /// highlighting is available.
  final BookLocatorRange? wordRange;

  /// Whether neither sentence nor word range is set.
  bool get isEmpty => sentenceRange == null && wordRange == null;

  @override
  bool operator ==(Object other) =>
      other is BookReadAloudHighlight &&
      other.sentenceRange == sentenceRange &&
      other.wordRange == wordRange;

  @override
  int get hashCode => Object.hash(sentenceRange, wordRange);

  @override
  String toString() =>
      'BookReadAloudHighlight(sentence: $sentenceRange, word: $wordRange)';
}
