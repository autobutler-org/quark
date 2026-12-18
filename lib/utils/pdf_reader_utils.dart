import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// A single on-device PDF search match (#4905): its [BookSearchHit] display
/// data for `QuarkBookSearchResults`, its 1-based [pageNumber], and its PDF
/// page highlight [rects] for `PdfViewerParams.pagePaintCallbacks`.
@immutable
class PdfSearchMatch {
  /// Creates a match on 1-based [pageNumber] with display [hit] and optional
  /// highlight [rects] in PDF page coordinates.
  const PdfSearchMatch({
    required this.hit,
    required this.pageNumber,
    this.rects = const [],
  });

  /// Display hit rendered by `QuarkBookSearchResults`.
  final BookSearchHit hit;

  /// One-based page number containing the match.
  final int pageNumber;

  /// Highlight rectangles in PDF page coordinates.
  final List<PdfRect> rects;

  /// Union bounding box of [rects] for scrolling the match into view, or null
  /// when no geometry is attached.
  PdfRect? get bounds => rects.isEmpty ? null : rects.boundingRect();
}

/// Output of an on-device PDF text search pass (#4905).
@immutable
class PdfSearchResultSet {
  /// Creates a search result set.
  const PdfSearchResultSet({
    required this.matches,
    required this.hasSearchableText,
  });

  /// Matches found in page order.
  final List<PdfSearchMatch> matches;

  /// Whether at least one page in the PDF contained extractable text.
  ///
  /// False for scanned/image-only PDFs with no text layer.
  final bool hasSearchableText;
}

/// Returns the 1-based destination page of [node], or null when [node] has no
/// page target.
int? pdfOutlinePage(PdfOutlineNode node) {
  final page = node.dest?.pageNumber;
  return page != null && page >= 1 ? page : null;
}

/// Converts a PDF's outline tree from `PdfDocument.loadOutline` into
/// [BookContentsEntry] nodes for `QuarkBookContents` (#4905).
///
/// Nested children are preserved. One-based destination page numbers become
/// 0-based [BookContentsEntry.chapter] indices; outline nodes with no page
/// target map to `-1` (rendered as plain headings by `QuarkBookContents`).
List<BookContentsEntry> mapPdfOutline(List<PdfOutlineNode> nodes) => [
  for (final node in nodes)
    BookContentsEntry(
      title: node.title,
      chapter: switch (pdfOutlinePage(node)) {
        final page? => page - 1,
        null => -1,
      },
      children: mapPdfOutline(node.children),
    ),
];

/// Builds a [BookSearchHit] for a UTF-16 range `[start, end)` inside
/// [fullText] on 1-based [pageNumber] (#4905).
///
/// The hit is grouped under `'Page <pageNumber>'`, carries a single-line
/// snippet with collapsed whitespace, and uses Unicode code-point offsets for
/// `BookSearchHit.locator.offset`, `length`, `matchStart`, and `matchEnd`.
BookSearchHit buildPdfSearchHit({
  required int pageNumber,
  required String fullText,
  required int start,
  required int end,
  int contextChars = 56,
}) {
  final len = fullText.length;
  final safeStart = start.clamp(0, len);
  final safeEnd = end.clamp(safeStart, len);

  final rawWindowStart = _snapCodePointBoundary(
    fullText,
    math.max(0, safeStart - contextChars),
    moveForward: true,
  );
  final rawWindowEnd = _snapCodePointBoundary(
    fullText,
    math.min(len, safeEnd + contextChars),
    moveForward: false,
  );
  final windowStart = math.min(rawWindowStart, safeStart);
  final windowEnd = math.max(rawWindowEnd, safeEnd);

  final rawBefore = _collapseSingleLine(
    fullText.substring(windowStart, safeStart),
  ).trimLeft();
  final rawMatch = _collapseSingleLine(fullText.substring(safeStart, safeEnd));
  final rawAfter = _collapseSingleLine(
    fullText.substring(safeEnd, windowEnd),
  ).trimRight();

  final prefix = windowStart > 0 && rawBefore.isNotEmpty
      ? '…$rawBefore'
      : windowStart > 0
      ? '…'
      : rawBefore;
  final suffix = windowEnd < len && rawAfter.isNotEmpty
      ? '$rawAfter…'
      : windowEnd < len
      ? '…'
      : rawAfter;

  final snippet = '$prefix$rawMatch$suffix';
  final matchStart = prefix.runes.length;
  final matchRunes = rawMatch.runes.length;
  final runeOffset = fullText.substring(0, safeStart).runes.length;

  return BookSearchHit(
    locator: BookLocator(chapter: pageNumber - 1, block: 0, offset: runeOffset),
    length: matchRunes,
    chapter: 'Page $pageNumber',
    snippet: snippet,
    matchStart: matchStart,
    matchEnd: matchStart + matchRunes,
  );
}

/// Runs an on-device, case-insensitive text search across [document] using
/// `pdfrx`'s shared [PdfPageTextCache] and [PdfPageText.allMatches] (#4905).
///
/// Checks [isCanceled] between pages and matches so a newer query cancels work
/// promptly. Also reports whether any page had extractable text so scanned
/// PDFs can inform the reader.
Future<PdfSearchResultSet> searchPdfDocument(
  PdfDocument document,
  String query, {
  required bool Function() isCanceled,
}) async {
  final matches = <PdfSearchMatch>[];
  var hasAnyText = false;
  final textCache = PdfPageTextCache.forDocument(document);

  for (final page in document.pages) {
    if (isCanceled()) {
      return const PdfSearchResultSet(matches: [], hasSearchableText: true);
    }
    final loaded = page.isLoaded ? page : await page.waitForLoaded();
    if (loaded == null || isCanceled()) {
      return const PdfSearchResultSet(matches: [], hasSearchableText: true);
    }
    final pageText = await textCache.load(loaded);
    if (isCanceled()) {
      return const PdfSearchResultSet(matches: [], hasSearchableText: true);
    }
    if (pageText.fullText.trim().isNotEmpty) {
      hasAnyText = true;
    } else {
      continue;
    }
    await for (final range in pageText.allMatches(
      query,
      caseInsensitive: true,
    )) {
      if (isCanceled()) {
        return const PdfSearchResultSet(matches: [], hasSearchableText: true);
      }
      final result = PdfTextSearchResult.fromRange(range, contextLength: 0);
      matches.add(
        PdfSearchMatch(
          hit: buildPdfSearchHit(
            pageNumber: range.pageNumber,
            fullText: range.pageText.fullText,
            start: range.start,
            end: range.end,
          ),
          pageNumber: range.pageNumber,
          rects: result.rects,
        ),
      );
    }
  }

  return PdfSearchResultSet(matches: matches, hasSearchableText: hasAnyText);
}

/// Paints [matches] belonging to [page] onto [canvas] inside [pageRect]
/// (#4905), highlighting the match at [activeIndex] with [activeMatchColor]
/// and all other matches with [matchColor].
void paintPdfSearchMatches(
  ui.Canvas canvas,
  Rect pageRect,
  PdfPage page, {
  required List<PdfSearchMatch> matches,
  required int? activeIndex,
  required Color matchColor,
  required Color activeMatchColor,
}) {
  if (matches.isEmpty) return;
  for (var i = 0; i < matches.length; i++) {
    final match = matches[i];
    if (match.pageNumber != page.pageNumber || match.rects.isEmpty) continue;
    final paint = Paint()
      ..color = i == activeIndex ? activeMatchColor : matchColor;
    for (final bounds in match.rects) {
      final rect = bounds
          .toRect(page: page, scaledPageSize: pageRect.size)
          .translate(pageRect.left, pageRect.top);
      canvas.drawRect(rect, paint);
    }
  }
}

final RegExp _whitespace = RegExp(r'\s+');

String _collapseSingleLine(String text) => text.replaceAll(_whitespace, ' ');

/// Adjusts [offset] so it never splits a UTF-16 surrogate pair in [text].
int _snapCodePointBoundary(
  String text,
  int offset, {
  required bool moveForward,
}) {
  if (offset <= 0 || offset >= text.length) return offset.clamp(0, text.length);
  final codeUnit = text.codeUnitAt(offset);
  final isLowSurrogate = codeUnit >= 0xDC00 && codeUnit <= 0xDFFF;
  if (!isLowSurrogate) return offset;
  return moveForward ? offset + 1 : offset - 1;
}
