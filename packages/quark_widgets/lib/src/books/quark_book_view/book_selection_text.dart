import '../../document_view/quark_document.dart';
import '../../models/book_chapter.dart';
import '../../models/book_locator_range.dart';
import '../quark_book_view.dart';

/// Matches letters, digits, and underscores across Unicode scripts.
final RegExp _wordCharPattern = RegExp(r'[\p{L}\p{N}_]', unicode: true);

/// Returns the styled runs for a selectable text [block], or null when [block]
/// carries no prose runs (such as images, tables, or breaks).
List<QuarkDocumentRun>? bookBlockRuns(QuarkDocumentBlock block) =>
    switch (block) {
      QuarkDocumentParagraph(:final runs) ||
      QuarkDocumentHeading(:final runs) ||
      QuarkDocumentListItem(:final runs) => runs,
      _ => null,
    };

/// Returns the canonical UTF-16 plain text of [block] across all its runs.
String bookBlockPlainText(QuarkDocumentBlock block) {
  final runs = bookBlockRuns(block);
  if (runs == null || runs.isEmpty) return '';
  if (runs.length == 1) return runs.first.text;
  final buffer = StringBuffer();
  for (final run in runs) {
    buffer.write(run.text);
  }
  return buffer.toString();
}

/// Extracts the plain text covered by [range] from [chapterBuilder].
///
/// Reads directly from the canonical chapter blocks so a selection spanning a
/// split paragraph across pages stays continuous with no stray line breaks,
/// while distinct paragraphs or blocks are joined by blank lines (`\n\n`).
String extractBookSelectionText(
  BookLocatorRange range,
  BookChapterBuilder chapterBuilder,
) {
  if (range.isCollapsed) return '';
  final segments = <String>[];
  for (
    var chapter = range.start.chapter;
    chapter <= range.end.chapter;
    chapter++
  ) {
    final content = chapterBuilder(chapter);
    if (content is! BookChapterLoaded) continue;
    final blocks = content.blocks;
    if (blocks.isEmpty) continue;

    final firstBlock = chapter == range.start.chapter
        ? range.start.block.clamp(0, blocks.length - 1)
        : 0;
    final lastBlock = chapter == range.end.chapter
        ? range.end.block.clamp(0, blocks.length - 1)
        : blocks.length - 1;

    for (var b = firstBlock; b <= lastBlock; b++) {
      final text = bookBlockPlainText(blocks[b]);
      if (text.isEmpty) continue;
      final from = (chapter == range.start.chapter && b == range.start.block)
          ? range.start.offset.clamp(0, text.length)
          : 0;
      final to = (chapter == range.end.chapter && b == range.end.block)
          ? range.end.offset.clamp(0, text.length)
          : text.length;
      if (to <= from) continue;
      // Strip any publisher-authored soft hyphens (U+00AD) so copied passages
      // paste cleanly into notes and messages (#4858).
      segments.add(text.substring(from, to).replaceAll('\u00AD', ''));
    }
  }
  return segments.join('\n\n');
}

bool _isWordChar(String text, int index) {
  if (index < 0 || index >= text.length) return false;
  return _wordCharPattern.hasMatch(text[index]);
}

bool _isInternalJoiner(String text, int index) {
  if (index <= 0 || index >= text.length - 1) return false;
  final ch = text[index];
  return (ch == "'" || ch == '\u2019' || ch == '-' || ch == '\u00AD') &&
      _isWordChar(text, index - 1) &&
      _isWordChar(text, index + 1);
}

/// Returns the `(start, end)` UTF-16 word bounds around [offset] in [text], or
/// null when [text] is empty.
///
/// If [offset] falls on whitespace or punctuation, snaps to the nearest word
/// in [text] so long-pressing next to a word still selects a clean word.
(int, int)? bookWordRangeAt(String text, int offset) {
  if (text.isEmpty) return null;
  var pivot = offset.clamp(0, text.length - 1);

  if (!_isWordChar(text, pivot)) {
    // Prefer the character immediately before a word boundary (e.g. tapping
    // the space or punctuation right after a word).
    if (pivot > 0 && _isWordChar(text, pivot - 1)) {
      pivot = pivot - 1;
    } else {
      var found = -1;
      for (var delta = 1; delta < text.length; delta++) {
        if (pivot + delta < text.length && _isWordChar(text, pivot + delta)) {
          found = pivot + delta;
          break;
        }
        if (pivot - delta >= 0 && _isWordChar(text, pivot - delta)) {
          found = pivot - delta;
          break;
        }
      }
      if (found < 0) {
        final trimmed = text.trim();
        if (trimmed.isEmpty) return null;
        final start = text.indexOf(trimmed);
        return (start, start + trimmed.length);
      }
      pivot = found;
    }
  }

  var start = pivot;
  while (start > 0 &&
      (_isWordChar(text, start - 1) || _isInternalJoiner(text, start - 1))) {
    start--;
  }
  var end = pivot + 1;
  while (end < text.length &&
      (_isWordChar(text, end) || _isInternalJoiner(text, end))) {
    end++;
  }
  return (start, end);
}
