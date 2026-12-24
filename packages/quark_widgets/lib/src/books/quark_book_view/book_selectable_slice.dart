import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable, listEquals;
import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';

import '../../document_view/quark_document.dart';
import '../../document_view/quark_document_view/document_run_text.dart';
import '../../models/book_highlight.dart';
import '../../models/book_hyphenation.dart';
import '../../models/book_locator.dart';
import '../../models/book_locator_range.dart';
import '../../models/book_read_aloud_highlight.dart';
import '../../theme/quark_reader_palette.dart';
import '../../theme/quark_tokens.dart';
import 'book_hyphenation_runs.dart';
import 'book_selection_controller.dart';
import 'book_selection_scope.dart';
import 'book_selection_text.dart';

/// Paints saved passage highlights, search-match highlights, and the active
/// selection fill behind a
/// `BookSelectableSlice`'s text.
///
/// Painting behind the child ensures opaque reader palette selection colors
/// (such as `QuarkReaderPalettes.standard.sepia.selection`) and palette
/// highlight tokens never obscure the foreground text.
class BookSliceHighlightPainter extends CustomPainter {
  /// Creates a highlight painter listening directly to [controller] and
  /// optional [readAloudHighlight].
  BookSliceHighlightPainter({
    required this.controller,
    required this.color,
    required this.rectsForRange,
    this.highlightedRange,
    this.highlightColor,
    this.highlights = const [],
    this.highlightColors = const [],
    this.readAloudHighlight,
    this.readAloudSentenceColor,
    this.readAloudWordColor,
  }) : super(
         repaint: readAloudHighlight == null
             ? controller
             : Listenable.merge([controller, readAloudHighlight]),
       );

  /// Selection controller whose changes trigger a lightweight repaint.
  final BookSelectionController controller;

  /// Selection fill color from the active reader palette / theme.
  final Color color;

  /// Active search match range to highlight, or null for none.
  final BookLocatorRange? highlightedRange;

  /// Fill color used for [highlightedRange].
  final Color? highlightColor;

  /// Saved highlights intersecting or near this slice.
  final List<BookHighlight> highlights;

  /// Four palette highlight colors in `BookHighlightColor` order.
  final List<Color> highlightColors;

  /// Repaint-only Read Aloud sentence and word highlight (#4912).
  final ValueListenable<BookReadAloudHighlight?>? readAloudHighlight;

  /// Palette-safe behind-text tint for the active spoken sentence.
  final Color? readAloudSentenceColor;

  /// Palette-safe behind-text tint for the active spoken word.
  final Color? readAloudWordColor;

  /// Resolves the slice's local highlight rects for a locator range.
  final List<Rect> Function(BookLocatorRange range) rectsForRange;

  static const Radius _highlightRadius = Radius.circular(2);

  void _paintRange(Canvas canvas, BookLocatorRange range, Color fill) {
    final rects = rectsForRange(range);
    if (rects.isEmpty) return;
    final paint = Paint()..color = fill;
    for (final rect in rects) {
      canvas.drawRRect(RRect.fromRectAndRadius(rect, _highlightRadius), paint);
    }
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (highlights.isNotEmpty && highlightColors.isNotEmpty) {
      for (final highlight in highlights) {
        _paintRange(
          canvas,
          highlight.range,
          highlightColors[highlight.color.index % highlightColors.length],
        );
      }
    }
    final match = highlightedRange;
    final matchColor = highlightColor;
    if (match != null && matchColor != null) {
      _paintRange(canvas, match, matchColor);
    }
    final spoken = readAloudHighlight?.value;
    if (spoken != null) {
      final sentence = spoken.sentenceRange;
      final sentenceColor = readAloudSentenceColor;
      if (sentence != null && sentenceColor != null) {
        _paintRange(canvas, sentence, sentenceColor);
      }
      final word = spoken.wordRange;
      final wordColor = readAloudWordColor;
      if (word != null && wordColor != null) {
        _paintRange(canvas, word, wordColor);
      }
    }
    final selection = controller.selection;
    if (selection == null) return;
    final rects = rectsForRange(selection.range);
    if (rects.isEmpty) return;
    final paint = Paint()..color = color;
    for (final rect in rects) {
      canvas.drawRect(rect, paint);
    }
  }

  @override
  bool shouldRepaint(BookSliceHighlightPainter oldDelegate) =>
      oldDelegate.controller != controller ||
      oldDelegate.color != color ||
      oldDelegate.highlightedRange != highlightedRange ||
      oldDelegate.highlightColor != highlightColor ||
      oldDelegate.readAloudHighlight != readAloudHighlight ||
      oldDelegate.readAloudSentenceColor != readAloudSentenceColor ||
      oldDelegate.readAloudWordColor != readAloudWordColor ||
      !listEquals(oldDelegate.highlights, highlights) ||
      !listEquals(oldDelegate.highlightColors, highlightColors) ||
      oldDelegate.rectsForRange != rectsForRange;
}

/// Wraps one rendered text block or page slice inside `QuarkBookView` so it
/// participates in locator-based text selection and paints its selection fill
/// directly behind the text.
class BookSelectableSlice extends StatefulWidget {
  /// Creates a selectable slice for [chapter] block [blockIndex] beginning at
  /// [startOffset].
  const BookSelectableSlice({
    required this.chapter,
    required this.blockIndex,
    required this.runs,
    required this.child,
    this.startOffset = 0,
    this.hasFirstLineIndent = false,
    this.hyphenator,
    this.textAlign = TextAlign.start,
    this.isHeading = false,
    this.hyphenBreakOffsets,
    this.register = true,
    super.key,
  });

  /// Chapter index in reading order.
  final int chapter;

  /// Block index in [chapter].
  final int blockIndex;

  /// Starting UTF-16 offset within the block's text.
  final int startOffset;

  /// Styled runs rendered inside [child].
  final List<QuarkDocumentRun> runs;

  /// Whether `DocumentRunText` prepended a first-line indent `WidgetSpan`.
  final bool hasFirstLineIndent;

  /// Optional layout-time hyphenator matching `DocumentRunText` so rendered
  /// soft hyphens map back to exact canonical offsets (#4858).
  final BookHyphenator? hyphenator;

  /// Effective text alignment of this block.
  final TextAlign textAlign;

  /// Whether this slice belongs to a heading (never auto-hyphenated).
  final bool isHeading;

  /// Pre-computed canonical UTF-16 break offsets relative to [startOffset] for
  /// a split page slice, or null to compute from [hyphenator].
  final List<int>? hyphenBreakOffsets;

  /// Whether this slice registers with the selection controller for
  /// hit-testing and overlay geometry (false for sliding-out page snapshots).
  final bool register;

  /// The rendered block or slice widget.
  final Widget child;

  @override
  State<BookSelectableSlice> createState() => _BookSelectableSliceState();
}

class _BookSelectableSliceState extends State<BookSelectableSlice>
    implements BookSelectionSliceHandle {
  BookSelectionController? _controller;
  List<BookHighlight> _highlights = const [];
  late String _plainText;
  late int _endOffset;
  List<int>? _pToBlock;
  List<int>? _blockToPStart;
  List<int>? _blockToPEnd;

  @override
  int get chapter => widget.chapter;

  @override
  int get blockIndex => widget.blockIndex;

  @override
  int get startOffset => widget.startOffset;

  @override
  int get endOffset => _endOffset;

  @override
  void initState() {
    super.initState();
    _rebuildTextCache();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final scope = BookSelectionScope.maybeOfScope(context);
    final next = scope?.controller;
    _highlights = scope?.highlights ?? const [];
    if (next != _controller) {
      _controller?.unregisterSlice(this);
      _controller = next;
      if (widget.register) _controller?.registerSlice(this);
    }
  }

  @override
  void didUpdateWidget(BookSelectableSlice oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.runs != widget.runs ||
        oldWidget.startOffset != widget.startOffset ||
        oldWidget.hasFirstLineIndent != widget.hasFirstLineIndent ||
        oldWidget.hyphenator != widget.hyphenator ||
        oldWidget.textAlign != widget.textAlign ||
        oldWidget.isHeading != widget.isHeading ||
        !listEquals(oldWidget.hyphenBreakOffsets, widget.hyphenBreakOffsets)) {
      _rebuildTextCache();
    }
    if (oldWidget.register != widget.register) {
      if (widget.register) {
        _controller?.registerSlice(this);
      } else {
        _controller?.unregisterSlice(this);
      }
    }
  }

  @override
  void dispose() {
    _controller?.unregisterSlice(this);
    super.dispose();
  }

  void _rebuildTextCache() {
    final buffer = StringBuffer();
    for (final run in widget.runs) {
      buffer.write(run.text);
    }
    _plainText = buffer.toString();
    _endOffset = widget.startOffset + _plainText.length;

    final breaks =
        widget.hyphenBreakOffsets ??
        bookHyphenateBlockBreakOffsets(
          runs: widget.runs,
          hyphenator: widget.hyphenator,
          textAlign: widget.textAlign,
          isHeading: widget.isHeading,
        );
    final hasSmallCaps = widget.runs.any((r) => r.smallCaps);
    if (breaks.isEmpty && !hasSmallCaps) {
      _pToBlock = null;
      _blockToPStart = null;
      _blockToPEnd = null;
      return;
    }

    final displayRuns = bookApplyHyphenBreaks(widget.runs, breaks);
    final pToBlock = <int>[if (widget.hasFirstLineIndent) widget.startOffset];
    final blockToPStart = List<int>.filled(_plainText.length + 1, 0);
    final blockToPEnd = List<int>.filled(_plainText.length + 1, 0);
    var pCur = widget.hasFirstLineIndent ? 1 : 0;
    var localCur = 0;
    var endAlreadyPinned = false;

    for (final item in displayRuns) {
      final run = item.run;
      final bLen = run.text.length;
      if (run.isLink) {
        for (var i = 0; i < bLen; i++) {
          blockToPStart[localCur + i] = pCur;
          if (i > 0 || !endAlreadyPinned) {
            blockToPEnd[localCur + i] = i == 0 ? pCur : pCur + 1;
          }
        }
        endAlreadyPinned = false;
        pToBlock.add(widget.startOffset + localCur);
        pCur += 1;
        localCur += bLen;
        continue;
      }

      final inserted = item.insertedOffsets;
      var insIdx = 0;
      if (!run.smallCaps) {
        for (var i = 0; i < bLen; i++) {
          if (i > 0 || !endAlreadyPinned) {
            blockToPEnd[localCur + i] = pCur;
          }
          endAlreadyPinned = false;
          while (insIdx < inserted.length && inserted[insIdx] == i) {
            pToBlock.add(widget.startOffset + localCur + i);
            pCur++;
            insIdx++;
          }
          blockToPStart[localCur + i] = pCur;
          pToBlock.add(widget.startOffset + localCur + i);
          pCur++;
        }
        // Any boundary soft hyphen placed at the end of this run sits after
        // the run's last character (so isEnd at runEnd stops before it, while
        // isStart of the next run lands after it).
        if (insIdx < inserted.length) {
          blockToPEnd[localCur + bLen] = pCur;
          endAlreadyPinned = true;
          while (insIdx < inserted.length) {
            pToBlock.add(widget.startOffset + localCur + bLen);
            pCur++;
            insIdx++;
          }
        }
      } else {
        var runLocal = 0;
        for (final char in run.text.characters) {
          final charLen = char.length;
          if (runLocal > 0 || !endAlreadyPinned) {
            blockToPEnd[localCur + runLocal] = pCur;
          }
          endAlreadyPinned = false;
          while (insIdx < inserted.length && inserted[insIdx] == runLocal) {
            pToBlock.add(widget.startOffset + localCur + runLocal);
            pCur++;
            insIdx++;
          }
          final upper = char.toUpperCase();
          final emittedLen = char != upper ? upper.length : charLen;
          for (var c = 0; c < charLen; c++) {
            blockToPStart[localCur + runLocal + c] = pCur;
            if (c > 0) blockToPEnd[localCur + runLocal + c] = pCur;
          }
          for (var k = 0; k < emittedLen; k++) {
            pToBlock.add(widget.startOffset + localCur + runLocal);
            pCur++;
          }
          runLocal += charLen;
        }
        if (insIdx < inserted.length) {
          blockToPEnd[localCur + bLen] = pCur;
          endAlreadyPinned = true;
          while (insIdx < inserted.length) {
            pToBlock.add(widget.startOffset + localCur + bLen);
            pCur++;
            insIdx++;
          }
        }
      }
      localCur += bLen;
    }

    pToBlock.add(_endOffset);
    blockToPStart[_plainText.length] = pCur;
    if (!endAlreadyPinned) {
      blockToPEnd[_plainText.length] = pCur;
    }
    _pToBlock = pToBlock;
    _blockToPStart = blockToPStart;
    _blockToPEnd = blockToPEnd;
  }

  /// Finds the `RenderParagraph` rendered by the slice's `DocumentRunText`
  /// (skipping decorative widgets such as list-item markers).
  RenderParagraph? _findRunTextParagraph() {
    if (!mounted) return null;
    Element? runTextElement;
    void findRunText(Element element) {
      if (runTextElement != null) return;
      if (element.widget is DocumentRunText) {
        runTextElement = element;
        return;
      }
      element.visitChildren(findRunText);
    }

    context.visitChildElements(findRunText);
    final root = runTextElement;
    if (root == null) return null;

    RenderParagraph? paragraph;
    void findParagraph(Element element) {
      if (paragraph != null) return;
      final ro = element.renderObject;
      if (ro is RenderParagraph) {
        paragraph = ro;
        return;
      }
      element.visitChildren(findParagraph);
    }

    root.visitChildren(findParagraph);
    if (paragraph == null || !paragraph!.hasSize || !paragraph!.attached) {
      return null;
    }
    return paragraph;
  }

  int _paragraphIndexToBlockOffset(int pIndex) {
    final map = _pToBlock;
    if (map != null) {
      if (pIndex <= 0) return widget.startOffset;
      if (pIndex >= map.length) return _endOffset;
      return map[pIndex];
    }
    final prefix = widget.hasFirstLineIndent ? 1 : 0;
    if (pIndex <= prefix) return widget.startOffset;
    var pCur = prefix;
    var bCur = widget.startOffset;
    for (final run in widget.runs) {
      final bLen = run.text.length;
      final pLen = run.isLink ? 1 : bLen;
      if (pIndex <= pCur + pLen) {
        if (run.isLink) {
          return pIndex == pCur ? bCur : bCur + bLen;
        }
        return bCur + (pIndex - pCur).clamp(0, bLen);
      }
      pCur += pLen;
      bCur += bLen;
    }
    return bCur;
  }

  int _blockOffsetToParagraphIndex(int blockOffset, {required bool isEnd}) {
    final map = isEnd ? _blockToPEnd : _blockToPStart;
    if (map != null) {
      final local = (blockOffset - widget.startOffset).clamp(
        0,
        _plainText.length,
      );
      return map[local];
    }
    final prefix = widget.hasFirstLineIndent ? 1 : 0;
    if (blockOffset <= widget.startOffset) return prefix;
    var pCur = prefix;
    var bCur = widget.startOffset;
    for (final run in widget.runs) {
      final bLen = run.text.length;
      final pLen = run.isLink ? 1 : bLen;
      if (blockOffset <= bCur + bLen) {
        if (run.isLink) {
          if (blockOffset == bCur) return pCur;
          if (blockOffset == bCur + bLen) return pCur + 1;
          return isEnd ? pCur + 1 : pCur;
        }
        return pCur + (blockOffset - bCur).clamp(0, pLen);
      }
      pCur += pLen;
      bCur += bLen;
    }
    return pCur;
  }

  (int, int)? _localRangeFor(BookLocatorRange range) {
    final sliceStart = BookLocator(
      chapter: chapter,
      block: blockIndex,
      offset: startOffset,
    );
    final sliceEnd = BookLocator(
      chapter: chapter,
      block: blockIndex,
      offset: endOffset,
    );
    if (range.end.compareTo(sliceStart) <= 0 ||
        range.start.compareTo(sliceEnd) >= 0) {
      return null;
    }
    final localStart = range.start.compareTo(sliceStart) <= 0
        ? startOffset
        : range.start.offset.clamp(startOffset, endOffset);
    final localEnd = range.end.compareTo(sliceEnd) >= 0
        ? endOffset
        : range.end.offset.clamp(startOffset, endOffset);
    if (localEnd <= localStart) return null;
    return (localStart, localEnd);
  }

  List<Rect> _rectsForRange(BookLocatorRange range, {RenderBox? ancestor}) {
    final localRange = _localRangeFor(range);
    if (localRange == null) return const [];
    final paragraph = _findRunTextParagraph();
    if (paragraph == null) return const [];
    final pStart = _blockOffsetToParagraphIndex(localRange.$1, isEnd: false);
    final pEnd = _blockOffsetToParagraphIndex(localRange.$2, isEnd: true);
    if (pEnd <= pStart) return const [];
    final boxes = paragraph.getBoxesForSelection(
      TextSelection(baseOffset: pStart, extentOffset: pEnd),
    );
    if (boxes.isEmpty) return const [];
    final origin = paragraph.localToGlobal(Offset.zero, ancestor: ancestor);
    return [
      for (final box in boxes)
        Rect.fromLTRB(
          box.left + origin.dx,
          box.top + origin.dy,
          box.right + origin.dx,
          box.bottom + origin.dy,
        ),
    ];
  }

  List<Rect> _localHighlightRects(BookLocatorRange range) {
    final selfBox = context.findRenderObject();
    if (selfBox is! RenderBox || !selfBox.hasSize) return const [];
    return _rectsForRange(range, ancestor: selfBox);
  }

  @override
  Rect? globalBounds() {
    final paragraph = _findRunTextParagraph();
    if (paragraph == null) return null;
    final topLeft = paragraph.localToGlobal(Offset.zero);
    return topLeft & paragraph.size;
  }

  @override
  Rect? boundsIn(RenderBox ancestor) {
    final paragraph = _findRunTextParagraph();
    if (paragraph == null) return null;
    final topLeft = paragraph.localToGlobal(Offset.zero, ancestor: ancestor);
    return topLeft & paragraph.size;
  }

  @override
  List<Rect> globalRectsForRange(BookLocatorRange range) =>
      _rectsForRange(range);

  @override
  BookLocator? locatorAtGlobalOffset(Offset global) {
    final paragraph = _findRunTextParagraph();
    if (paragraph == null) return null;
    final local = paragraph.globalToLocal(global);
    final clamped = Offset(
      local.dx.clamp(0.0, math.max(0.0, paragraph.size.width)),
      local.dy.clamp(0.0, math.max(0.0, paragraph.size.height)),
    );
    final pos = paragraph.getPositionForOffset(clamped);
    final blockOffset = _paragraphIndexToBlockOffset(pos.offset);
    return BookLocator(
      chapter: chapter,
      block: blockIndex,
      offset: blockOffset,
    );
  }

  @override
  BookLocatorRange? wordRangeAtGlobalOffset(Offset global) {
    if (_plainText.isEmpty) return null;
    final locator = locatorAtGlobalOffset(global);
    if (locator == null) return null;
    final localIndex = (locator.offset - startOffset).clamp(
      0,
      _plainText.length,
    );
    final word = bookWordRangeAt(_plainText, localIndex);
    if (word == null) return null;
    return BookLocatorRange(
      start: BookLocator(
        chapter: chapter,
        block: blockIndex,
        offset: startOffset + word.$1,
      ),
      end: BookLocator(
        chapter: chapter,
        block: blockIndex,
        offset: startOffset + word.$2,
      ),
    );
  }

  @override
  List<Rect> selectionRectsIn(RenderBox ancestor, BookLocatorRange range) =>
      _rectsForRange(range, ancestor: ancestor);

  @override
  Rect? caretRectIn(
    RenderBox ancestor,
    BookLocator locator, {
    required bool isStart,
  }) {
    if (locator.chapter != chapter || locator.block != blockIndex) return null;
    // Start handle sits at [startOffset, endOffset); end handle sits at
    // (startOffset, endOffset] so a boundary between split slices owns each
    // handle unambiguously.
    final matches = isStart
        ? (locator.offset >= startOffset && locator.offset < endOffset)
        : (locator.offset > startOffset && locator.offset <= endOffset);
    if (!matches) return null;
    final paragraph = _findRunTextParagraph();
    if (paragraph == null) return null;

    final delta = paragraph.localToGlobal(Offset.zero, ancestor: ancestor);
    final pIndex = _blockOffsetToParagraphIndex(
      locator.offset,
      isEnd: !isStart,
    );
    final pLen = paragraph.text.toPlainText().length;
    final boxStart = isStart ? pIndex : math.max(0, pIndex - 1);
    final boxEnd = isStart ? math.min(pLen, pIndex + 1) : pIndex;
    if (boxEnd > boxStart) {
      final boxes = paragraph.getBoxesForSelection(
        TextSelection(baseOffset: boxStart, extentOffset: boxEnd),
      );
      if (boxes.isNotEmpty) {
        final box = isStart ? boxes.first : boxes.last;
        final x = (isStart ? box.left : box.right) + delta.dx;
        return Rect.fromLTRB(x, box.top + delta.dy, x, box.bottom + delta.dy);
      }
    }

    final pos = TextPosition(
      offset: pIndex,
      affinity: isStart ? TextAffinity.downstream : TextAffinity.upstream,
    );
    final caretOffset = paragraph.getOffsetForCaret(pos, Rect.zero);
    final caretHeight = paragraph.getFullHeightForCaret(pos);
    return Rect.fromLTWH(
      caretOffset.dx + delta.dx,
      caretOffset.dy + delta.dy,
      0,
      caretHeight,
    );
  }

  @override
  Widget build(BuildContext context) {
    final controller = _controller;
    if (controller == null) return widget.child;
    final tokens = QuarkTokens.of(context);
    final selectionColor =
        Theme.of(context).textSelectionTheme.selectionColor ??
        tokens.primary.withValues(alpha: 0.25);
    final highlightedRange = BookSelectionScope.maybeHighlightOf(context);
    final readAloudHighlight = BookSelectionScope.maybeReadAloudHighlightOf(
      context,
    );
    final readAloudColors = readAloudHighlight == null
        ? null
        : QuarkReaderPalette.readAloudColorsOf(context);
    final sliceHighlights = [
      for (final highlight in _highlights)
        if (_localRangeFor(highlight.range) != null) highlight,
    ];
    final highlightColors = sliceHighlights.isEmpty
        ? const <Color>[]
        : QuarkReaderPalette.highlightsOf(context);
    return CustomPaint(
      painter: BookSliceHighlightPainter(
        controller: controller,
        color: selectionColor,
        highlightedRange: highlightedRange,
        highlightColor: tokens.warning.withValues(alpha: 0.35),
        highlights: sliceHighlights,
        highlightColors: highlightColors,
        readAloudHighlight: readAloudHighlight,
        readAloudSentenceColor: readAloudColors?.sentence,
        readAloudWordColor: readAloudColors?.word,
        rectsForRange: _localHighlightRects,
      ),
      child: widget.child,
    );
  }
}
