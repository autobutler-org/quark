import 'package:flutter/foundation.dart';

/// A layout-time hyphenator passed into `QuarkBookView` through
/// `BookReaderStyle.hyphenator` (#4858).
///
/// Implementations return sorted UTF-16 code-unit offsets inside a plain-text
/// string where soft hyphens (`U+00AD`) may be inserted. Canonical document
/// blocks are never mutated; pagination, rendering, and text selection all map
/// offsets deterministically through the same [breakOffsets] function.
///
/// Equality compares [languageId], so `BookPageLayoutKey` reuses cached pages
/// whenever the active hyphenation dictionary stays the same.
@immutable
class BookHyphenator {
  /// Creates a layout-time hyphenator identified by [languageId].
  const BookHyphenator({required this.languageId, required this.breakOffsets});

  /// Stable language identifier used as a layout cache key (e.g. `'en-us'`).
  final String languageId;

  /// Returns sorted UTF-16 code-unit offsets inside `text` where soft hyphens
  /// (`U+00AD`) may break a word. Must be deterministic for [languageId].
  final List<int> Function(String text) breakOffsets;

  @override
  bool operator ==(Object other) =>
      other is BookHyphenator && other.languageId == languageId;

  @override
  int get hashCode => languageId.hashCode;
}

/// Whether automatic hyphenation can run for the currently open book and
/// platform (#4858).
enum BookHyphenationAvailability {
  /// Bundled patterns match the book's language and the platform renders soft
  /// hyphens cleanly.
  available,

  /// The book has no language metadata or its language has no bundled patterns.
  unsupportedLanguage,

  /// The current platform (such as Flutter Web before soft-hyphen rendering
  /// parity) does not draw hyphen glyphs at soft-hyphen breaks yet.
  unsupportedPlatform,
}
