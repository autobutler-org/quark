import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../document_view/quark_document.dart';
import '../../document_view/quark_document_view/document_table.dart';
import '../../document_view/quark_document_view/document_text_style.dart';
import '../../models/book_locator.dart';
import '../../models/reading_ruler.dart';
import 'book_hyphenation_runs.dart';
import 'book_page.dart';

/// Incrementally cuts a single chapter's [QuarkDocumentBlock] stream into
/// screen-sized [BookPage]s using Flutter `TextPainter` line metrics.
///
/// Pagination is stateful and resumable: callers can cut only the first page
/// synchronously, advance on demand to a target [BookLocator] or page index,
/// and paginate the remainder in short frame-budgeted chunks via
/// [paginateChunk] so long chapters never block the UI thread or web event
/// loop.
///
/// Rules enforced while cutting pages:
/// - Paragraphs and list items split only at line boundaries, never losing or
///   repeating a character.
/// - Single-line orphans (bottom of a page) and widows (top of the next page)
///   are avoided whenever the page is non-empty or a line can be pulled over.
/// - Headings stay with the block that follows them (headings are never last
///   on a page when another block follows).
/// - Images scale to fit within the page bounds.
/// - Explicit `QuarkDocumentPageBreak` blocks begin a new page.
class BookChapterPaginator {
  /// Creates an incremental paginator for [chapter]'s [blocks].
  BookChapterPaginator({
    required this.chapter,
    required this.blocks,
    required this.text,
    required this.contentWidth,
    required this.pageHeight,
    required this.paragraphSpacing,
    required this.spacingSm,
    required this.spacingMd,
    required this.spacingLg,
    required this.textScaler,
    required this.textDirection,
    required this.hasImageBuilder,
  }) : assert(contentWidth > 0, 'contentWidth must be positive'),
       assert(pageHeight > 0, 'pageHeight must be positive');

  /// Subpixel safety cushion between `TextPainter` measurement and widget
  /// layout so rounding differences never cause an overflow.
  static const double _heightSafetyMargin = 1.5;

  /// The chapter's spine index.
  final int chapter;

  /// The chapter's blocks in reading order.
  final List<QuarkDocumentBlock> blocks;

  /// The resolved text styles for this chapter.
  final DocumentTextStyle text;

  /// The width of one page's text column (excluding outer side margins).
  final double contentWidth;

  /// The height of one page's content area (excluding top and bottom margins).
  final double pageHeight;

  /// The vertical gap between consecutive blocks on a page.
  final double paragraphSpacing;

  /// Token small spacing (`QuarkTokens.spacingSm`).
  final double spacingSm;

  /// Token medium spacing (`QuarkTokens.spacingMd`).
  final double spacingMd;

  /// Token large spacing (`QuarkTokens.spacingLg`).
  final double spacingLg;

  /// System text scaler applied to every `TextPainter`.
  final TextScaler textScaler;

  /// Text direction for paragraph layout.
  final TextDirection textDirection;

  /// Whether the caller supplies an `imageBuilder` for embedded images.
  final bool hasImageBuilder;

  final List<BookPage> _pages = [];
  int _blockIndex = 0;
  int _lineIndex = 0;
  _MeasuredText? _pendingText;
  bool _completed = false;

  /// Pages cut so far, in order.
  List<BookPage> get pages => _pages;

  /// Whether the entire chapter has been paginated.
  bool get isComplete => _completed;

  /// Synchronously paginates until page [pageIndex] exists or the chapter ends.
  void paginateUpToPage(int pageIndex) {
    while (!_completed && _pages.length <= pageIndex) {
      _produceNextPage();
    }
  }

  /// Synchronously paginates until [locator] has been passed or the chapter
  /// ends, then returns the page index holding [locator].
  int paginateUpToLocator(BookLocator locator) {
    while (!_completed) {
      if (_pages.isNotEmpty) {
        final next = _currentCursorLocator();
        if (_comparePosition(
              next.block,
              next.offset,
              locator.block,
              locator.offset,
            ) >
            0) {
          break;
        }
      }
      _produceNextPage();
    }
    return pageIndexFor(locator);
  }

  /// Paginates the whole chapter to completion (used when entering a chapter
  /// from its end).
  void paginateAll() {
    while (!_completed) {
      _produceNextPage();
    }
  }

  /// Cuts up to [maxPages] more pages within [budget], always making progress
  /// of at least one page when incomplete. Returns `true` if more pages remain.
  bool paginateChunk({
    int maxPages = 4,
    Duration budget = const Duration(milliseconds: 6),
  }) {
    if (_completed) return false;
    final watch = Stopwatch()..start();
    var cut = 0;
    while (!_completed && cut < maxPages) {
      _produceNextPage();
      cut++;
      if (watch.elapsed >= budget) break;
    }
    return !_completed;
  }

  /// Returns the zero-based page index in [pages] containing [locator].
  ///
  /// Assumes pagination has already reached [locator] (call
  /// [paginateUpToLocator] first if unsure).
  int pageIndexFor(BookLocator locator) {
    if (_pages.isEmpty) return 0;
    var low = 0;
    var high = _pages.length - 1;
    var best = 0;
    while (low <= high) {
      final mid = (low + high) >> 1;
      final start = _pages[mid].startLocator;
      final cmp = _comparePosition(
        start.block,
        start.offset,
        locator.block,
        locator.offset,
      );
      if (cmp <= 0) {
        best = mid;
        low = mid + 1;
      } else {
        high = mid - 1;
      }
    }
    return best;
  }

  BookLocator _currentCursorLocator() {
    if (_blockIndex >= blocks.length) {
      return BookLocator(chapter: chapter, block: blocks.length);
    }
    final pending = _pendingText;
    final offset = pending != null && _lineIndex < pending.lines.length
        ? pending.lines[_lineIndex].start
        : 0;
    return BookLocator(chapter: chapter, block: _blockIndex, offset: offset);
  }

  static int _comparePosition(
    int blockA,
    int offsetA,
    int blockB,
    int offsetB,
  ) {
    if (blockA != blockB) return blockA.compareTo(blockB);
    return offsetA.compareTo(offsetB);
  }

  void _produceNextPage() {
    if (_completed) return;
    if (_blockIndex >= blocks.length) {
      if (_pages.isEmpty) {
        _pages.add(BookPage(chapter: chapter, pageIndex: 0, slices: const []));
      }
      _completed = true;
      return;
    }

    final slices = <BookPageSlice>[];
    final pageLines = <ReadingRulerLine>[];
    var usedHeight = 0.0;

    double remaining() => slices.isEmpty
        ? pageHeight
        : pageHeight - usedHeight - paragraphSpacing;

    double nextSliceTop() =>
        slices.isEmpty ? 0.0 : usedHeight + paragraphSpacing;

    void addMeasuredLines(
      _MeasuredText measured,
      int firstLine,
      int lastLine,
      double blockTop,
    ) {
      if (measured.lines.isEmpty) return;
      final baseTop = measured.lines[firstLine].top;
      for (var i = firstLine; i <= lastLine; i++) {
        final line = measured.lines[i];
        pageLines.add(
          ReadingRulerLine(
            top: blockTop + (line.top - baseTop),
            bottom: blockTop + (line.bottom - baseTop),
          ),
        );
      }
    }

    void addSlice(BookPageSlice slice, double height) {
      if (slices.isNotEmpty) usedHeight += paragraphSpacing;
      slices.add(slice);
      usedHeight += height;
    }

    while (_blockIndex < blocks.length) {
      final block = blocks[_blockIndex];

      if (block is QuarkDocumentPageBreak) {
        _blockIndex++;
        _lineIndex = 0;
        _pendingText = null;
        if (slices.isNotEmpty) break;
        continue;
      }

      if (block is QuarkDocumentHeading && _lineIndex == 0) {
        if (!_headingRunFits(remaining(), slices.isEmpty)) {
          break;
        }
        final measured = _measureHeading(block);
        final height = measured.totalHeight + spacingSm;
        addMeasuredLines(
          measured,
          0,
          measured.lines.length - 1,
          nextSliceTop() + spacingSm,
        );
        addSlice(BookPageSlice(blockIndex: _blockIndex, block: block), height);
        _blockIndex++;
        continue;
      }

      if (block is QuarkDocumentParagraph || block is QuarkDocumentListItem) {
        final measured =
            _pendingText ??
            (block is QuarkDocumentParagraph
                ? _measureParagraph(block)
                : _measureListItem(block as QuarkDocumentListItem));

        if (measured.lines.isEmpty) {
          _blockIndex++;
          _lineIndex = 0;
          _pendingText = null;
          continue;
        }

        final avail = remaining();
        if (avail <= 0 && slices.isNotEmpty) {
          _pendingText = measured;
          break;
        }

        final totalLines = measured.lines.length;
        final remLines = totalLines - _lineIndex;
        final fitLines = _countFittingLines(
          measured,
          _lineIndex,
          avail,
          minFirstLineHeight: _lineIndex == 0 ? measured.minFirstHeight : 0,
        );

        if (fitLines == remLines) {
          final sliceHeight = measured.heightForRange(
            _lineIndex,
            totalLines - 1,
            minFirstLineHeight: _lineIndex == 0 ? measured.minFirstHeight : 0,
          );
          final runs = _runsOf(block);
          addMeasuredLines(
            measured,
            _lineIndex,
            totalLines - 1,
            nextSliceTop(),
          );
          addSlice(
            _lineIndex == 0
                ? BookPageSlice(blockIndex: _blockIndex, block: block)
                : BookPageSlice(
                    blockIndex: _blockIndex,
                    block: block,
                    startOffset: measured.lines[_lineIndex].start,
                    endOffset: measured.totalChars,
                    runs: sliceDocumentRuns(
                      runs,
                      measured.lines[_lineIndex].start,
                      measured.totalChars,
                    ),
                    hyphenBreakOffsets: sliceBookHyphenBreakOffsets(
                      measured.breakOffsets,
                      measured.lines[_lineIndex].start,
                      measured.totalChars,
                    ),
                  ),
            sliceHeight,
          );
          _blockIndex++;
          _lineIndex = 0;
          _pendingText = null;
          continue;
        }

        final takeLines = _chooseSplitLineCount(
          fitLines: fitLines,
          remLines: remLines,
          pageIsEmpty: slices.isEmpty,
        );
        if (takeLines == 0) {
          _pendingText = measured;
          break;
        }

        final lastLine = _lineIndex + takeLines - 1;
        final startOffset = measured.lines[_lineIndex].start;
        final endOffset = measured.lines[lastLine].end;
        final sliceHeight = measured.heightForRange(
          _lineIndex,
          lastLine,
          minFirstLineHeight: _lineIndex == 0 ? measured.minFirstHeight : 0,
        );
        final runs = _runsOf(block);
        addMeasuredLines(measured, _lineIndex, lastLine, nextSliceTop());
        addSlice(
          BookPageSlice(
            blockIndex: _blockIndex,
            block: block,
            startOffset: startOffset,
            endOffset: endOffset,
            runs: sliceDocumentRuns(runs, startOffset, endOffset),
            hyphenBreakOffsets: sliceBookHyphenBreakOffsets(
              measured.breakOffsets,
              startOffset,
              endOffset,
            ),
            trailingHyphen:
                lastLine < totalLines - 1 &&
                measured.lines[lastLine].endsWithSoftHyphen,
          ),
          sliceHeight,
        );
        _lineIndex += takeLines;
        if (_lineIndex >= totalLines) {
          _blockIndex++;
          _lineIndex = 0;
          _pendingText = null;
        } else {
          _pendingText = measured;
        }
        break;
      }

      // Atomic blocks: images, tables, scene breaks, omitted markers.
      final atomicHeight = _measureAtomicHeight(block);
      final avail = remaining();
      if (slices.isNotEmpty && atomicHeight + _heightSafetyMargin > avail) {
        // If only heading(s) are on this page and the next block is an image,
        // scale the image into the remaining room when reasonable so the
        // heading stays with its image.
        if (block is QuarkDocumentImage &&
            slices.every((s) => s.block is QuarkDocumentHeading) &&
            avail >= pageHeight * 0.35) {
          final scaled = math.max(1.0, avail - _heightSafetyMargin);
          addSlice(
            BookPageSlice(
              blockIndex: _blockIndex,
              block: block,
              maxHeight: scaled,
            ),
            scaled,
          );
          _blockIndex++;
          break;
        }
        break;
      }

      final maxSliceHeight =
          block is QuarkDocumentImage || block is QuarkDocumentTable
          ? math.min(
              pageHeight,
              math.max(
                1.0,
                (slices.isEmpty ? pageHeight : avail) - _heightSafetyMargin,
              ),
            )
          : null;
      addSlice(
        BookPageSlice(
          blockIndex: _blockIndex,
          block: block,
          maxHeight: maxSliceHeight,
        ),
        math.min(atomicHeight, maxSliceHeight ?? atomicHeight),
      );
      _blockIndex++;
    }

    if (slices.isNotEmpty || _pages.isEmpty) {
      _pages.add(
        BookPage(
          chapter: chapter,
          pageIndex: _pages.length,
          slices: List.unmodifiable(slices),
          lines: List.unmodifiable(pageLines),
        ),
      );
    }
    if (_blockIndex >= blocks.length) {
      _completed = true;
    }
  }

  /// Whether the run of consecutive headings starting at [_blockIndex] fits on
  /// the current page together with the start of the following block.
  bool _headingRunFits(double avail, bool pageIsEmpty) {
    if (pageIsEmpty) return true;
    var end = _blockIndex;
    var headingsHeight = 0.0;
    while (end < blocks.length && blocks[end] is QuarkDocumentHeading) {
      final heading = blocks[end] as QuarkDocumentHeading;
      if (end > _blockIndex) headingsHeight += paragraphSpacing;
      headingsHeight += _measureHeading(heading).totalHeight + spacingSm;
      end++;
    }
    if (headingsHeight + _heightSafetyMargin > avail) return false;
    if (end >= blocks.length) return true;
    final follow = blocks[end];
    if (follow is QuarkDocumentPageBreak) return true;

    final followMinHeight = _minFollowHeight(follow);
    return headingsHeight +
            paragraphSpacing +
            followMinHeight +
            _heightSafetyMargin <=
        avail;
  }

  double _minFollowHeight(QuarkDocumentBlock block) {
    if (block is QuarkDocumentParagraph) {
      final m = _measureParagraph(block);
      if (m.lines.isEmpty) return 0;
      final minLines = math.min(2, m.lines.length);
      return m.heightForRange(0, minLines - 1);
    }
    if (block is QuarkDocumentListItem) {
      final m = _measureListItem(block);
      if (m.lines.isEmpty) return 0;
      final minLines = math.min(2, m.lines.length);
      return m.heightForRange(
        0,
        minLines - 1,
        minFirstLineHeight: m.minFirstHeight,
      );
    }
    return _measureAtomicHeight(block);
  }

  /// Picks how many lines of a splitting text block to put on the current page
  /// while avoiding single-line orphans and widows whenever possible.
  ///
  /// Returns 0 to push the block to the next page.
  static int _chooseSplitLineCount({
    required int fitLines,
    required int remLines,
    required bool pageIsEmpty,
  }) {
    if (fitLines <= 0) return pageIsEmpty ? 1 : 0;
    // Orphan check: never leave 1 line alone at the bottom when avoidable.
    if (fitLines == 1) return pageIsEmpty ? 1 : 0;
    // Widow check: never leave 1 line alone at the top of the next page when
    // avoidable.
    if (remLines - fitLines == 1) {
      if (fitLines - 1 >= 2) return fitLines - 1;
      // remLines == 3 and fitLines == 2: pulling 1 line would create an orphan,
      // so push all 3 lines onto the next page if this page already has content.
      return pageIsEmpty ? fitLines : 0;
    }
    return fitLines;
  }

  int _countFittingLines(
    _MeasuredText measured,
    int startLine,
    double avail, {
    double minFirstLineHeight = 0,
  }) {
    var count = 0;
    final total = measured.lines.length;
    for (var i = startLine; i < total; i++) {
      final h = measured.heightForRange(
        startLine,
        i,
        minFirstLineHeight: minFirstLineHeight,
      );
      if (h + _heightSafetyMargin <= avail) {
        count++;
      } else {
        break;
      }
    }
    return count;
  }

  double _quoteInset(int quoteDepth) => quoteDepth <= 0
      ? 0
      : spacingSm + quoteDepth.clamp(1, 4) * (3.0 + spacingMd);

  double _innerWidth(QuarkDocumentBlock block) =>
      math.max(1.0, contentWidth - _quoteInset(block.quote));

  _MeasuredText _measureHeading(QuarkDocumentHeading heading) => _measureRuns(
    runs: heading.runs,
    baseStyle: text.headings[heading.level - 1],
    align: text.alignFor(heading.alignment),
    maxWidth: _innerWidth(heading),
    firstLineIndent: 0,
    allowHyphenation: false,
  );

  _MeasuredText _measureParagraph(QuarkDocumentParagraph paragraph) {
    final indent =
        paragraph.alignment == QuarkDocumentAlignment.center ||
            paragraph.alignment == QuarkDocumentAlignment.right
        ? 0.0
        : text.firstLineIndent;
    return _measureRuns(
      runs: paragraph.runs,
      baseStyle: text.body,
      align: text.alignFor(paragraph.alignment),
      maxWidth: _innerWidth(paragraph),
      firstLineIndent: indent,
    );
  }

  _MeasuredText _measureListItem(QuarkDocumentListItem item) {
    final listIndent = spacingLg * item.level.clamp(0, 8);
    final markerPainter = TextPainter(
      text: TextSpan(
        text: item.marker,
        style: text.body.copyWith(color: text.mutedColor),
      ),
      textDirection: textDirection,
      textScaler: textScaler,
    )..layout();
    final markerWidth = math.max(spacingLg, markerPainter.width);
    final markerHeight = markerPainter.height;
    markerPainter.dispose();

    final textWidth = math.max(
      1.0,
      _innerWidth(item) - listIndent - markerWidth - spacingSm,
    );
    return _measureRuns(
      runs: item.runs,
      baseStyle: text.body,
      align: text.alignFor(item.alignment),
      maxWidth: textWidth,
      firstLineIndent: 0,
      minFirstHeight: markerHeight,
    );
  }

  _MeasuredText _measureRuns({
    required List<QuarkDocumentRun> runs,
    required TextStyle baseStyle,
    required TextAlign align,
    required double maxWidth,
    required double firstLineIndent,
    double minFirstHeight = 0,
    bool allowHyphenation = true,
  }) {
    final totalChars = runs.fold<int>(0, (sum, r) => sum + r.text.length);
    if (totalChars == 0) {
      return _MeasuredText(
        totalChars: 0,
        lines: const [],
        minFirstHeight: minFirstHeight,
      );
    }

    final blockBreaks = allowHyphenation
        ? bookHyphenateBlockBreakOffsets(
            runs: runs,
            hyphenator: text.hyphenator,
            textAlign: align,
          )
        : const <int>[];
    final displayRuns = bookApplyHyphenBreaks(runs, blockBreaks);
    final hasIndent = firstLineIndent > 0;
    final hasSmallCaps = runs.any((r) => r.smallCaps);
    final spans = <InlineSpan>[
      if (hasIndent) WidgetSpan(child: SizedBox(width: firstLineIndent)),
    ];
    final plainBuffer = StringBuffer();
    if (hasIndent) plainBuffer.writeCharCode(0xFFFC);

    // Maps each UTF-16 offset in the TextPainter back to the exact UTF-16
    // offset in the concatenated canonical runs (allocated when smallCaps or
    // layout-time soft hyphens change string length).
    List<int>? painterToSource;
    if (hasSmallCaps || blockBreaks.isNotEmpty) {
      painterToSource = <int>[if (hasIndent) 0];
    }

    var sourceCursor = 0;
    for (final item in displayRuns) {
      final run = item.run;
      final runStyle = _runStyle(run, baseStyle);
      final inserted = item.insertedOffsets;
      if (!run.smallCaps) {
        spans.add(TextSpan(text: item.displayText, style: runStyle));
        plainBuffer.write(item.displayText);
        if (painterToSource != null) {
          var insIdx = 0;
          for (var i = 0; i < run.text.length; i++) {
            while (insIdx < inserted.length && inserted[insIdx] == i) {
              painterToSource.add(sourceCursor + i);
              insIdx++;
            }
            painterToSource.add(sourceCursor + i);
          }
          while (insIdx < inserted.length) {
            painterToSource.add(sourceCursor + inserted[insIdx]);
            insIdx++;
          }
        }
        sourceCursor += run.text.length;
      } else {
        final smallStyle = runStyle.copyWith(
          fontSize: (runStyle.fontSize ?? 14) * 0.8,
          letterSpacing: (runStyle.letterSpacing ?? 0) + 0.5,
        );
        final buf = StringBuffer();
        var lower = false;
        void flush() {
          if (buf.isEmpty) return;
          final emitted = lower ? buf.toString().toUpperCase() : buf.toString();
          spans.add(
            TextSpan(text: emitted, style: lower ? smallStyle : runStyle),
          );
          plainBuffer.write(emitted);
          buf.clear();
        }

        var localOffset = 0;
        var insIdx = 0;
        for (final char in run.text.characters) {
          while (insIdx < inserted.length && inserted[insIdx] == localOffset) {
            buf.write(bookHyphenationSoftHyphen);
            painterToSource!.add(sourceCursor + localOffset);
            insIdx++;
          }
          final upper = char.toUpperCase();
          final isLower = char != upper;
          if (isLower != lower) {
            flush();
            lower = isLower;
          }
          buf.write(char);
          final emittedLen = isLower ? upper.length : char.length;
          for (var k = 0; k < emittedLen; k++) {
            painterToSource!.add(sourceCursor + localOffset);
          }
          localOffset += char.length;
        }
        while (insIdx < inserted.length) {
          buf.write(bookHyphenationSoftHyphen);
          painterToSource!.add(sourceCursor + inserted[insIdx]);
          insIdx++;
        }
        flush();
        sourceCursor += run.text.length;
      }
    }
    painterToSource?.add(totalChars);

    final painter = TextPainter(
      text: TextSpan(style: baseStyle, children: spans),
      textDirection: textDirection,
      textAlign: align,
      textScaler: textScaler,
    );
    if (hasIndent) {
      painter.setPlaceholderDimensions([
        PlaceholderDimensions(
          size: Size(textScaler.scale(firstLineIndent), 0),
          alignment: PlaceholderAlignment.baseline,
          baseline: TextBaseline.alphabetic,
        ),
      ]);
    }
    painter.layout(maxWidth: maxWidth);

    final metrics = painter.computeLineMetrics();
    final plain = plainBuffer.toString();
    final prefixLen = hasIndent ? 1 : 0;

    int toSource(int painterOffset) {
      final clamped = painterOffset.clamp(0, plain.length);
      if (painterToSource != null) {
        return painterToSource[clamped].clamp(0, totalChars);
      }
      return (clamped - prefixLen).clamp(0, totalChars);
    }

    final rawRanges = <(int start, int end)>[];
    var offset = 0;
    while (offset < plain.length) {
      final range = painter.getLineBoundary(TextPosition(offset: offset));
      var start = range.start < offset ? offset : range.start;
      var end = range.end;
      if (end <= offset) {
        if (plain.codeUnitAt(offset) == 0x0A) {
          rawRanges.add((offset, offset + 1));
          offset++;
          continue;
        }
        end = offset + 1;
      }
      if (end < plain.length && plain.codeUnitAt(end) == 0x0A) {
        end++;
      }
      rawRanges.add((start, end));
      offset = end;
    }

    final totalPainterHeight = painter.height;
    painter.dispose();

    if (metrics.isEmpty || rawRanges.isEmpty) {
      return _MeasuredText(
        totalChars: totalChars,
        lines: [
          _MeasuredLine(
            start: 0,
            end: totalChars,
            top: 0,
            bottom: totalPainterHeight,
          ),
        ],
        minFirstHeight: minFirstHeight,
      );
    }

    // Reconcile line metrics and character ranges so every character in
    // [0, totalChars) belongs to exactly one line, in strict order.
    final lines = <_MeasuredLine>[];
    final count = math.min(metrics.length, rawRanges.length);
    var prevEnd = 0;
    for (var i = 0; i < count; i++) {
      final metric = metrics[i];
      final start = prevEnd;
      final rawRange = rawRanges[i];
      final end = i == count - 1
          ? totalChars
          : math.max(start, toSource(rawRange.$2));
      final endsWithSoftHyphen =
          i < count - 1 &&
          rawRange.$2 > rawRange.$1 &&
          plain.codeUnitAt(rawRange.$2 - 1) ==
              bookHyphenationSoftHyphenCodeUnit;
      lines.add(
        _MeasuredLine(
          start: start,
          end: end,
          top: metric.baseline - metric.ascent,
          bottom: metric.baseline + metric.descent,
          endsWithSoftHyphen: endsWithSoftHyphen,
        ),
      );
      prevEnd = end;
    }

    // Ensure the last line reaches totalChars and no trailing empty range
    // remains.
    if (lines.isNotEmpty && lines.last.end < totalChars) {
      final last = lines.removeLast();
      lines.add(
        _MeasuredLine(
          start: last.start,
          end: totalChars,
          top: last.top,
          bottom: math.max(last.bottom, totalPainterHeight),
        ),
      );
    }

    return _MeasuredText(
      totalChars: totalChars,
      lines: lines,
      minFirstHeight: minFirstHeight,
      breakOffsets: blockBreaks,
    );
  }

  TextStyle _runStyle(QuarkDocumentRun run, TextStyle base) {
    final raisedOrLowered = run.superscript || run.subscript || run.noteRef;
    return base.copyWith(
      fontWeight: run.bold ? FontWeight.bold : null,
      fontStyle: run.italic ? FontStyle.italic : null,
      fontFamily: run.code ? 'monospace' : null,
      fontSize: raisedOrLowered && base.fontSize != null
          ? base.fontSize! * 0.75
          : null,
      fontFeatures: run.superscript
          ? const [FontFeature.enable('sups')]
          : run.subscript
          ? const [FontFeature.enable('subs')]
          : null,
    );
  }

  double _measureAtomicHeight(QuarkDocumentBlock block) {
    final inner = _innerWidth(block);
    return switch (block) {
      QuarkDocumentImage() => _measureImageHeight(block, inner),
      QuarkDocumentTable() => _measureTableHeight(block, inner),
      QuarkDocumentSceneBreak() =>
        spacingSm * 2 +
            textScaler.scale(
              (text.body.fontSize ?? 16) * (text.body.height ?? 1.5),
            ),
      QuarkDocumentOmitted() => _measureOmittedHeight(block, inner),
      QuarkDocumentPageBreak() => 0,
      QuarkDocumentParagraph() => _measureParagraph(block).totalHeight,
      QuarkDocumentHeading() => _measureHeading(block).totalHeight + spacingSm,
      QuarkDocumentListItem() => _measureListItem(block).totalHeight,
    };
  }

  double _measureImageHeight(QuarkDocumentImage image, double innerWidth) {
    final canBuild = !image.external && image.part != null && hasImageBuilder;
    if (canBuild) {
      final w = image.width;
      final h = image.height;
      if (w != null && w > 0 && h != null && h > 0) {
        final scaled = innerWidth * (h / w);
        return math.min(pageHeight, scaled);
      }
      return math.min(pageHeight, math.min(innerWidth * 0.75, 360.0));
    }
    final label = image.external
        ? image.alt.isEmpty
              ? 'External image not shown'
              : '${image.alt} (external image not shown)'
        : image.alt.isEmpty
        ? 'Image not available'
        : image.alt;
    final textWidth = math.max(
      1.0,
      innerWidth - 2 - spacingLg * 2 - 24 - spacingSm,
    );
    final painter = TextPainter(
      text: TextSpan(text: label, style: text.body),
      textDirection: textDirection,
      textScaler: textScaler,
    )..layout(maxWidth: textWidth);
    final h = 2 + spacingLg * 2 + math.max(24.0, painter.height);
    painter.dispose();
    return math.min(pageHeight, h);
  }

  double _measureOmittedHeight(
    QuarkDocumentOmitted omitted,
    double innerWidth,
  ) {
    final textWidth = math.max(
      1.0,
      innerWidth - 2 - spacingMd * 2 - 24 - spacingSm,
    );
    final painter = TextPainter(
      text: TextSpan(text: '${omitted.what} not shown', style: text.body),
      textDirection: textDirection,
      textScaler: textScaler,
    )..layout(maxWidth: textWidth);
    final h = 2 + spacingMd * 2 + math.max(24.0, painter.height);
    painter.dispose();
    return math.min(pageHeight, h);
  }

  double _measureTableHeight(QuarkDocumentTable table, double innerWidth) {
    if (table.rows.isEmpty) return 0;
    var columnCount = 0;
    for (final row in table.rows) {
      var cols = 0;
      for (final cell in row.cells) {
        cols += cell.colSpan;
      }
      columnCount = math.max(columnCount, cols);
    }
    if (columnCount == 0) return 0;

    final tableWidth = math.max(
      innerWidth,
      columnCount * DocumentTableView.minColumnWidth,
    );
    final colWidth = tableWidth / columnCount;
    var totalHeight = 0.0;
    for (final row in table.rows) {
      var rowHeight = 0.0;
      for (final cell in row.cells) {
        final cellWidth = math.max(
          1.0,
          colWidth * cell.colSpan - 2 - spacingSm * 2,
        );
        var cellContentHeight = 0.0;
        for (var i = 0; i < cell.blocks.length; i++) {
          if (i > 0) cellContentHeight += spacingSm;
          cellContentHeight += _measureCellBlock(cell.blocks[i], cellWidth);
        }
        final cellHeight = 2 + spacingSm * 2 + cellContentHeight;
        // A cell spanning multiple rows shares its height across rows.
        rowHeight = math.max(rowHeight, cellHeight / cell.rowSpan);
      }
      totalHeight += rowHeight;
    }
    return math.min(pageHeight, totalHeight);
  }

  double _measureCellBlock(QuarkDocumentBlock block, double cellWidth) {
    return switch (block) {
      QuarkDocumentParagraph() => _measureRuns(
        runs: block.runs,
        baseStyle: text.body,
        align: text.alignFor(block.alignment),
        maxWidth: cellWidth,
        firstLineIndent: 0,
        allowHyphenation: false,
      ).totalHeight,
      QuarkDocumentHeading() =>
        _measureRuns(
              runs: block.runs,
              baseStyle: text.headings[block.level - 1],
              align: text.alignFor(block.alignment),
              maxWidth: cellWidth,
              firstLineIndent: 0,
              allowHyphenation: false,
            ).totalHeight +
            spacingSm,
      QuarkDocumentListItem() => _measureRuns(
        runs: block.runs,
        baseStyle: text.body,
        align: text.alignFor(block.alignment),
        maxWidth: math.max(1.0, cellWidth - spacingLg - spacingSm),
        firstLineIndent: 0,
        allowHyphenation: false,
      ).totalHeight,
      _ => textScaler.scale(
        (text.body.fontSize ?? 16) * (text.body.height ?? 1.5),
      ),
    };
  }

  static List<QuarkDocumentRun> _runsOf(QuarkDocumentBlock block) =>
      switch (block) {
        QuarkDocumentParagraph() => block.runs,
        QuarkDocumentListItem() => block.runs,
        QuarkDocumentHeading() => block.runs,
        _ => const [],
      };
}

class _MeasuredLine {
  const _MeasuredLine({
    required this.start,
    required this.end,
    required this.top,
    required this.bottom,
    this.endsWithSoftHyphen = false,
  });

  final int start;
  final int end;
  final double top;
  final double bottom;
  final bool endsWithSoftHyphen;
}

class _MeasuredText {
  const _MeasuredText({
    required this.totalChars,
    required this.lines,
    this.minFirstHeight = 0,
    this.breakOffsets = const [],
  });

  final int totalChars;
  final List<_MeasuredLine> lines;
  final double minFirstHeight;
  final List<int> breakOffsets;

  double get totalHeight => lines.isEmpty
      ? 0
      : math.max(minFirstHeight, lines.last.bottom - lines.first.top);

  double heightForRange(
    int firstLine,
    int lastLine, {
    double minFirstLineHeight = 0,
  }) {
    final raw = lines[lastLine].bottom - lines[firstLine].top;
    return firstLine == 0 ? math.max(minFirstLineHeight, raw) : raw;
  }
}
