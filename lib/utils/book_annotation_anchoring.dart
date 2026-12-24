import 'package:flutter/foundation.dart';
import 'package:quark/models/reading_annotation.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// How a stored highlight's excerpt resolved against the currently loaded text
/// of the book (#4870).
enum AnnotationAnchorStatus {
  /// The text at the stored locator still matches the highlight's excerpt.
  anchored,

  /// The text at the stored locator moved, so the highlight was re-anchored by
  /// searching near it.
  reAnchored,

  /// The chapter(s) holding the highlight have not loaded yet; the stored
  /// range is kept until they arrive.
  pending,

  /// The chapter loaded, the stored locator did not match, and searching near
  /// it did not find the excerpt. The annotation is preserved for the notebook
  /// rather than silently dropped.
  unanchored,
}

/// Resolution result for one highlight annotation.
@immutable
class ResolvedHighlightAnchor {
  /// Creates a resolution result.
  const ResolvedHighlightAnchor({required this.status, this.range});

  /// Notebook copy for an annotation whose excerpt cannot be placed in the
  /// current edition of the book.
  static const String notFoundLabel = 'not found in this edition';

  /// How the highlight resolved.
  final AnnotationAnchorStatus status;

  /// The range to draw on the page, or null when [status] is
  /// [AnnotationAnchorStatus.unanchored].
  final BookLocatorRange? range;

  @override
  bool operator ==(Object other) =>
      other is ResolvedHighlightAnchor &&
      other.status == status &&
      other.range == range;

  @override
  int get hashCode => Object.hash(status, range);
}

/// Extracts canonical plain text from [block]'s prose runs.
String annotationBlockPlainText(QuarkDocumentBlock block) {
  final runs = switch (block) {
    QuarkDocumentParagraph(:final runs) ||
    QuarkDocumentHeading(:final runs) ||
    QuarkDocumentListItem(:final runs) => runs,
    _ => null,
  };
  if (runs == null || runs.isEmpty) return '';
  if (runs.length == 1) return runs.first.text;
  final buffer = StringBuffer();
  for (final run in runs) {
    buffer.write(run.text);
  }
  return buffer.toString();
}

/// Extracts the plain text spanning [range] across loaded [chapters], joining
/// distinct blocks with blank lines (`\n\n`) just as selection extraction does.
/// Returns null if any chapter covered by [range] is not yet loaded.
String? extractAnnotationText(
  BookLocatorRange range,
  Map<int, List<QuarkDocumentBlock>> chapters,
) {
  final segments = <String>[];
  for (
    var chapter = range.start.chapter;
    chapter <= range.end.chapter;
    chapter++
  ) {
    final blocks = chapters[chapter];
    if (blocks == null) return null;
    if (blocks.isEmpty) continue;
    final firstBlock = chapter == range.start.chapter
        ? range.start.block.clamp(0, blocks.length - 1)
        : 0;
    final lastBlock = chapter == range.end.chapter
        ? range.end.block.clamp(0, blocks.length - 1)
        : blocks.length - 1;
    for (var b = firstBlock; b <= lastBlock; b++) {
      final text = annotationBlockPlainText(blocks[b]);
      if (text.isEmpty) continue;
      final from = (chapter == range.start.chapter && b == range.start.block)
          ? range.start.offset.clamp(0, text.length)
          : 0;
      final to = (chapter == range.end.chapter && b == range.end.block)
          ? range.end.offset.clamp(0, text.length)
          : text.length;
      if (to <= from) continue;
      segments.add(text.substring(from, to));
    }
  }
  return segments.join('\n\n');
}

/// Resolves [annotation] against the currently loaded [chapters].
///
/// - If the stored locator is unreadable or points past [chapterCount], returns
///   [AnnotationAnchorStatus.unanchored].
/// - If the stored chapter(s) are not yet loaded, returns
///   [AnnotationAnchorStatus.pending] with the stored range.
/// - If the text at the stored range matches [ReadingAnnotation.excerpt],
///   returns [AnnotationAnchorStatus.anchored].
/// - Otherwise searches near the stored locator in the stored chapter (and any
///   loaded adjacent chapters). If found, returns
///   [AnnotationAnchorStatus.reAnchored] with the closest match; otherwise
///   returns [AnnotationAnchorStatus.unanchored].
ResolvedHighlightAnchor resolveHighlightAnchor(
  ReadingAnnotation annotation,
  Map<int, List<QuarkDocumentBlock>> chapters, {
  int? chapterCount,
}) {
  final storedRange = annotation.bookLocatorRange;
  if (storedRange == null) {
    return const ResolvedHighlightAnchor(
      status: AnnotationAnchorStatus.unanchored,
    );
  }
  if (chapterCount != null &&
      (storedRange.start.chapter >= chapterCount ||
          storedRange.end.chapter >= chapterCount)) {
    return const ResolvedHighlightAnchor(
      status: AnnotationAnchorStatus.unanchored,
    );
  }

  final atStored = extractAnnotationText(storedRange, chapters);
  if (atStored == null) {
    return ResolvedHighlightAnchor(
      status: AnnotationAnchorStatus.pending,
      range: storedRange,
    );
  }

  final excerpt = annotation.excerpt;
  if (excerpt.isEmpty) {
    return atStored.isEmpty
        ? const ResolvedHighlightAnchor(
            status: AnnotationAnchorStatus.unanchored,
          )
        : ResolvedHighlightAnchor(
            status: AnnotationAnchorStatus.anchored,
            range: storedRange,
          );
  }

  if (_excerptMatches(atStored, excerpt)) {
    return ResolvedHighlightAnchor(
      status: AnnotationAnchorStatus.anchored,
      range: storedRange,
    );
  }

  // Search the stored chapter first (picking the match closest to the stored
  // locator), then check any loaded neighboring chapters.
  final storedChapter = storedRange.start.chapter;
  final inSame = _searchChapterNear(
    storedChapter,
    chapters[storedChapter]!,
    excerpt,
    preferredBlock: storedRange.start.block,
    preferredOffset: storedRange.start.offset,
  );
  if (inSame != null) {
    return ResolvedHighlightAnchor(
      status: AnnotationAnchorStatus.reAnchored,
      range: inSame,
    );
  }

  for (final delta in const [-1, 1]) {
    final neighbor = storedChapter + delta;
    final blocks = chapters[neighbor];
    if (blocks == null) continue;
    final found = _searchChapterNear(
      neighbor,
      blocks,
      excerpt,
      preferredBlock: delta < 0 ? blocks.length : 0,
      preferredOffset: 0,
    );
    if (found != null) {
      return ResolvedHighlightAnchor(
        status: AnnotationAnchorStatus.reAnchored,
        range: found,
      );
    }
  }

  return const ResolvedHighlightAnchor(
    status: AnnotationAnchorStatus.unanchored,
  );
}

bool _excerptMatches(String candidate, String excerpt) {
  if (candidate == excerpt) return true;
  if (excerpt.runes.length >= ReadingAnnotation.maxExcerptChars &&
      candidate.startsWith(excerpt)) {
    return true;
  }
  final normCandidate = _normalizeWhitespace(candidate);
  final normExcerpt = _normalizeWhitespace(excerpt);
  if (normExcerpt.isEmpty) return false;
  if (normCandidate == normExcerpt) return true;
  return excerpt.runes.length >= ReadingAnnotation.maxExcerptChars &&
      normCandidate.startsWith(normExcerpt);
}

final RegExp _whitespaceRun = RegExp(r'\s+');

String _normalizeWhitespace(String text) =>
    text.replaceAll('\u00AD', '').trim().replaceAll(_whitespaceRun, ' ');

/// Flattens [blocks] into a single string with `'\n\n'` between non-empty
/// blocks and finds the match for [excerpt] closest to
/// `(preferredBlock, preferredOffset)`.
BookLocatorRange? _searchChapterNear(
  int chapter,
  List<QuarkDocumentBlock> blocks,
  String excerpt, {
  required int preferredBlock,
  required int preferredOffset,
}) {
  if (blocks.isEmpty || excerpt.isEmpty) return null;

  final segments = <({int blockIndex, int flatStart, int flatEnd})>[];
  final buffer = StringBuffer();
  for (var i = 0; i < blocks.length; i++) {
    final text = annotationBlockPlainText(blocks[i]);
    if (text.isEmpty) continue;
    if (segments.isNotEmpty) buffer.write('\n\n');
    final start = buffer.length;
    buffer.write(text);
    segments.add((blockIndex: i, flatStart: start, flatEnd: buffer.length));
  }
  if (segments.isEmpty) return null;
  final flat = buffer.toString();

  // Approximate flat offset corresponding to the stored locator.
  var approx = flat.length;
  for (final seg in segments) {
    if (seg.blockIndex == preferredBlock) {
      approx = (seg.flatStart + preferredOffset).clamp(
        seg.flatStart,
        seg.flatEnd,
      );
      break;
    }
    if (seg.blockIndex > preferredBlock) {
      approx = seg.flatStart;
      break;
    }
  }

  final match =
      _findClosestExact(flat, excerpt, approx) ??
      _findClosestNormalized(flat, excerpt, approx);
  if (match == null) return null;

  final startLoc = _flatIndexToLocator(
    chapter,
    segments,
    match.$1,
    isEnd: false,
  );
  final endLoc = _flatIndexToLocator(chapter, segments, match.$2, isEnd: true);
  if (startLoc == null || endLoc == null || startLoc.compareTo(endLoc) >= 0) {
    return null;
  }
  return BookLocatorRange(start: startLoc, end: endLoc);
}

(int, int)? _findClosestExact(String haystack, String needle, int approx) {
  (int, int)? best;
  var bestDist = 1 << 30;
  var from = 0;
  while (from <= haystack.length - needle.length) {
    final idx = haystack.indexOf(needle, from);
    if (idx < 0) break;
    final dist = (idx - approx).abs();
    if (dist < bestDist) {
      bestDist = dist;
      best = (idx, idx + needle.length);
    }
    from = idx + 1;
  }
  return best;
}

/// Fallback when punctuation/line breaks shifted whitespace: builds a
/// whitespace-collapsed string keeping a raw-index map for each character.
(int, int)? _findClosestNormalized(String haystack, String needle, int approx) {
  final normNeedle = _normalizeWhitespace(needle);
  if (normNeedle.isEmpty) return null;

  final normBuf = StringBuffer();
  final rawIndices = <int>[];
  var inSpace = true;
  for (var i = 0; i < haystack.length; i++) {
    final ch = haystack[i];
    if (ch == '\u00AD') continue;
    if (_whitespaceRun.hasMatch(ch)) {
      if (!inSpace) {
        normBuf.write(' ');
        rawIndices.add(i);
        inSpace = true;
      }
    } else {
      normBuf.write(ch);
      rawIndices.add(i);
      inSpace = false;
    }
  }
  final normHaystack = normBuf.toString();
  if (normHaystack.length < normNeedle.length) return null;

  (int, int)? best;
  var bestDist = 1 << 30;
  var from = 0;
  while (from <= normHaystack.length - normNeedle.length) {
    final idx = normHaystack.indexOf(normNeedle, from);
    if (idx < 0) break;
    final rawStart = rawIndices[idx];
    final rawEnd = rawIndices[idx + normNeedle.length - 1] + 1;
    final dist = (rawStart - approx).abs();
    if (dist < bestDist) {
      bestDist = dist;
      best = (rawStart, rawEnd);
    }
    from = idx + 1;
  }
  return best;
}

BookLocator? _flatIndexToLocator(
  int chapter,
  List<({int blockIndex, int flatStart, int flatEnd})> segments,
  int flatIndex, {
  required bool isEnd,
}) {
  for (final seg in segments) {
    if (isEnd) {
      if (flatIndex <= seg.flatEnd) {
        final offset = (flatIndex - seg.flatStart).clamp(
          0,
          seg.flatEnd - seg.flatStart,
        );
        return BookLocator(
          chapter: chapter,
          block: seg.blockIndex,
          offset: offset,
        );
      }
    } else {
      if (flatIndex < seg.flatEnd) {
        final offset = (flatIndex - seg.flatStart).clamp(
          0,
          seg.flatEnd - seg.flatStart,
        );
        return BookLocator(
          chapter: chapter,
          block: seg.blockIndex,
          offset: offset,
        );
      }
    }
  }
  final last = segments.last;
  return BookLocator(
    chapter: chapter,
    block: last.blockIndex,
    offset: last.flatEnd - last.flatStart,
  );
}
