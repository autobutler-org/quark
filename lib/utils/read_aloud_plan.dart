import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:quark/utils/read_aloud_config.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// One spoken utterance produced from a chapter's blocks, paired with its exact
/// [range] in the rendered block and an [offsetMap] translating every UTF-16
/// boundary reported by the speech engine back to rendered block offsets
/// (#4912).
@immutable
class SpokenSentence {
  /// Creates a spoken sentence mapped to [range] in [chapter]'s [block].
  ///
  /// When [isAnnouncement] is false, [offsetMap] has length `spokenText.length`:
  /// `offsetMap[i]` is the rendered UTF-16 offset in [block] for code unit `i`
  /// of [spokenText], or `-1` for synthetic prefix characters (such as an
  /// ordered list marker not stored inside `runs`).
  const SpokenSentence({
    required this.chapter,
    required this.block,
    required this.range,
    required this.spokenText,
    required this.offsetMap,
    this.pauseBeforeMs = 0,
    this.pauseAfterMs = 0,
    this.isAnnouncement = false,
  });

  /// Zero-based spine index matching `BookLocator.chapter`.
  final int chapter;

  /// Zero-based block index inside [chapter].
  final int block;

  /// Exact half-open UTF-16 range `[start, end)` in the rendered block.
  final BookLocatorRange range;

  /// Text handed to the speech engine.
  final String spokenText;

  /// Maps each UTF-16 index `0..spokenText.length - 1` in [spokenText] to a
  /// UTF-16 offset in the rendered block, or `-1` for synthetic prefix
  /// characters. Empty for announcements.
  final List<int> offsetMap;

  /// Silence to wait before speaking this sentence, in milliseconds.
  final int pauseBeforeMs;

  /// Silence to wait after speaking this sentence, in milliseconds.
  final int pauseAfterMs;

  /// True for spoken cues that do not map character-for-character to a single
  /// rendered text slice (such as `"Picture: …"`, `"Table skipped — tap to
  /// view"`, or cells of a small table).
  final bool isAnnouncement;

  /// Translates a UTF-16 word boundary `[spokenStart, spokenEnd)` reported by
  /// the speech engine for [spokenText] into a rendered [BookLocatorRange].
  ///
  /// Returns null for announcements, out-of-range/empty intervals, or when the
  /// mapped rendered range collapses.
  BookLocatorRange? mapWordRange(int spokenStart, int spokenEnd) {
    if (isAnnouncement || offsetMap.length != spokenText.length) {
      return null;
    }
    if (spokenText.isEmpty) return null;
    var clampedStart = spokenStart.clamp(0, spokenText.length);
    var clampedEnd = spokenEnd.clamp(0, spokenText.length);
    if (clampedEnd <= clampedStart) return null;

    while (clampedStart < clampedEnd && offsetMap[clampedStart] < 0) {
      clampedStart++;
    }
    while (clampedEnd > clampedStart && offsetMap[clampedEnd - 1] < 0) {
      clampedEnd--;
    }
    if (clampedEnd <= clampedStart) return null;

    final blockStart = offsetMap[clampedStart].clamp(
      range.start.offset,
      range.end.offset,
    );
    final blockEnd = (offsetMap[clampedEnd - 1] + 1).clamp(
      range.start.offset,
      range.end.offset,
    );
    if (blockEnd <= blockStart) return null;
    return BookLocatorRange(
      start: BookLocator(chapter: chapter, block: block, offset: blockStart),
      end: BookLocator(chapter: chapter, block: block, offset: blockEnd),
    );
  }
}

/// Deterministic, pure-Dart segmentation of one book chapter into
/// [SpokenSentence] items aligned with `BookLocatorRange` (#4912).
///
/// Omits footnote bodies (`block.note != null`), inline footnote reference
/// superscripts (`run.noteRef == true`), soft hyphens (`\u00AD`), and omitted
/// blocks without shifting highlighted offsets; reads headings, paragraphs,
/// ordered list markers, meaningful image alt text, and small tables; and
/// pauses silently at scene breaks and page breaks.
@immutable
class BookSpeechPlan {
  /// Creates a plan holding [sentences] for [chapter].
  const BookSpeechPlan({required this.chapter, required this.sentences});

  /// Builds a speech plan from [chapter]'s parsed [blocks].
  factory BookSpeechPlan.fromChapter(
    int chapter,
    List<QuarkDocumentBlock> blocks, {
    int maxSentenceChars = ReadAloudConfig.maxSentenceChars,
  }) {
    final sentences = <SpokenSentence>[];
    var pendingPauseMs = 0;

    void addSentence(SpokenSentence sentence) {
      if (pendingPauseMs > 0) {
        sentences.add(
          SpokenSentence(
            chapter: sentence.chapter,
            block: sentence.block,
            range: sentence.range,
            spokenText: sentence.spokenText,
            offsetMap: sentence.offsetMap,
            pauseBeforeMs: math.max(sentence.pauseBeforeMs, pendingPauseMs),
            pauseAfterMs: sentence.pauseAfterMs,
            isAnnouncement: sentence.isAnnouncement,
          ),
        );
        pendingPauseMs = 0;
      } else {
        sentences.add(sentence);
      }
    }

    for (var blockIndex = 0; blockIndex < blocks.length; blockIndex++) {
      final block = blocks[blockIndex];
      // Footnote bodies live inline or at chapter ends; skip them in the main
      // spoken stream so they are not read out of context.
      if (block.note != null) continue;

      switch (block) {
        case QuarkDocumentHeading(:final runs):
          final built = _segmentRuns(
            chapter: chapter,
            blockIndex: blockIndex,
            runs: runs,
            pauseBeforeFirstMs: ReadAloudConfig.headingPauseBeforeMs,
            pauseAfterLastMs: ReadAloudConfig.headingPauseAfterMs,
            maxSentenceChars: maxSentenceChars,
          );
          for (final sentence in built) {
            addSentence(sentence);
          }
        case QuarkDocumentParagraph(:final runs):
          final built = _segmentRuns(
            chapter: chapter,
            blockIndex: blockIndex,
            runs: runs,
            pauseAfterLastMs: ReadAloudConfig.paragraphPauseAfterMs,
            maxSentenceChars: maxSentenceChars,
          );
          for (final sentence in built) {
            addSentence(sentence);
          }
        case QuarkDocumentListItem(:final ordered, :final marker, :final runs):
          final prefix = ordered && marker.trim().isNotEmpty
              ? '${marker.trim()} '
              : '';
          final built = _segmentRuns(
            chapter: chapter,
            blockIndex: blockIndex,
            runs: runs,
            spokenPrefix: prefix,
            pauseAfterLastMs: ReadAloudConfig.listItemPauseAfterMs,
            maxSentenceChars: maxSentenceChars,
          );
          for (final sentence in built) {
            addSentence(sentence);
          }
        case QuarkDocumentImage(:final alt):
          final cleaned = alt.trim();
          if (_isMeaningfulAltText(cleaned)) {
            final loc = BookLocator(chapter: chapter, block: blockIndex);
            addSentence(
              SpokenSentence(
                chapter: chapter,
                block: blockIndex,
                range: BookLocatorRange(start: loc, end: loc),
                spokenText: 'Picture: $cleaned',
                offsetMap: const [],
                pauseBeforeMs: ReadAloudConfig.silentImagePauseMs,
                pauseAfterMs: ReadAloudConfig.silentImagePauseMs,
                isAnnouncement: true,
              ),
            );
          } else {
            pendingPauseMs = math.max(
              pendingPauseMs,
              ReadAloudConfig.silentImagePauseMs,
            );
          }
        case QuarkDocumentTable(:final rows):
          final loc = BookLocator(chapter: chapter, block: blockIndex);
          final range = BookLocatorRange(start: loc, end: loc);
          final rowTexts = <List<String>>[];
          var nonEmptyCells = 0;
          for (final row in rows) {
            final cells = <String>[];
            for (final cell in row.cells) {
              final text = _plainSpokenTextForBlocks(cell.blocks);
              if (text.isNotEmpty) {
                cells.add(text);
                nonEmptyCells++;
              }
            }
            if (cells.isNotEmpty) rowTexts.add(cells);
          }
          if (nonEmptyCells == 0) continue;
          if (rows.length <= ReadAloudConfig.maxSpokenTableRows &&
              nonEmptyCells <= ReadAloudConfig.maxSpokenTableCells) {
            for (final cells in rowTexts) {
              for (var c = 0; c < cells.length; c++) {
                final isLastCell = c == cells.length - 1;
                addSentence(
                  SpokenSentence(
                    chapter: chapter,
                    block: blockIndex,
                    range: range,
                    spokenText: cells[c],
                    offsetMap: const [],
                    pauseAfterMs: isLastCell
                        ? ReadAloudConfig.tableRowPauseMs
                        : ReadAloudConfig.tableCellPauseMs,
                    isAnnouncement: true,
                  ),
                );
              }
            }
          } else {
            addSentence(
              SpokenSentence(
                chapter: chapter,
                block: blockIndex,
                range: range,
                spokenText: 'Table skipped — tap to view',
                offsetMap: const [],
                pauseBeforeMs: ReadAloudConfig.silentImagePauseMs,
                pauseAfterMs: ReadAloudConfig.tableRowPauseMs,
                isAnnouncement: true,
              ),
            );
          }
        case QuarkDocumentSceneBreak() || QuarkDocumentPageBreak():
          pendingPauseMs = math.max(
            pendingPauseMs,
            ReadAloudConfig.sceneBreakPauseMs,
          );
        case QuarkDocumentOmitted():
          // Skipped silently.
          break;
      }
    }

    return BookSpeechPlan(
      chapter: chapter,
      sentences: List.unmodifiable(sentences),
    );
  }

  /// Zero-based spine index of this chapter.
  final int chapter;

  /// Ordered spoken sentences in [chapter].
  final List<SpokenSentence> sentences;

  /// Whether this chapter contains no speakable sentences.
  bool get isEmpty => sentences.isEmpty;

  /// Finds the index of the sentence to start reading from [locator].
  ///
  /// Returns the first sentence whose `range.end` comes after [locator], or
  /// for zero-width announcement blocks the first sentence at or after
  /// [locator]. Returns null when [sentences] is empty or [locator] lies past
  /// the last sentence of this chapter.
  int? sentenceIndexFor(BookLocator locator) {
    if (sentences.isEmpty) return null;
    if (locator.chapter < chapter) return 0;
    if (locator.chapter > chapter) return null;
    for (var i = 0; i < sentences.length; i++) {
      final sentence = sentences[i];
      if (sentence.range.isCollapsed) {
        if (sentence.range.start.compareTo(locator) >= 0) return i;
      } else if (sentence.range.end.compareTo(locator) > 0) {
        return i;
      }
    }
    return null;
  }

  /// Common abbreviations (lowercased, without the trailing dot) that should
  /// not trigger a sentence break.
  static const Set<String> _abbreviations = {
    'mr',
    'mrs',
    'ms',
    'dr',
    'st',
    'prof',
    'jr',
    'sr',
    'vs',
    'etc',
    'fig',
    'no',
    'vol',
    'ch',
    'pp',
    'ed',
    'rev',
    'gen',
    'col',
    'lt',
    'sgt',
    'capt',
    'hon',
    'inc',
    'ltd',
    'co',
    'corp',
    'dept',
    'est',
    'approx',
    'jan',
    'feb',
    'mar',
    'apr',
    'jun',
    'jul',
    'aug',
    'sep',
    'sept',
    'oct',
    'nov',
    'dec',
    'e.g',
    'i.e',
    'a.m',
    'p.m',
    'ph.d',
    'u.s',
    'u.s.a',
    'u.k',
  };

  static final RegExp _filenameAltPattern = RegExp(
    r'^(?:[A-Za-z0-9_./-]+)\.(?:png|jpe?g|gif|webp|svg|bmp|tiff?|avif|heic)$',
    caseSensitive: false,
  );

  static bool _isMeaningfulAltText(String trimmed) {
    if (trimmed.isEmpty) return false;
    if (_filenameAltPattern.hasMatch(trimmed)) return false;
    // Generic meaningless placeholders emitted by some converters.
    final lower = trimmed.toLowerCase();
    if (lower == 'image' || lower == 'img' || lower == 'figure') return false;
    return true;
  }

  static String _plainSpokenTextForBlocks(List<QuarkDocumentBlock> blocks) {
    final parts = <String>[];
    for (final block in blocks) {
      if (block.note != null) continue;
      final runs = switch (block) {
        QuarkDocumentParagraph(:final runs) => runs,
        QuarkDocumentHeading(:final runs) => runs,
        QuarkDocumentListItem(:final runs) => runs,
        _ => const <QuarkDocumentRun>[],
      };
      final buffer = StringBuffer();
      for (final run in runs) {
        if (run.noteRef) continue;
        buffer.write(run.text.replaceAll('\u00AD', ''));
      }
      final text = buffer.toString().replaceAll(RegExp(r'\s+'), ' ').trim();
      if (text.isNotEmpty) parts.add(text);
    }
    return parts.join('. ');
  }

  /// Flattens [runs] into a filtered spoken buffer with a 1-to-1 rendered
  /// UTF-16 [offsetMap], then splits into sentences.
  static List<SpokenSentence> _segmentRuns({
    required int chapter,
    required int blockIndex,
    required List<QuarkDocumentRun> runs,
    required int maxSentenceChars,
    String spokenPrefix = '',
    int pauseBeforeFirstMs = 0,
    int pauseAfterLastMs = 0,
  }) {
    final chars = <int>[];
    final charStartOffsets = <int>[];
    final charEndOffsets = <int>[];

    var renderedOffset = 0;
    for (final run in runs) {
      final text = run.text;
      if (run.noteRef) {
        renderedOffset += text.length;
        continue;
      }
      for (var i = 0; i < text.length; i++) {
        final unit = text.codeUnitAt(i);
        // Strip soft hyphens (U+00AD) from speech so hyphenated line-break
        // hints are spoken naturally while the surrounding offsets still cover
        // the whole rendered word.
        if (unit == 0x00AD) {
          renderedOffset++;
          continue;
        }
        // Collapse consecutive spaces created when an omitted noteRef sat
        // between two spaces, or normalize line breaks/tabs to a single space.
        final isSpace = _isAsciiOrUnicodeSpace(unit);
        if (isSpace) {
          if (chars.isNotEmpty && chars.last == 0x20) {
            renderedOffset++;
            continue;
          }
          chars.add(0x20);
          charStartOffsets.add(renderedOffset);
          charEndOffsets.add(renderedOffset + 1);
          renderedOffset++;
          continue;
        }
        chars.add(unit);
        charStartOffsets.add(renderedOffset);
        charEndOffsets.add(renderedOffset + 1);
        renderedOffset++;
      }
    }

    if (chars.isEmpty) return const [];

    final fullSpoken = String.fromCharCodes(chars);
    final rawSpans = _splitIntoSentenceSpans(
      fullSpoken,
      maxSentenceChars: maxSentenceChars,
    );
    if (rawSpans.isEmpty) return const [];

    final result = <SpokenSentence>[];
    for (var s = 0; s < rawSpans.length; s++) {
      final (rawStart, rawEnd) = rawSpans[s];
      final trimmed = _trimSpan(fullSpoken, rawStart, rawEnd);
      if (trimmed == null) continue;
      final (spanStart, spanEnd) = trimmed;

      final bodyText = fullSpoken.substring(spanStart, spanEnd);
      final prefix = s == 0 ? spokenPrefix : '';
      final spokenText = prefix.isEmpty ? bodyText : '$prefix$bodyText';

      final blockStart = charStartOffsets[spanStart];
      final blockEnd = charEndOffsets[spanEnd - 1];
      final offsetMap = <int>[
        for (var p = 0; p < prefix.length; p++) -1,
        for (var i = spanStart; i < spanEnd; i++) charStartOffsets[i],
      ];

      result.add(
        SpokenSentence(
          chapter: chapter,
          block: blockIndex,
          range: BookLocatorRange(
            start: BookLocator(
              chapter: chapter,
              block: blockIndex,
              offset: blockStart,
            ),
            end: BookLocator(
              chapter: chapter,
              block: blockIndex,
              offset: blockEnd,
            ),
          ),
          spokenText: spokenText,
          offsetMap: List.unmodifiable(offsetMap),
          pauseBeforeMs: s == 0 ? pauseBeforeFirstMs : 0,
          pauseAfterMs: s == rawSpans.length - 1 ? pauseAfterLastMs : 0,
        ),
      );
    }

    return result;
  }

  /// Splits [text] into half-open `[start, end)` sentence spans and soft-splits
  /// any span exceeding [maxSentenceChars].
  static List<(int, int)> _splitIntoSentenceSpans(
    String text, {
    required int maxSentenceChars,
  }) {
    final trimmed = _trimSpan(text, 0, text.length);
    if (trimmed == null) return const [];

    final sentences = <(int, int)>[];
    var start = trimmed.$1;
    final limit = trimmed.$2;

    var i = start;
    while (i < limit) {
      final unit = text.codeUnitAt(i);
      if (_isSentenceTerminator(unit)) {
        // Consume consecutive terminators such as "?!", "...", "!!".
        var end = i + 1;
        while (end < limit && _isSentenceTerminator(text.codeUnitAt(end))) {
          end++;
        }
        final isSinglePeriod = end == i + 1 && unit == 0x2E;

        // Consume trailing closing quotes/brackets that belong to the sentence.
        var afterClosing = end;
        while (afterClosing < limit &&
            _isClosingPunctuation(text.codeUnitAt(afterClosing))) {
          afterClosing++;
        }

        final atEnd = afterClosing >= limit;
        final followedBySpace =
            !atEnd && _isAsciiOrUnicodeSpace(text.codeUnitAt(afterClosing));
        final isCjkEnd = _isCjkTerminator(unit);

        if (atEnd || followedBySpace || isCjkEnd) {
          var shouldSplit = true;
          if (isSinglePeriod && !atEnd) {
            if (_isDecimalPeriod(text, i) ||
                _isAbbreviationPeriod(text, i, start, afterClosing, limit)) {
              shouldSplit = false;
            }
          }
          // An ellipsis followed by a lowercase word in the same clause (e.g.
          // "wait… what?" or "well... maybe") stays together unless it ends the
          // block or precedes an uppercase / RTL sentence starter.
          if (shouldSplit &&
              !atEnd &&
              (unit == 0x2026 || (unit == 0x2E && end - i >= 2))) {
            final nextIdx = _skipSpaces(text, afterClosing, limit);
            if (nextIdx < limit && _isAsciiLower(text.codeUnitAt(nextIdx))) {
              shouldSplit = false;
            }
          }

          if (shouldSplit) {
            _appendWithSoftSplits(
              text,
              start,
              afterClosing,
              maxSentenceChars,
              sentences,
            );
            start = _skipSpaces(text, afterClosing, limit);
            i = start;
            continue;
          }
        }
        i = afterClosing;
        continue;
      }
      i++;
    }

    if (start < limit) {
      _appendWithSoftSplits(text, start, limit, maxSentenceChars, sentences);
    }
    return sentences;
  }

  /// Appends `[start, end)` to [out], recursively soft-splitting at clause
  /// punctuation (`;`, `:`, `—`, `–`, `,`, `،`, `؛`) or whitespace whenever it
  /// exceeds [maxChars].
  static void _appendWithSoftSplits(
    String text,
    int start,
    int end,
    int maxChars,
    List<(int, int)> out,
  ) {
    final trimmed = _trimSpan(text, start, end);
    if (trimmed == null) return;
    var curStart = trimmed.$1;
    final curEnd = trimmed.$2;

    while (curEnd - curStart > maxChars) {
      final splitAt = _findSoftSplit(text, curStart, curEnd, maxChars);
      if (splitAt <= curStart || splitAt >= curEnd) break;
      final chunk = _trimSpan(text, curStart, splitAt);
      if (chunk != null) out.add(chunk);
      curStart = _skipSpaces(text, splitAt, curEnd);
    }
    final tail = _trimSpan(text, curStart, curEnd);
    if (tail != null) out.add(tail);
  }

  static int _findSoftSplit(String text, int start, int end, int maxChars) {
    final searchEnd = math.min(start + maxChars, end);
    final preferredStart = math.min(
      start + ReadAloudConfig.minSoftSplitChars,
      searchEnd,
    );

    // 1. Prefer strong clause punctuation (`;`, `:`, `—`, `–`, `؛`) in
    //    `[preferredStart, searchEnd]`.
    final strong = _lastClauseSplit(
      text,
      preferredStart,
      searchEnd,
      strongOnly: true,
    );
    if (strong != null) return strong;

    // 2. Otherwise comma (`,`, `،`) in `[preferredStart, searchEnd]`.
    final comma = _lastClauseSplit(
      text,
      preferredStart,
      searchEnd,
      strongOnly: false,
    );
    if (comma != null) return comma;

    // 3. Otherwise any clause punctuation anywhere before `searchEnd`.
    final anyClause = _lastClauseSplit(
      text,
      start + 1,
      searchEnd,
      strongOnly: false,
    );
    if (anyClause != null) return anyClause;

    // 4. Nearest whitespace at or before `searchEnd`.
    for (var i = searchEnd; i > start; i--) {
      if (_isAsciiOrUnicodeSpace(text.codeUnitAt(i - 1))) return i;
    }

    // 5. Fallback: hard split at `searchEnd`, avoiding splitting a UTF-16
    //    surrogate pair.
    var cut = searchEnd;
    if (cut > start &&
        cut < end &&
        _isLeadSurrogate(text.codeUnitAt(cut - 1)) &&
        _isTrailSurrogate(text.codeUnitAt(cut))) {
      cut--;
    }
    return cut;
  }

  static int? _lastClauseSplit(
    String text,
    int from,
    int to, {
    required bool strongOnly,
  }) {
    for (var i = to - 1; i >= from; i--) {
      final unit = text.codeUnitAt(i);
      final isStrong =
          unit == 0x3B || // ;
          unit == 0x3A || // :
          unit == 0x2014 || // —
          unit == 0x2013 || // –
          unit == 0x061B; // ؛ Arabic semicolon
      final isComma =
          unit == 0x2C || // ,
          unit == 0x060C; // ، Arabic comma
      if (!isStrong && (strongOnly || !isComma)) continue;

      // Require whitespace after `,` / `:` / `;` (so numbers like `1,000` or
      // times like `10:30` are not split); em/en dashes may sit without spaces.
      final nextIdx = i + 1;
      if (unit == 0x2014 || unit == 0x2013) {
        return nextIdx;
      }
      if (nextIdx < text.length &&
          _isAsciiOrUnicodeSpace(text.codeUnitAt(nextIdx))) {
        return nextIdx;
      }
    }
    return null;
  }

  static bool _isDecimalPeriod(String text, int dotIndex) {
    if (dotIndex <= 0 || dotIndex + 1 >= text.length) return false;
    return _isAsciiDigit(text.codeUnitAt(dotIndex - 1)) &&
        _isAsciiDigit(text.codeUnitAt(dotIndex + 1));
  }

  static bool _isAbbreviationPeriod(
    String text,
    int dotIndex,
    int sentenceStart,
    int afterClosing,
    int limit,
  ) {
    // Walk backward to find the token ending at `dotIndex`.
    var tokenStart = dotIndex;
    while (tokenStart > sentenceStart) {
      final prev = text.codeUnitAt(tokenStart - 1);
      if (_isAsciiOrUnicodeSpace(prev) ||
          prev == 0x28 || // (
          prev == 0x5B || // [
          prev == 0x22 || // "
          prev == 0x27 || // '
          prev == 0x201C || // “
          prev == 0x2018) {
        break;
      }
      tokenStart--;
    }
    final token = text.substring(tokenStart, dotIndex);
    if (token.isEmpty) return false;

    final lower = token.toLowerCase();
    if (_abbreviations.contains(lower)) return true;

    // Multi-dot acronyms such as "U.S.", "e.g.", "Ph.D." where the token
    // already contains a dot and ends with a short letter segment.
    if (token.contains('.') &&
        RegExp(r'^[A-Za-z](?:\.[A-Za-z]+)+$').hasMatch(token)) {
      final nextIdx = _skipSpaces(text, afterClosing, limit);
      if (nextIdx < limit) {
        // Stay in the same sentence unless followed by an obvious new-sentence
        // starter after a complete multi-letter acronym like "U.S."? Wait:
        // "in the U.S. economy" or "U.S. Navy" should not split.
        return true;
      }
    }

    // Single-letter initial like "H. Melville" or "J. R. R. Tolkien".
    if (token.length == 1 && _isAsciiUpper(token.codeUnitAt(0))) {
      final nextIdx = _skipSpaces(text, afterClosing, limit);
      if (nextIdx < limit && _isAsciiUpper(text.codeUnitAt(nextIdx))) {
        return true;
      }
    }

    return false;
  }

  static (int, int)? _trimSpan(String text, int start, int end) {
    var s = start;
    var e = end;
    while (s < e && _isAsciiOrUnicodeSpace(text.codeUnitAt(s))) {
      s++;
    }
    while (e > s && _isAsciiOrUnicodeSpace(text.codeUnitAt(e - 1))) {
      e--;
    }
    return s < e ? (s, e) : null;
  }

  static int _skipSpaces(String text, int index, int limit) {
    var i = index;
    while (i < limit && _isAsciiOrUnicodeSpace(text.codeUnitAt(i))) {
      i++;
    }
    return i;
  }

  static bool _isSentenceTerminator(int unit) =>
      unit == 0x2E || // .
      unit == 0x21 || // !
      unit == 0x3F || // ?
      unit == 0x2026 || // …
      unit == 0x061F || // ؟ Arabic question mark
      unit == 0x06D4 || // ۔ Arabic/Urdu full stop
      _isCjkTerminator(unit);

  static bool _isCjkTerminator(int unit) =>
      unit == 0x3002 || // 。
      unit == 0xFF01 || // ！
      unit == 0xFF1F; // ？

  static bool _isClosingPunctuation(int unit) =>
      unit == 0x22 || // "
      unit == 0x27 || // '
      unit == 0x29 || // )
      unit == 0x5D || // ]
      unit == 0x7D || // }
      unit == 0x201D || // ”
      unit == 0x2019 || // ’
      unit == 0x00BB || // »
      unit == 0x00AB || // «
      unit == 0x300D || // 」
      unit == 0x300F; // 』

  static bool _isAsciiOrUnicodeSpace(int unit) =>
      unit == 0x20 ||
      unit == 0x09 ||
      unit == 0x0A ||
      unit == 0x0D ||
      unit == 0x00A0 ||
      unit == 0x2000 ||
      unit == 0x2001 ||
      unit == 0x2002 ||
      unit == 0x2003 ||
      unit == 0x2009 ||
      unit == 0x202F ||
      unit == 0x3000;

  static bool _isAsciiDigit(int unit) => unit >= 0x30 && unit <= 0x39;

  static bool _isAsciiUpper(int unit) => unit >= 0x41 && unit <= 0x5A;

  static bool _isAsciiLower(int unit) => unit >= 0x61 && unit <= 0x7A;

  static bool _isLeadSurrogate(int unit) => unit >= 0xD800 && unit <= 0xDBFF;

  static bool _isTrailSurrogate(int unit) => unit >= 0xDC00 && unit <= 0xDFFF;
}
