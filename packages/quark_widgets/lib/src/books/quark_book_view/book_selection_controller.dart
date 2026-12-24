import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../models/book_highlight.dart';
import '../../models/book_locator.dart';
import '../../models/book_locator_range.dart';
import '../../models/book_selection.dart';
import '../quark_book_view.dart';
import 'book_selection_text.dart';

/// Measured screen geometry of the active selection in overlay coordinates.
@immutable
class BookSelectionGeometry {
  /// Creates overlay geometry for the active selection.
  const BookSelectionGeometry({
    required this.selectionRect,
    required this.startCaret,
    required this.endCaret,
  });

  /// Empty geometry when no part of the selection is currently visible.
  static const BookSelectionGeometry empty = BookSelectionGeometry(
    selectionRect: null,
    startCaret: null,
    endCaret: null,
  );

  /// Bounding box covering every visible highlighted rect on screen.
  final Rect? selectionRect;

  /// Caret rect at the start of the selection, or null if off-screen.
  final Rect? startCaret;

  /// Caret rect at the end of the selection, or null if off-screen.
  final Rect? endCaret;

  @override
  bool operator ==(Object other) =>
      other is BookSelectionGeometry &&
      other.selectionRect == selectionRect &&
      other.startCaret == startCaret &&
      other.endCaret == endCaret;

  @override
  int get hashCode => Object.hash(selectionRect, startCaret, endCaret);
}

/// Measured position for one margin note marker in overlay coordinates.
@immutable
class BookNoteMarkerGeometry {
  /// Creates margin-marker geometry for [highlight].
  const BookNoteMarkerGeometry({
    required this.highlight,
    required this.firstLineRect,
    required this.sliceBounds,
  });

  /// The highlight that carries the note.
  final BookHighlight highlight;

  /// The first visible line rect of [highlight] in overlay coordinates.
  final Rect firstLineRect;

  /// The text slice's bounds in overlay coordinates, used to place the marker
  /// in the margin beside the column.
  final Rect sliceBounds;

  @override
  bool operator ==(Object other) =>
      other is BookNoteMarkerGeometry &&
      other.highlight == highlight &&
      other.firstLineRect == firstLineRect &&
      other.sliceBounds == sliceBounds;

  @override
  int get hashCode => Object.hash(highlight, firstLineRect, sliceBounds);
}

/// Registration interface implemented by each mounted `BookSelectableSlice`.
abstract interface class BookSelectionSliceHandle {
  /// Chapter index of this slice.
  int get chapter;

  /// Block index of this slice within [chapter].
  int get blockIndex;

  /// Inclusive starting UTF-16 offset within the block's text.
  int get startOffset;

  /// Exclusive ending UTF-16 offset within the block's text.
  int get endOffset;

  /// Global bounding box of the slice's `RenderParagraph`, or null if not yet
  /// laid out.
  Rect? globalBounds();

  /// Bounding box of the slice's `RenderParagraph` in [ancestor] coordinates.
  Rect? boundsIn(RenderBox ancestor);

  /// Resolves [global] to the nearest character [BookLocator] in this slice.
  BookLocator? locatorAtGlobalOffset(Offset global);

  /// Resolves [global] to the word [BookLocatorRange] under it, or null.
  BookLocatorRange? wordRangeAtGlobalOffset(Offset global);

  /// Returns all highlight rects for [range] inside this slice, in [ancestor]
  /// coordinates.
  List<Rect> selectionRectsIn(RenderBox ancestor, BookLocatorRange range);

  /// Returns all highlight rects for [range] inside this slice, in global
  /// screen coordinates.
  List<Rect> globalRectsForRange(BookLocatorRange range);

  /// Returns the caret rect for [locator] in [ancestor] coordinates, or null if
  /// [locator] does not belong to this slice.
  Rect? caretRectIn(
    RenderBox ancestor,
    BookLocator locator, {
    required bool isStart,
  });
}

/// Coordinates active text selection and tapped highlight state across mounted
/// `BookSelectableSlice`s in both paged and scrolling modes of `QuarkBookView`.
class BookSelectionController extends ChangeNotifier {
  /// Creates a selection controller that notifies [onSelectionChanged] whenever
  /// the selected range or text changes.
  BookSelectionController({this.onSelectionChanged});

  /// Maximum distance (in logical pixels) from a slice's bounds that a direct
  /// long-press will snap to when selecting a word.
  static const double _wordHitTolerance = 20;

  /// Extra vertical padding applied when hit-testing taps on saved highlights.
  static const double _highlightTapPadding = 4;

  /// Called whenever [selection] changes to a new value or clears to null.
  ValueChanged<BookSelection?>? onSelectionChanged;

  /// Called when mounted slices change so overlays can refresh marker geometry.
  VoidCallback? onSlicesChanged;

  final Set<BookSelectionSliceHandle> _slices = {};

  BookLocator? _anchor;
  BookLocator? _extent;
  BookSelection? _selection;
  bool _isDragging = false;
  String? _activeHighlightId;

  /// The active non-collapsed selection, or null when nothing is selected.
  BookSelection? get selection => _selection;

  /// Whether a non-collapsed selection is currently active.
  bool get hasSelection => _selection != null;

  /// Whether the reader is currently dragging a selection or handle.
  bool get isDragging => _isDragging;

  /// The id of the highlight whose edit menu is currently open, or null.
  String? get activeHighlightId => _activeHighlightId;

  /// Whether a highlight edit menu is currently open.
  bool get hasActiveHighlight => _activeHighlightId != null;

  /// Registers a mounted slice so hit-testing and overlay geometry can see it.
  void registerSlice(BookSelectionSliceHandle slice) {
    if (_slices.add(slice)) onSlicesChanged?.call();
  }

  /// Removes a slice when it unmounts (for example on page turn or scroll).
  void unregisterSlice(BookSelectionSliceHandle slice) {
    if (_slices.remove(slice)) onSlicesChanged?.call();
  }

  /// Opens (or switches) the highlight edit menu for [highlightId], clearing
  /// any active text selection.
  void selectHighlight(String highlightId) {
    if (_selection != null || _isDragging) {
      _anchor = null;
      _extent = null;
      _isDragging = false;
      _setSelection(null);
    }
    if (_activeHighlightId == highlightId) return;
    _activeHighlightId = highlightId;
    notifyListeners();
  }

  /// Dismisses the active highlight edit menu, if any.
  void clearActiveHighlight() {
    if (_activeHighlightId == null) return;
    _activeHighlightId = null;
    notifyListeners();
  }

  /// Selects the word under [global] and enters drag mode so moving the finger
  /// after a long-press extends the selection smoothly. Returns `true` if a
  /// word was selected.
  bool selectWordAt(Offset global, BookChapterBuilder chapterBuilder) {
    final slice = _sliceNear(global, maxDistance: _wordHitTolerance);
    if (slice == null) return false;
    final range = slice.wordRangeAtGlobalOffset(global);
    if (range == null || range.isCollapsed) return false;
    final text = extractBookSelectionText(range, chapterBuilder);
    if (text.isEmpty) return false;

    _activeHighlightId = null;
    _anchor = range.start;
    _extent = range.end;
    _isDragging = true;
    _setSelection(BookSelection(range: range, text: text));
    return true;
  }

  /// Begins a pointer drag selection (such as mouse click-and-drag) anchored at
  /// [global].
  bool startDragAt(Offset global, BookChapterBuilder chapterBuilder) {
    final locator = locatorAtGlobalOffset(global);
    if (locator == null) return false;
    _activeHighlightId = null;
    _anchor = locator;
    _extent = locator;
    _isDragging = true;
    _setSelection(null);
    return true;
  }

  /// Extends the active drag selection to the character at [global].
  void updateDragTo(
    Offset global,
    BookChapterBuilder chapterBuilder, {
    bool keepNonCollapsed = false,
  }) {
    final anchor = _anchor;
    if (anchor == null) return;
    final target = locatorAtGlobalOffset(global);
    if (target == null) return;
    _extent = target;

    final range = BookLocatorRange.normalized(anchor, target);
    if (range.isCollapsed) {
      if (!keepNonCollapsed) _setSelection(null);
      return;
    }
    final text = extractBookSelectionText(range, chapterBuilder);
    if (text.isEmpty) {
      if (!keepNonCollapsed) _setSelection(null);
      return;
    }
    _setSelection(BookSelection(range: range, text: text));
  }

  /// Begins dragging either the start or end selection handle, fixing the
  /// opposite end as the anchor.
  void startHandleDrag({required bool isStart}) {
    final current = _selection;
    if (current == null) return;
    _anchor = isStart ? current.range.end : current.range.start;
    _extent = isStart ? current.range.start : current.range.end;
    _isDragging = true;
    notifyListeners();
  }

  /// Moves the dragged selection handle toward [global].
  void updateHandleDrag(Offset global, BookChapterBuilder chapterBuilder) {
    updateDragTo(global, chapterBuilder, keepNonCollapsed: true);
  }

  /// Finishes an active drag so the selection menu can appear.
  void endDrag() {
    if (!_isDragging) return;
    _isDragging = false;
    if (_selection == null) {
      _anchor = null;
      _extent = null;
    }
    notifyListeners();
  }

  /// Clears any active selection and notifies listeners.
  void clear() {
    if (_anchor == null &&
        _extent == null &&
        _selection == null &&
        !_isDragging) {
      return;
    }
    _anchor = null;
    _extent = null;
    _isDragging = false;
    _setSelection(null);
  }

  /// Returns the saved [BookHighlight] under [global], or null if the point
  /// does not land on any visible highlight.
  BookHighlight? highlightAtGlobalOffset(
    Offset global,
    List<BookHighlight> highlights,
  ) {
    if (highlights.isEmpty) return null;
    for (final slice in _slices) {
      final bounds = slice.globalBounds();
      if (bounds == null ||
          !bounds.inflate(_highlightTapPadding).contains(global)) {
        continue;
      }
      for (final highlight in highlights) {
        final rects = slice.globalRectsForRange(highlight.range);
        for (final rect in rects) {
          if (rect.inflate(_highlightTapPadding).contains(global)) {
            return highlight;
          }
        }
      }
    }
    return null;
  }

  /// Computes the bounding box covering [range] in [overlayBox] coordinates, or
  /// null if none of [range] is currently visible.
  Rect? computeRangeRect(RenderBox overlayBox, BookLocatorRange range) {
    if (!overlayBox.hasSize || !overlayBox.attached) return null;
    Rect? union;
    for (final slice in _orderedSlices()) {
      final rects = slice.selectionRectsIn(overlayBox, range);
      for (final rect in rects) {
        union = union == null ? rect : union.expandToInclude(rect);
      }
    }
    return union;
  }

  /// Computes the caret rect for [locator] in [overlayBox] coordinates, or
  /// null if [locator]'s slice is not currently mounted.
  Rect? computeLocatorRect(RenderBox overlayBox, BookLocator locator) {
    if (!overlayBox.hasSize || !overlayBox.attached) return null;
    for (final slice in _orderedSlices()) {
      final caret = slice.caretRectIn(overlayBox, locator, isStart: true);
      if (caret != null) return caret;
    }
    return null;
  }

  /// Computes margin note marker positions for every visible highlight carrying
  /// a note.
  List<BookNoteMarkerGeometry> computeNoteMarkers(
    RenderBox overlayBox,
    List<BookHighlight> highlights,
  ) {
    if (highlights.isEmpty || !overlayBox.hasSize || !overlayBox.attached) {
      return const [];
    }
    final ordered = _orderedSlices();
    final markers = <BookNoteMarkerGeometry>[];
    for (final highlight in highlights) {
      if (!highlight.hasNote) continue;
      for (final slice in ordered) {
        final rects = slice.selectionRectsIn(overlayBox, highlight.range);
        if (rects.isEmpty) continue;
        final sliceBounds = slice.boundsIn(overlayBox);
        if (sliceBounds == null) continue;
        markers.add(
          BookNoteMarkerGeometry(
            highlight: highlight,
            firstLineRect: rects.first,
            sliceBounds: sliceBounds,
          ),
        );
        // One margin marker per note, beside its first visible line.
        break;
      }
    }
    return markers;
  }

  /// Resolves [global] to the nearest character [BookLocator] across all
  /// currently mounted slices, preferring the column containing [global].
  BookLocator? locatorAtGlobalOffset(Offset global) {
    final slice = _sliceNear(global);
    if (slice == null) return null;
    final bounds = slice.globalBounds();
    if (bounds != null) {
      if (global.dy < bounds.top) {
        return BookLocator(
          chapter: slice.chapter,
          block: slice.blockIndex,
          offset: slice.startOffset,
        );
      }
      if (global.dy > bounds.bottom) {
        return BookLocator(
          chapter: slice.chapter,
          block: slice.blockIndex,
          offset: slice.endOffset,
        );
      }
    }
    return slice.locatorAtGlobalOffset(global);
  }

  /// Computes the bounding box and caret rects of the active selection within
  /// [overlayBox]'s coordinate space.
  BookSelectionGeometry computeOverlayGeometry(RenderBox overlayBox) {
    final current = _selection;
    if (current == null || !overlayBox.hasSize || !overlayBox.attached) {
      return BookSelectionGeometry.empty;
    }
    final range = current.range;
    Rect? union;
    Rect? startCaret;
    Rect? endCaret;

    for (final slice in _orderedSlices()) {
      final rects = slice.selectionRectsIn(overlayBox, range);
      for (final rect in rects) {
        union = union == null ? rect : union.expandToInclude(rect);
      }
      startCaret ??= slice.caretRectIn(overlayBox, range.start, isStart: true);
      endCaret ??= slice.caretRectIn(overlayBox, range.end, isStart: false);
    }

    return BookSelectionGeometry(
      selectionRect: union,
      startCaret: startCaret,
      endCaret: endCaret,
    );
  }

  List<BookSelectionSliceHandle> _orderedSlices() {
    final list = _slices.toList()
      ..sort((a, b) {
        if (a.chapter != b.chapter) return a.chapter.compareTo(b.chapter);
        if (a.blockIndex != b.blockIndex) {
          return a.blockIndex.compareTo(b.blockIndex);
        }
        return a.startOffset.compareTo(b.startOffset);
      });
    return list;
  }

  BookSelectionSliceHandle? _sliceNear(Offset global, {double? maxDistance}) {
    BookSelectionSliceHandle? best;
    var bestScore = double.infinity;
    for (final slice in _slices) {
      final rect = slice.globalBounds();
      if (rect == null || rect.isEmpty) continue;
      if (rect.contains(global)) return slice;
      final dx = global.dx < rect.left
          ? rect.left - global.dx
          : (global.dx > rect.right ? global.dx - rect.right : 0.0);
      final dy = global.dy < rect.top
          ? rect.top - global.dy
          : (global.dy > rect.bottom ? global.dy - rect.bottom : 0.0);
      if (maxDistance != null && math.sqrt(dx * dx + dy * dy) > maxDistance) {
        continue;
      }
      // Weight horizontal column distance higher so two-page spreads keep
      // drags in the column the pointer sits in even inside paragraph gaps.
      final score = dx * 4 + dy;
      if (score < bestScore) {
        bestScore = score;
        best = slice;
      }
    }
    return best;
  }

  void _setSelection(BookSelection? next) {
    final changed = _selection != next;
    _selection = next;
    notifyListeners();
    if (changed) onSelectionChanged?.call(next);
  }
}
