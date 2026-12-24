import 'package:flutter/foundation.dart';

import '../../document_view/quark_document.dart';
import '../../models/book_locator.dart';
import '../../models/book_locator_range.dart';
import '../../models/book_reader_style.dart';
import '../../models/reading_ruler.dart';

/// One slice of a [QuarkDocumentBlock] placed on a [BookPage].
///
/// For an unsplit block (a heading, image, table, scene break, or whole
/// paragraph), [startOffset] is 0 and [endOffset] is null. When a paragraph
/// or list item splits across pages at a line boundary, [startOffset] and
/// [endOffset] delimit the exact UTF-16 range of its concatenated runs on
/// this page, and [runs] holds the sliced runs with all styling intact.
@immutable
class BookPageSlice {
  /// Creates a page slice for block [blockIndex].
  const BookPageSlice({
    required this.blockIndex,
    required this.block,
    this.startOffset = 0,
    this.endOffset,
    this.runs,
    this.hyphenBreakOffsets,
    this.trailingHyphen = false,
    this.maxHeight,
  });

  /// The index of [block] in its chapter's block list.
  final int blockIndex;

  /// The source block.
  final QuarkDocumentBlock block;

  /// The first UTF-16 code unit of the block's text shown in this slice.
  final int startOffset;

  /// The exclusive end UTF-16 code unit, or null when the slice runs to the
  /// end of the block.
  final int? endOffset;

  /// The sliced runs for a split text block, or null to draw [block] whole.
  final List<QuarkDocumentRun>? runs;

  /// Pre-computed canonical UTF-16 hyphenation break offsets relative to
  /// [startOffset] for a split text block, or null for an unsplit block.
  final List<int>? hyphenBreakOffsets;

  /// Whether this slice ends mid-word at a soft hyphen and should draw a
  /// non-selectable trailing `-` (#4858).
  final bool trailingHyphen;

  /// The maximum height allotted to this slice on the page, used to scale
  /// images to fit and bound unusually tall tables.
  final double? maxHeight;

  /// Whether this slice continues a block that began on an earlier page.
  bool get isContinuation => startOffset > 0;

  /// Number of words rendered by this slice (#4915).
  int get wordCount {
    final sliced = runs;
    if (sliced != null) return countDocumentRunsWords(sliced);
    return countDocumentBlockWords(block);
  }
}

/// One screen-sized page cut from a single chapter.
@immutable
class BookPage {
  /// Creates page [pageIndex] of [chapter] holding [slices] and rendered
  /// [lines] in page-content coordinates.
  const BookPage({
    required this.chapter,
    required this.pageIndex,
    required this.slices,
    this.lines = const [],
  });

  /// The chapter's index in reading order.
  final int chapter;

  /// The zero-based index of this page within [chapter].
  final int pageIndex;

  /// The block slices rendered top to bottom on this page.
  final List<BookPageSlice> slices;

  /// The vertical positions of rendered text lines on this page, measured from
  /// the top of the page's content area.
  final List<ReadingRulerLine> lines;

  /// The locator at the top of this page.
  BookLocator get startLocator {
    if (slices.isEmpty) return BookLocator(chapter: chapter);
    final first = slices.first;
    return BookLocator(
      chapter: chapter,
      block: first.blockIndex,
      offset: first.startOffset,
    );
  }

  /// The half-open locator range covered by this page, ending at
  /// [nextPageStart] when another page follows in the same chapter, or at the
  /// start of the next chapter when this is the chapter's last page.
  BookLocatorRange rangeUntil(BookLocator? nextPageStart) {
    final start = startLocator;
    final end =
        nextPageStart != null &&
            nextPageStart.chapter == chapter &&
            nextPageStart.compareTo(start) > 0
        ? nextPageStart
        : BookLocator(chapter: chapter + 1);
    return BookLocatorRange(start: start, end: end);
  }

  /// Whether [bookmark] falls on this page (given [nextPageStart] when another
  /// page follows in the same chapter).
  bool containsBookmark(BookLocator bookmark, {BookLocator? nextPageStart}) =>
      rangeUntil(nextPageStart).contains(bookmark);

  /// Total words rendered across all [slices] on this page (#4915).
  int get wordCount {
    var total = 0;
    for (final slice in slices) {
      total += slice.wordCount;
    }
    return total;
  }
}

final RegExp _wordPattern = RegExp(r'\S+');

/// Counts whitespace-delimited words across concatenated styled [runs] so a
/// single word split across styled spans (such as an italic prefix) counts
/// once (#4915).
int countDocumentRunsWords(List<QuarkDocumentRun> runs) {
  if (runs.isEmpty) return 0;
  final buffer = StringBuffer();
  for (final run in runs) {
    buffer.write(run.text);
  }
  return _wordPattern.allMatches(buffer.toString()).length;
}

/// Counts words in a whole [QuarkDocumentBlock] (#4915).
int countDocumentBlockWords(QuarkDocumentBlock block) => switch (block) {
  QuarkDocumentParagraph(:final runs) => countDocumentRunsWords(runs),
  QuarkDocumentHeading(:final runs) => countDocumentRunsWords(runs),
  QuarkDocumentListItem(:final runs) => countDocumentRunsWords(runs),
  QuarkDocumentTable(:final rows) => rows.fold<int>(
    0,
    (sum, row) =>
        sum +
        row.cells.fold<int>(
          0,
          (cellSum, cell) =>
              cellSum +
              cell.blocks.fold<int>(
                0,
                (blockSum, child) => blockSum + countDocumentBlockWords(child),
              ),
        ),
  ),
  QuarkDocumentImage() ||
  QuarkDocumentOmitted() ||
  QuarkDocumentPageBreak() ||
  QuarkDocumentSceneBreak() => 0,
};

/// Cache key for a chapter's paginated layout: chapter, a lightweight content
/// signature of its blocks, layout-affecting style fields, page dimensions,
/// and text scaling.
///
/// Color-only changes (such as switching theme or sepia colors) keep the same
/// key so pagination is not repeated when line metrics cannot change.
@immutable
class BookPageLayoutKey {
  /// Creates a layout cache key.
  const BookPageLayoutKey({
    required this.chapter,
    required this.blocksSignature,
    required this.fontFamily,
    required this.fontSize,
    required this.fontWeight,
    required this.lineHeight,
    required this.paragraphSpacing,
    required this.paragraphIndent,
    required this.textAlign,
    this.hyphenationKey,
    required this.letterSpacing,
    required this.wordSpacing,
    required this.contentWidth,
    required this.pageHeight,
    required this.textScale,
    required this.hasImageBuilder,
  });

  /// Computes a fast structural signature for [blocks] so callers that return
  /// a fresh list of the same chapter content still hit the pagination cache.
  static int signatureFor(List<QuarkDocumentBlock> blocks) {
    if (blocks.isEmpty) return 0;
    int blockHash(QuarkDocumentBlock b) => Object.hash(
      b.runtimeType,
      b.characters,
      b.quote,
      switch (b) {
        QuarkDocumentParagraph() =>
          b.runs.isEmpty
              ? 0
              : Object.hash(b.runs.length, b.runs.first.text, b.runs.last.text),
        QuarkDocumentHeading() =>
          b.runs.isEmpty ? b.level : Object.hash(b.level, b.runs.first.text),
        QuarkDocumentListItem() =>
          b.runs.isEmpty ? b.marker : Object.hash(b.marker, b.runs.first.text),
        QuarkDocumentImage() => Object.hash(b.part, b.width, b.height, b.alt),
        QuarkDocumentTable() => b.rows.length,
        QuarkDocumentOmitted() => b.what,
        QuarkDocumentPageBreak() => 1,
        QuarkDocumentSceneBreak() => 2,
      },
    );
    return Object.hash(
      blocks.length,
      blockHash(blocks.first),
      blockHash(blocks[blocks.length >> 1]),
      blockHash(blocks.last),
    );
  }

  /// The chapter index.
  final int chapter;

  /// Structural signature of [chapter]'s block list.
  final int blocksSignature;

  /// The resolved font family.
  final String? fontFamily;

  /// The body font size before system text scaling.
  final double fontSize;

  /// The body font weight index.
  final int fontWeight;

  /// The line height multiple.
  final double lineHeight;

  /// The gap between blocks.
  final double paragraphSpacing;

  /// The first-line indent multiple.
  final double paragraphIndent;

  /// The default paragraph alignment.
  final BookTextAlign textAlign;

  /// Active hyphenation language id, or null when automatic hyphenation is off.
  final String? hyphenationKey;

  /// Extra letter spacing.
  final double letterSpacing;

  /// Extra word spacing.
  final double wordSpacing;

  /// Quantized width of one page's text column (half-pixel precision).
  final int contentWidth;

  /// Quantized height of one page's content area (half-pixel precision).
  final int pageHeight;

  /// Quantized system text scale factor (thousandths).
  final int textScale;

  /// Whether an embedded image builder is supplied (affects image slot size).
  final bool hasImageBuilder;

  /// Whether [other] shares every layout-affecting setting and viewport size
  /// (ignoring which chapter and blocks are cached).
  bool sameLayoutAs(BookPageLayoutKey other) =>
      other.fontFamily == fontFamily &&
      other.fontSize == fontSize &&
      other.fontWeight == fontWeight &&
      other.lineHeight == lineHeight &&
      other.paragraphSpacing == paragraphSpacing &&
      other.paragraphIndent == paragraphIndent &&
      other.textAlign == textAlign &&
      other.hyphenationKey == hyphenationKey &&
      other.letterSpacing == letterSpacing &&
      other.wordSpacing == wordSpacing &&
      other.contentWidth == contentWidth &&
      other.pageHeight == pageHeight &&
      other.textScale == textScale &&
      other.hasImageBuilder == hasImageBuilder;

  @override
  bool operator ==(Object other) =>
      other is BookPageLayoutKey &&
      other.chapter == chapter &&
      other.blocksSignature == blocksSignature &&
      sameLayoutAs(other);

  @override
  int get hashCode => Object.hash(
    chapter,
    blocksSignature,
    fontFamily,
    fontSize,
    fontWeight,
    lineHeight,
    paragraphSpacing,
    paragraphIndent,
    textAlign,
    hyphenationKey,
    letterSpacing,
    wordSpacing,
    contentWidth,
    pageHeight,
    textScale,
    hasImageBuilder,
  );
}

/// Slices [runs] to the half-open UTF-16 range `[start, end)` across their
/// concatenated text, preserving every run's styling and link metadata.
///
/// Concatenating adjacent slices covering `[0, totalLength)` reproduces the
/// exact original text without losing or repeating a single character.
List<QuarkDocumentRun> sliceDocumentRuns(
  List<QuarkDocumentRun> runs,
  int start,
  int end,
) {
  if (end <= start) return const [];
  final result = <QuarkDocumentRun>[];
  var cursor = 0;
  for (final run in runs) {
    final len = run.text.length;
    final runStart = cursor;
    final runEnd = cursor + len;
    cursor = runEnd;
    if (runEnd <= start) continue;
    if (runStart >= end) break;
    final localStart = start > runStart ? start - runStart : 0;
    final localEnd = end < runEnd ? end - runStart : len;
    if (localEnd <= localStart) continue;
    if (localStart == 0 && localEnd == len) {
      result.add(run);
    } else {
      result.add(
        QuarkDocumentRun(
          text: run.text.substring(localStart, localEnd),
          bold: run.bold,
          italic: run.italic,
          underline: run.underline,
          strike: run.strike,
          code: run.code,
          superscript: run.superscript,
          subscript: run.subscript,
          smallCaps: run.smallCaps,
          link: run.link,
          locator: run.locator,
          noteRef: run.noteRef,
          linkIndex: run.linkIndex,
        ),
      );
    }
  }
  return result;
}
