import 'package:flutter/foundation.dart';

import 'book_locator.dart';

/// A half-open span of text in a book, from [start] up to [end] in reading
/// order.
///
/// Both endpoints are [BookLocator]s, so the range survives font-size, margin,
/// and viewport changes and can run across paragraphs, pages, or chapters.
@immutable
class BookLocatorRange {
  /// Creates a range from [start] to [end], where [start] is at or before
  /// [end].
  BookLocatorRange({required this.start, required this.end})
    : assert(
        start.compareTo(end) <= 0,
        'start ($start) cannot come after end ($end)',
      );

  /// Creates a range ordered so [start] is at or before [end], regardless of
  /// which direction the reader dragged.
  factory BookLocatorRange.normalized(BookLocator a, BookLocator b) =>
      a.compareTo(b) <= 0
      ? BookLocatorRange(start: a, end: b)
      : BookLocatorRange(start: b, end: a);

  /// The inclusive beginning of the range.
  final BookLocator start;

  /// The exclusive end of the range.
  final BookLocator end;

  /// Whether the range holds no characters.
  bool get isCollapsed => start == end;

  /// Whether [locator] lies within `[start, end)`.
  bool contains(BookLocator locator) =>
      locator.compareTo(start) >= 0 && locator.compareTo(end) < 0;

  @override
  bool operator ==(Object other) =>
      other is BookLocatorRange && other.start == start && other.end == end;

  @override
  int get hashCode => Object.hash(start, end);

  @override
  String toString() => 'BookLocatorRange($start -> $end)';
}
