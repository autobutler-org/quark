import 'package:flutter/foundation.dart';

/// Page numbers and completed chapter page counts for `QuarkBookView` in paged
/// mode (#4851).
///
/// [knownChapterPages] only includes chapters whose pagination finished at the
/// current style and viewport size, so changing text size or rotating the
/// screen replaces old counts cleanly.
@immutable
class BookPageMetrics {
  /// Creates page metrics for [chapter] at [pageInChapter].
  const BookPageMetrics({
    required this.chapter,
    required this.pageInChapter,
    required this.chapterPageCount,
    required this.chapterComplete,
    this.spreadSize = 1,
    this.knownChapterPages = const {},
    this.currentPageWords = 0,
  });

  /// The current chapter's zero-based spine index.
  final int chapter;

  /// The zero-based index of the current page within [chapter] (the left page
  /// when two pages sit side by side).
  final int pageInChapter;

  /// How many pages [chapter] has been cut into so far; exact when
  /// [chapterComplete] is true.
  final int chapterPageCount;

  /// Whether background pagination of [chapter] has finished.
  final bool chapterComplete;

  /// How many pages are shown at once: 1 on a narrow screen, 2 on a wide
  /// screen.
  final int spreadSize;

  /// Exact page counts of every chapter completely paginated for the current
  /// style and viewport size, keyed by spine index.
  final Map<int, int> knownChapterPages;

  /// Total words rendered across the currently visible page or two-page spread
  /// (#4915).
  final int currentPageWords;

  /// Whether the visible page or spread reaches the end of [chapter].
  bool get isLastPageInChapter =>
      chapterComplete && pageInChapter + spreadSize >= chapterPageCount;

  @override
  bool operator ==(Object other) =>
      other is BookPageMetrics &&
      other.chapter == chapter &&
      other.pageInChapter == pageInChapter &&
      other.chapterPageCount == chapterPageCount &&
      other.chapterComplete == chapterComplete &&
      other.spreadSize == spreadSize &&
      other.currentPageWords == currentPageWords &&
      mapEquals(other.knownChapterPages, knownChapterPages);

  @override
  int get hashCode => Object.hash(
    chapter,
    pageInChapter,
    chapterPageCount,
    chapterComplete,
    spreadSize,
    currentPageWords,
    Object.hashAllUnordered(
      knownChapterPages.entries.map((e) => Object.hash(e.key, e.value)),
    ),
  );
}
