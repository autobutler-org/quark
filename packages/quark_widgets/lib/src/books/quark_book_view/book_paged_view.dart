import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/gestures.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../document_view/quark_document.dart';
import '../../document_view/quark_document_view.dart';
import '../../layout/quark_bar_icon_button.dart';
import '../../layout/quark_display_features.dart';
import '../../models/book_chapter.dart';
import '../../models/book_highlight.dart';
import '../../models/book_highlight_color.dart';
import '../../models/book_locator.dart';
import '../../models/book_locator_range.dart';
import '../../models/book_page_animation.dart';
import '../../models/book_page_metrics.dart';
import '../../models/book_read_aloud_highlight.dart';
import '../../models/book_reader_style.dart';
import '../../models/book_selection.dart';
import '../../models/book_selection_action.dart';
import '../../models/reader_tap_layout.dart';
import '../../models/reading_ruler.dart';
import '../../theme/quark_reader_palette.dart';
import '../../theme/quark_tokens.dart';
import '../../theme/reduce_motion.dart';
import '../book_document_text_style.dart';
import '../quark_book_view.dart';
import '../quark_reading_ruler.dart';
import '../quark_reading_ruler/reading_ruler_geometry.dart';
import 'book_chapter_paginator.dart';
import 'book_chapter_placeholder.dart';
import 'book_page.dart';
import 'book_page_column.dart';
import 'book_selection_controller.dart';
import 'book_selection_overlay.dart';
import 'book_selection_scope.dart';

/// Callbacks a `BookPagedView` registers with its parent `QuarkBookView` so
/// `QuarkBookViewController` can drive it.
typedef BookPagedActions = ({
  void Function(BookLocator locator) jumpTo,
  void Function(BookLocator locator, {bool reducedMotion}) ensureLocatorVisible,
  VoidCallback nextPage,
  VoidCallback previousPage,
});

/// Snapshot of a rendered spread captured when sliding out during a page turn.
class _SpreadSnapshot {
  const _SpreadSnapshot({
    required this.chapter,
    required this.leftPage,
    required this.rightPage,
    required this.leftNextStart,
    required this.rightNextStart,
    required this.twoPages,
    required this.showFooter,
  });

  final int chapter;
  final BookPage? leftPage;
  final BookPage? rightPage;
  final BookLocator? leftNextStart;
  final BookLocator? rightNextStart;
  final bool twoPages;
  final bool showFooter;
}

/// Resolved geometry for one paged viewport layout.
class _PageMetrics {
  const _PageMetrics({
    required this.viewportWidth,
    required this.viewportHeight,
    required this.twoPages,
    required this.columnGap,
    required this.maxLineWidth,
    required this.contentWidth,
    required this.verticalPadding,
    required this.pageHeight,
    required this.textScale,
    required this.textDirection,
    required this.tokens,
    required this.textTheme,
    this.startColumnWidth,
  });

  final double viewportWidth;
  final double viewportHeight;
  final bool twoPages;
  final double columnGap;
  final double maxLineWidth;
  final double contentWidth;
  final double verticalPadding;
  final double pageHeight;
  final double textScale;
  final TextDirection textDirection;
  final QuarkTokens tokens;
  final TextTheme textTheme;
  final double? startColumnWidth;

  int get spreadSize => twoPages ? 2 : 1;
}

/// The paged reading surface of `QuarkBookView`: cuts chapters lazily in
/// frame-chunked slices, shows two pages side by side past
/// [QuarkBookView.twoPageBreakpoint], turns pages by tap (as [tapLayout]
/// says), swipe, keyboard, or visible buttons, moves them as [pageAnimation]
/// says, and honors reduced motion.
class BookPagedView extends StatefulWidget {
  /// Creates a paged book surface.
  const BookPagedView({
    required this.chapterCount,
    required this.chapterBuilder,
    required this.style,
    required this.showPageControls,
    required this.onActionsRegistered,
    required this.selectionController,
    this.tapToTurn = true,
    this.tapLayout = ReaderTapLayout.standard,
    this.tapEdgeFraction = QuarkBookView.defaultTapEdgeFraction,
    this.pageAnimation = BookPageAnimation.slide,
    this.highlights = const [],
    this.bookmarks = const [],
    this.selectionActionsBuilder,
    this.highlightedRange,
    this.readAloudHighlight,
    this.onHighlightColorChanged,
    this.onHighlightNoteTap,
    this.onHighlightCopy,
    this.onHighlightRemove,
    this.initialLocator,
    this.onLocatorChanged,
    this.onVisibleRangeChanged,
    this.onPageMetricsChanged,
    this.onReachedEnd,
    this.onChaptersNeeded,
    this.onRetryChapter,
    this.onRunTap,
    this.onImageTap,
    this.imageBuilder,
    this.footer,
    this.readingRuler = ReadingRulerSettings.off,
    this.palette,
    super.key,
  });

  /// The number of chapters in reading order.
  final int chapterCount;

  /// Supplies each chapter's loading, loaded, or failed state.
  final BookChapterBuilder chapterBuilder;

  /// The reader's text and margin style.
  final BookReaderStyle style;

  /// Whether visible Previous and Next page buttons are shown.
  final bool showPageControls;

  /// Whether tapping a side area of the page turns pages; disabled while
  /// hands-free auto-advance uses page taps to pause and resume (#4915).
  final bool tapToTurn;

  /// Which way a tap on each side area turns the page.
  final ReaderTapLayout tapLayout;

  /// The share of the width each side tap area takes.
  final double tapEdgeFraction;

  /// How the page moves when it turns; reduced motion overrides it.
  final BookPageAnimation pageAnimation;

  /// Registers controller callbacks with the parent `QuarkBookView`.
  final void Function(BookPagedActions? actions) onActionsRegistered;

  /// Coordinates active text selection across slices and page turns.
  final BookSelectionController selectionController;

  /// Saved highlights drawn behind matching text slices.
  final List<BookHighlight> highlights;

  /// Saved bookmark locators; any page containing one shows a corner ribbon.
  final List<BookLocator> bookmarks;

  /// Builds actions for `QuarkBookSelectionMenu` when text is selected.
  final List<BookSelectionAction> Function(BookSelection selection)?
  selectionActionsBuilder;

  /// An active search match highlighted on the page, or null for none.
  final BookLocatorRange? highlightedRange;

  /// Repaint-only live Read Aloud sentence and word highlight (#4912).
  final ValueListenable<BookReadAloudHighlight?>? readAloudHighlight;

  /// Called when the reader picks a new color in the highlight edit menu.
  final void Function(BookHighlight highlight, BookHighlightColor color)?
  onHighlightColorChanged;

  /// Called when the reader taps Note on a highlight or its margin marker.
  final ValueChanged<BookHighlight>? onHighlightNoteTap;

  /// Called when the reader taps Copy in the highlight edit menu.
  final ValueChanged<BookHighlight>? onHighlightCopy;

  /// Called when the reader taps Remove in the highlight edit menu.
  final ValueChanged<BookHighlight>? onHighlightRemove;

  /// Starting locator; null opens at the start of chapter 0.
  final BookLocator? initialLocator;

  /// Called when the user moves to a new page or jumps to a locator.
  final ValueChanged<BookLocator>? onLocatorChanged;

  /// Called with the visible spread's locator range whenever it changes.
  final ValueChanged<BookLocatorRange>? onVisibleRangeChanged;

  /// Called when the current page index or paginated chapter page counts
  /// change for the active layout.
  final ValueChanged<BookPageMetrics>? onPageMetricsChanged;

  /// Called once when the last page of the last chapter is reached.
  final VoidCallback? onReachedEnd;

  /// Called with the chapter window `[first, last]` on or next to the screen.
  final void Function(int first, int last)? onChaptersNeeded;

  /// Called when Retry is tapped on a failed chapter.
  final ValueChanged<int>? onRetryChapter;

  /// Called when a link or note reference run is tapped.
  final ValueChanged<QuarkDocumentRun>? onRunTap;

  /// Called when an embedded image is tapped.
  final ValueChanged<QuarkDocumentImage>? onImageTap;

  /// Builds an embedded image from its package part.
  final QuarkDocumentImageBuilder? imageBuilder;

  /// Shown after the final page of the last chapter; null leaves the book
  /// ending at its last page.
  final Widget? footer;

  /// Settings for the optional reading ruler overlay.
  final ReadingRulerSettings readingRuler;

  /// The active reader palette used to color the reading ruler.
  final QuarkReaderPalette? palette;

  @override
  State<BookPagedView> createState() => _BookPagedViewState();
}

class _BookPagedViewState extends State<BookPagedView>
    with SingleTickerProviderStateMixin {
  static const int _maxCachedChapters = 16;
  static const double _minTwoPageColumnWidth = 200;
  static const int _immediateLookaheadPages = 2;
  static const double _edgeTurnMargin = 32;
  static const Duration _edgeTurnDelay = Duration(milliseconds: 350);
  static const Duration _edgeTurnRepeatDelay = Duration(milliseconds: 600);

  late final AnimationController _slideController = AnimationController(
    vsync: this,
    duration: QuarkBookView.turnDuration,
  )..addStatusListener(_onSlideStatus);
  final FocusNode _focusNode = FocusNode(debugLabel: 'QuarkBookView');
  final GlobalKey _surfaceKey = GlobalKey();
  final GlobalKey _firstSliceKey = GlobalKey(
    debugLabel: 'QuarkBookViewFirstSlice',
  );
  bool _focusInPageControls = false;
  bool _focusTurnPending = false;

  Offset? _mouseDownGlobal;
  bool _mouseDragActive = false;
  Offset? _lastDragGlobal;
  Timer? _edgeTurnTimer;
  int _edgeTurnDirection = 0;

  // LRU cache of incremental chapter layouts keyed by (chapter, blocks, style,
  // size).
  final _cache = <BookPageLayoutKey, BookChapterPaginator>{};

  // Active chapter layouts resolved during the latest build for the current
  // and adjacent chapters, used by frame-chunked background pagination without
  // re-invoking chapterBuilder outside build.
  final _activeLayouts = <int, BookChapterPaginator>{};

  late int _chapter;
  int _pageIndex = 0;
  late BookLocator _anchorLocator;
  bool _landAtChapterEnd = false;

  // Tracks the last layout signature resolved onto `_pageIndex`, so a change of
  // style, viewport size, or loaded chapter re-anchors to `_anchorLocator`.
  BookPageLayoutKey? _resolvedKey;
  int? _resolvedSpreadSize;

  _PageMetrics? _metrics;
  BookLocator? _reported;
  bool _reachedEndReported = false;
  BookLocatorRange? _reportedVisibleRange;
  BookLocatorRange? _pendingVisibleRange;
  bool _visibleRangeNotifyScheduled = false;
  BookPageMetrics? _reportedMetrics;
  BookPageMetrics? _pendingMetrics;
  (int, int)? _needed;
  bool _chunkScheduled = false;
  bool _chaptersNotifyScheduled = false;
  bool _metricsNotifyScheduled = false;

  _SpreadSnapshot? _outgoingSpread;
  int _slideDirection = 0;
  double _dragOffset = 0;
  int _rulerLine = 0;
  List<ReadingRulerLine> _rulerLines = const [];

  @override
  void initState() {
    super.initState();
    final initial = widget.initialLocator;
    _chapter = _clampChapter(initial?.chapter ?? 0);
    _anchorLocator = BookLocator(
      chapter: _chapter,
      block: initial?.block ?? 0,
      offset: initial?.offset ?? 0,
    );
    widget.onActionsRegistered((
      jumpTo: _jumpTo,
      ensureLocatorVisible: _ensureLocatorVisible,
      nextPage: _nextPage,
      previousPage: _previousPage,
    ));
  }

  @override
  void didUpdateWidget(BookPagedView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.chapterCount != widget.chapterCount) {
      _chapter = _clampChapter(_chapter);
      _reachedEndReported = false;
      if (_anchorLocator.chapter != _chapter) {
        _anchorLocator = BookLocator(chapter: _chapter);
        _resolvedKey = null;
      }
    }
    if (!oldWidget.readingRuler.enabled && widget.readingRuler.enabled) {
      _rulerLine = 0;
    }
  }

  @override
  void dispose() {
    _cancelEdgeTurn();
    widget.onActionsRegistered(null);
    _slideController.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  int _clampChapter(int chapter) =>
      math.max(0, math.min(chapter, widget.chapterCount - 1));

  void _onSlideStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed ||
        status == AnimationStatus.dismissed) {
      if (_outgoingSpread != null && mounted) {
        setState(() {
          _outgoingSpread = null;
          _slideDirection = 0;
        });
        _extendSelectionAfterTurn();
      }
    }
  }

  void _cancelEdgeTurn() {
    _edgeTurnTimer?.cancel();
    _edgeTurnTimer = null;
    _edgeTurnDirection = 0;
  }

  void _checkEdgeTurn(Offset globalPosition) {
    _lastDragGlobal = globalPosition;
    final metrics = _metrics;
    final box = _surfaceKey.currentContext?.findRenderObject();
    if (metrics == null || box is! RenderBox || !box.hasSize) {
      _cancelEdgeTurn();
      return;
    }
    final local = box.globalToLocal(globalPosition);
    if (local.dx >= metrics.viewportWidth - _edgeTurnMargin &&
        _canGoNext(metrics)) {
      _scheduleEdgeTurn(1);
    } else if (local.dx <= _edgeTurnMargin && _canGoPrevious) {
      _scheduleEdgeTurn(-1);
    } else {
      _cancelEdgeTurn();
    }
  }

  void _scheduleEdgeTurn(int direction, {Duration delay = _edgeTurnDelay}) {
    if (_edgeTurnDirection == direction && _edgeTurnTimer != null) return;
    _cancelEdgeTurn();
    _edgeTurnDirection = direction;
    _edgeTurnTimer = Timer(delay, () {
      _edgeTurnTimer = null;
      if (!mounted || !widget.selectionController.isDragging) {
        _edgeTurnDirection = 0;
        return;
      }
      final metrics = _metrics;
      if (metrics == null) {
        _edgeTurnDirection = 0;
        return;
      }
      if (direction > 0 && _canGoNext(metrics)) {
        _nextPage(preserveSelection: true);
      } else if (direction < 0 && _canGoPrevious) {
        _previousPage(preserveSelection: true);
      } else {
        _edgeTurnDirection = 0;
        return;
      }
      SchedulerBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _extendSelectionAfterTurn();
      });
      final stillCanTurn = direction > 0 ? _canGoNext(metrics) : _canGoPrevious;
      if (stillCanTurn && _lastDragGlobal != null) {
        _edgeTurnDirection = 0;
        _scheduleEdgeTurn(direction, delay: _edgeTurnRepeatDelay);
      } else {
        _edgeTurnDirection = 0;
      }
    });
  }

  void _extendSelectionAfterTurn() {
    final target = _lastDragGlobal;
    if (target == null || !widget.selectionController.isDragging) return;
    widget.selectionController.updateDragTo(
      target,
      widget.chapterBuilder,
      keepNonCollapsed: true,
    );
  }

  void _scheduleChaptersNeeded() {
    if (_chaptersNotifyScheduled) return;
    _chaptersNotifyScheduled = true;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      _chaptersNotifyScheduled = false;
      if (!mounted) return;
      _notifyChaptersNeeded(_chapter);
    });
  }

  void _notifyChaptersNeeded(int chapter) {
    if (widget.chapterCount <= 0) return;
    final needed = (
      math.max(0, chapter - 1),
      math.min(widget.chapterCount - 1, chapter + 1),
    );
    if (needed == _needed) return;
    _needed = needed;
    widget.onChaptersNeeded?.call(needed.$1, needed.$2);
  }

  void _reportLocator(BookLocator locator) {
    if (locator == _reported) return;
    _reported = locator;
    widget.onLocatorChanged?.call(locator);
  }

  void _scheduleVisibleRange(BookLocatorRange range) {
    if (range == _reportedVisibleRange ||
        widget.onVisibleRangeChanged == null) {
      return;
    }
    _pendingVisibleRange = range;
    if (_visibleRangeNotifyScheduled) return;
    _visibleRangeNotifyScheduled = true;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      _visibleRangeNotifyScheduled = false;
      if (!mounted) return;
      final pending = _pendingVisibleRange;
      _pendingVisibleRange = null;
      if (pending == null || pending == _reportedVisibleRange) return;
      _reportedVisibleRange = pending;
      widget.onVisibleRangeChanged?.call(pending);
    });
  }

  void _schedulePageMetrics(
    BookChapterPaginator? paginator,
    _PageMetrics metrics,
    BookPageLayoutKey? key,
  ) {
    if (widget.onPageMetricsChanged == null ||
        paginator == null ||
        key == null) {
      return;
    }
    final known = <int, int>{};
    for (final entry in _cache.entries) {
      if (entry.key.sameLayoutAs(key) && entry.value.isComplete) {
        known[entry.key.chapter] = math.max(1, entry.value.pages.length);
      }
    }
    final leftWords = _pageIndex < paginator.pages.length
        ? paginator.pages[_pageIndex].wordCount
        : 0;
    final rightWords =
        metrics.twoPages && _pageIndex + 1 < paginator.pages.length
        ? paginator.pages[_pageIndex + 1].wordCount
        : 0;
    final next = BookPageMetrics(
      chapter: _chapter,
      pageInChapter: _pageIndex,
      chapterPageCount: math.max(1, paginator.pages.length),
      chapterComplete: paginator.isComplete,
      spreadSize: metrics.spreadSize,
      knownChapterPages: Map.unmodifiable(known),
      currentPageWords: leftWords + rightWords,
    );
    if (next == _reportedMetrics) {
      _pendingMetrics = null;
      return;
    }
    _pendingMetrics = next;
    if (_metricsNotifyScheduled) return;
    _metricsNotifyScheduled = true;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      _metricsNotifyScheduled = false;
      if (!mounted) return;
      final pending = _pendingMetrics;
      _pendingMetrics = null;
      if (pending == null || pending == _reportedMetrics) return;
      _reportedMetrics = pending;
      widget.onPageMetricsChanged?.call(pending);
    });
    SchedulerBinding.instance.ensureVisualUpdate();
  }

  BookPageLayoutKey _layoutKey(
    int chapter,
    List<QuarkDocumentBlock> blocks,
    _PageMetrics metrics,
  ) {
    final style = widget.style;
    final resolvedFamily =
        style.fontFamily ?? metrics.textTheme.bodyLarge?.fontFamily;
    return BookPageLayoutKey(
      chapter: chapter,
      blocksSignature: BookPageLayoutKey.signatureFor(blocks),
      fontFamily: resolvedFamily,
      fontSize: style.fontSize,
      fontWeight: style.fontWeight.value,
      lineHeight: style.lineHeight,
      paragraphSpacing: style.paragraphSpacing,
      paragraphIndent: style.paragraphIndent,
      textAlign: style.textAlign,
      hyphenationKey: style.hyphenator?.languageId,
      letterSpacing: style.letterSpacing,
      wordSpacing: style.wordSpacing,
      contentWidth: (metrics.contentWidth * 2).round(),
      pageHeight: (metrics.pageHeight * 2).round(),
      textScale: (metrics.textScale * 1000).round(),
      hasImageBuilder: widget.imageBuilder != null,
    );
  }

  BookChapterPaginator _paginatorFor(
    int chapter,
    List<QuarkDocumentBlock> blocks,
    _PageMetrics metrics,
  ) {
    final key = _layoutKey(chapter, blocks, metrics);
    final existing = _cache.remove(key);
    if (existing != null) {
      _cache[key] = existing;
      return existing;
    }
    final paginator = BookChapterPaginator(
      chapter: chapter,
      blocks: blocks,
      text: bookDocumentTextStyle(
        style: widget.style,
        tokens: metrics.tokens,
        textTheme: metrics.textTheme,
        linkKeyPrefix: 'book_link_${chapter}_',
        onRunTap: widget.onRunTap,
      ),
      contentWidth: metrics.contentWidth,
      pageHeight: metrics.pageHeight,
      paragraphSpacing: widget.style.paragraphSpacing,
      spacingSm: metrics.tokens.spacingSm,
      spacingMd: metrics.tokens.spacingMd,
      spacingLg: metrics.tokens.spacingLg,
      textScaler: TextScaler.linear(metrics.textScale),
      textDirection: metrics.textDirection,
      hasImageBuilder: widget.imageBuilder != null,
    );
    _cache[key] = paginator;
    while (_cache.length > _maxCachedChapters) {
      _cache.remove(_cache.keys.first);
    }
    return paginator;
  }

  BookChapterPaginator? _loadedPaginator(int chapter, _PageMetrics metrics) {
    if (chapter < 0 || chapter >= widget.chapterCount) return null;
    final content = widget.chapterBuilder(chapter);
    if (content is! BookChapterLoaded) return null;
    return _paginatorFor(chapter, content.blocks, metrics);
  }

  void _scheduleBackgroundChunk() {
    if (_chunkScheduled) return;
    if (!_hasPendingBackgroundWork()) return;
    _chunkScheduled = true;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      _chunkScheduled = false;
      if (!mounted) return;
      _runBackgroundChunk();
    });
    SchedulerBinding.instance.ensureVisualUpdate();
  }

  bool _hasPendingBackgroundWork() {
    for (final chapter in [_chapter, _chapter + 1, _chapter - 1]) {
      final paginator = _activeLayouts[chapter];
      if (paginator != null && !paginator.isComplete) return true;
    }
    return false;
  }

  void _runBackgroundChunk() {
    final metrics = _metrics;
    if (metrics == null) return;
    for (final chapter in [_chapter, _chapter + 1, _chapter - 1]) {
      final paginator = _activeLayouts[chapter];
      if (paginator == null || paginator.isComplete) continue;
      final beforeCount = paginator.pages.length;
      final wasComplete = paginator.isComplete;
      paginator.paginateChunk();
      // Only rebuild if cutting additional pages could affect the visible
      // right-hand page or the enabled state of the Next button.
      if (chapter == _chapter &&
          beforeCount <= _pageIndex + metrics.spreadSize &&
          paginator.pages.length > beforeCount) {
        setState(() {});
      }
      if (paginator.pages.length > beforeCount ||
          paginator.isComplete != wasComplete) {
        _schedulePageMetrics(_activeLayouts[_chapter], metrics, _resolvedKey);
      }
      break;
    }
    if (_hasPendingBackgroundWork()) {
      _scheduleBackgroundChunk();
    }
  }

  int _alignToSpread(int pageIndex, int spreadSize) =>
      (pageIndex ~/ spreadSize) * spreadSize;

  void _jumpTo(BookLocator locator) {
    _cancelEdgeTurn();
    widget.selectionController.clear();
    widget.selectionController.clearActiveHighlight();
    final targetChapter = _clampChapter(locator.chapter);
    final metrics = _metrics;
    _slideController.stop();
    var targetPage = 0;
    BookPageLayoutKey? resolvedKey;
    if (metrics != null) {
      final content = widget.chapterBuilder(targetChapter);
      if (content is BookChapterLoaded) {
        final paginator = _paginatorFor(targetChapter, content.blocks, metrics);
        final rawPage = paginator.paginateUpToLocator(locator);
        paginator.paginateUpToPage(
          rawPage + metrics.spreadSize + _immediateLookaheadPages,
        );
        targetPage = _alignToSpread(rawPage, metrics.spreadSize);
        resolvedKey = _layoutKey(targetChapter, content.blocks, metrics);
      }
    }
    _focusInPageControls = false;
    _focusTurnPending = false;
    setState(() {
      _chapter = targetChapter;
      _pageIndex = targetPage;
      _anchorLocator = BookLocator(
        chapter: targetChapter,
        block: locator.block,
        offset: locator.offset,
      );
      _landAtChapterEnd = false;
      _resolvedKey = resolvedKey;
      _resolvedSpreadSize = metrics?.spreadSize;
      _outgoingSpread = null;
      _slideDirection = 0;
      _dragOffset = 0;
      _rulerLine = 0;
    });
    _notifyChaptersNeeded(targetChapter);
    _reportLocator(_anchorLocator);
    _scheduleBackgroundChunk();
  }

  void _ensureLocatorVisible(
    BookLocator locator, {
    bool reducedMotion = false,
  }) {
    final targetChapter = _clampChapter(locator.chapter);
    final metrics = _metrics;
    if (metrics != null) {
      final content = widget.chapterBuilder(targetChapter);
      if (content is BookChapterLoaded) {
        final paginator = _paginatorFor(targetChapter, content.blocks, metrics);
        final rawPage = paginator.paginateUpToLocator(locator);
        final targetSpread = _alignToSpread(rawPage, metrics.spreadSize);
        if (targetChapter == _chapter && targetSpread == _pageIndex) {
          return;
        }
        if (!reducedMotion &&
            targetChapter == _chapter &&
            targetSpread == _pageIndex + metrics.spreadSize) {
          _nextPage(animate: true);
          return;
        }
      }
    }
    _jumpTo(locator);
  }

  bool get _canGoPrevious => _pageIndex > 0 || _chapter > 0;

  bool _canGoNext(_PageMetrics? metrics) {
    if (widget.chapterCount <= 0) return false;
    if (_chapter < widget.chapterCount - 1) return true;
    if (metrics == null) return false;
    final paginator = _loadedPaginator(_chapter, metrics);
    if (paginator == null) return false;
    return !paginator.isComplete ||
        _pageIndex + metrics.spreadSize < paginator.pages.length;
  }

  bool _isAtBookEnd(_PageMetrics metrics, BookChapterPaginator? paginator) {
    if (widget.chapterCount <= 0) return false;
    if (_chapter != widget.chapterCount - 1) return false;
    if (paginator == null || !paginator.isComplete) return false;
    return _pageIndex + metrics.spreadSize >= paginator.pages.length;
  }

  bool _shouldShowFooter(
    _PageMetrics metrics,
    BookChapterPaginator? paginator,
  ) => widget.footer != null && _isAtBookEnd(metrics, paginator);

  _SpreadSnapshot _captureCurrentSpread(_PageMetrics metrics) {
    final paginator = _loadedPaginator(_chapter, metrics);
    final left = paginator != null && _pageIndex < paginator.pages.length
        ? paginator.pages[_pageIndex]
        : null;
    final right =
        metrics.twoPages &&
            paginator != null &&
            _pageIndex + 1 < paginator.pages.length
        ? paginator.pages[_pageIndex + 1]
        : null;
    final leftNextStart =
        paginator != null && _pageIndex + 1 < paginator.pages.length
        ? paginator.pages[_pageIndex + 1].startLocator
        : null;
    final rightNextStart =
        paginator != null &&
            right != null &&
            _pageIndex + 2 < paginator.pages.length
        ? paginator.pages[_pageIndex + 2].startLocator
        : null;
    return _SpreadSnapshot(
      chapter: _chapter,
      leftPage: left,
      rightPage: right,
      leftNextStart: leftNextStart,
      rightNextStart: rightNextStart,
      twoPages: metrics.twoPages,
      showFooter: _shouldShowFooter(metrics, paginator),
    );
  }

  void _nextPage({
    double startFraction = 0,
    bool preserveSelection = false,
    bool focusFirstItem = false,
    bool animate = true,
  }) {
    final metrics = _metrics;
    if (metrics == null) return;
    if (!preserveSelection) widget.selectionController.clear();
    widget.selectionController.clearActiveHighlight();
    final spreadSize = metrics.spreadSize;
    final currentPaginator = _loadedPaginator(_chapter, metrics);

    int targetChapter;
    int targetPage;
    BookPageLayoutKey? resolvedKey;
    BookLocator targetLocator;

    if (currentPaginator != null) {
      final candidate = _pageIndex + spreadSize;
      currentPaginator.paginateUpToPage(
        candidate + spreadSize + _immediateLookaheadPages,
      );
      if (candidate < currentPaginator.pages.length) {
        targetChapter = _chapter;
        targetPage = candidate;
        resolvedKey = _layoutKey(_chapter, currentPaginator.blocks, metrics);
        targetLocator = currentPaginator.pages[candidate].startLocator;
      } else if (_chapter + 1 < widget.chapterCount) {
        targetChapter = _chapter + 1;
        targetPage = 0;
        final nextPaginator = _loadedPaginator(targetChapter, metrics);
        if (nextPaginator != null) {
          nextPaginator.paginateUpToPage(spreadSize + _immediateLookaheadPages);
          resolvedKey = _layoutKey(
            targetChapter,
            nextPaginator.blocks,
            metrics,
          );
          targetLocator = nextPaginator.pages.first.startLocator;
        } else {
          targetLocator = BookLocator(chapter: targetChapter);
        }
      } else {
        return;
      }
    } else if (_chapter + 1 < widget.chapterCount) {
      targetChapter = _chapter + 1;
      targetPage = 0;
      final nextPaginator = _loadedPaginator(targetChapter, metrics);
      if (nextPaginator != null) {
        nextPaginator.paginateUpToPage(spreadSize + _immediateLookaheadPages);
        resolvedKey = _layoutKey(targetChapter, nextPaginator.blocks, metrics);
        targetLocator = nextPaginator.pages.first.startLocator;
      } else {
        targetLocator = BookLocator(chapter: targetChapter);
      }
    } else {
      return;
    }

    _commitTurn(
      metrics: metrics,
      targetChapter: targetChapter,
      targetPage: targetPage,
      targetLocator: targetLocator,
      resolvedKey: resolvedKey,
      landAtEnd: false,
      direction: 1,
      startFraction: startFraction,
      focusFirstItem: focusFirstItem,
      animate: animate,
    );
  }

  void _previousPage({
    double startFraction = 0,
    bool preserveSelection = false,
    bool focusFirstItem = false,
    bool animate = true,
  }) {
    final metrics = _metrics;
    if (metrics == null) return;
    if (!preserveSelection) widget.selectionController.clear();
    widget.selectionController.clearActiveHighlight();
    final spreadSize = metrics.spreadSize;

    int targetChapter;
    int targetPage;
    bool landAtEnd = false;
    BookPageLayoutKey? resolvedKey;
    BookLocator targetLocator;

    if (_pageIndex > 0) {
      targetChapter = _chapter;
      targetPage = math.max(0, _pageIndex - spreadSize);
      final paginator = _loadedPaginator(_chapter, metrics);
      if (paginator != null) {
        paginator.paginateUpToPage(targetPage + spreadSize);
        resolvedKey = _layoutKey(_chapter, paginator.blocks, metrics);
        targetLocator = paginator.pages[targetPage].startLocator;
      } else {
        targetLocator = BookLocator(chapter: targetChapter);
      }
    } else if (_chapter > 0) {
      targetChapter = _chapter - 1;
      final prevPaginator = _loadedPaginator(targetChapter, metrics);
      if (prevPaginator != null) {
        prevPaginator.paginateAll();
        final lastIndex = math.max(0, prevPaginator.pages.length - 1);
        targetPage = _alignToSpread(lastIndex, spreadSize);
        resolvedKey = _layoutKey(targetChapter, prevPaginator.blocks, metrics);
        targetLocator = prevPaginator.pages[targetPage].startLocator;
      } else {
        targetPage = 0;
        landAtEnd = true;
        targetLocator = BookLocator(chapter: targetChapter);
      }
    } else {
      return;
    }

    _commitTurn(
      metrics: metrics,
      targetChapter: targetChapter,
      targetPage: targetPage,
      targetLocator: targetLocator,
      resolvedKey: resolvedKey,
      landAtEnd: landAtEnd,
      direction: -1,
      startFraction: startFraction,
      focusFirstItem: focusFirstItem,
      animate: animate,
    );
  }

  void _commitTurn({
    required _PageMetrics metrics,
    required int targetChapter,
    required int targetPage,
    required BookLocator targetLocator,
    required BookPageLayoutKey? resolvedKey,
    required bool landAtEnd,
    required int direction,
    required double startFraction,
    required bool focusFirstItem,
    required bool animate,
  }) {
    final reduced =
        !animate ||
        widget.pageAnimation == BookPageAnimation.none ||
        reduceMotionOf(context);
    final snapshot = reduced ? null : _captureCurrentSpread(metrics);
    _slideController.stop();
    _focusInPageControls = false;
    _focusTurnPending = false;
    setState(() {
      _outgoingSpread = snapshot;
      _slideDirection = reduced ? 0 : direction;
      _dragOffset = 0;
      _rulerLine = 0;
      _chapter = targetChapter;
      _pageIndex = targetPage;
      _anchorLocator = targetLocator;
      _landAtChapterEnd = landAtEnd;
      _resolvedKey = resolvedKey;
      _resolvedSpreadSize = metrics.spreadSize;
    });
    if (!reduced) {
      // A fade starts from the old page whatever a swipe had dragged.
      _slideController.value = _followsFinger
          ? startFraction.clamp(0.0, 0.99)
          : 0;
      _slideController.forward();
    }
    if (focusFirstItem) {
      SchedulerBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _firstSliceKey.currentContext?.findRenderObject()?.sendSemanticsEvent(
          const FocusSemanticEvent(),
        );
      });
    }
    _reportLocator(targetLocator);
    _notifyChaptersNeeded(targetChapter);
    _scheduleBackgroundChunk();
  }

  void _onFocusPastEnd() {
    if (!mounted || _focusTurnPending) return;
    if (_focusInPageControls) {
      _focusInPageControls = false;
      return;
    }
    final metrics = _metrics;
    if (metrics == null || !_canGoNext(metrics)) return;
    _focusTurnPending = true;
    _nextPage(focusFirstItem: true, animate: false);
  }

  void _onPageControlFocused() {
    _focusInPageControls = true;
  }

  void _onTapUp(TapUpDetails details) {
    if (widget.selectionController.hasSelection) {
      widget.selectionController.clear();
      return;
    }
    final hit = widget.selectionController.highlightAtGlobalOffset(
      details.globalPosition,
      widget.highlights,
    );
    if (hit != null) {
      if (widget.selectionController.activeHighlightId == hit.id) {
        widget.selectionController.clearActiveHighlight();
      } else {
        widget.selectionController.selectHighlight(hit.id);
      }
      return;
    }
    if (widget.selectionController.hasActiveHighlight) {
      widget.selectionController.clearActiveHighlight();
      return;
    }
    if (!widget.tapToTurn) return;
    final metrics = _metrics;
    if (metrics == null) return;
    final edge = metrics.viewportWidth * widget.tapEdgeFraction;
    final x = details.localPosition.dx;
    final bool forward;
    if (x < edge) {
      forward = widget.tapLayout != ReaderTapLayout.standard;
    } else if (x > metrics.viewportWidth - edge) {
      forward = widget.tapLayout != ReaderTapLayout.leftHanded;
    } else {
      // The middle belongs to the caller, to show or hide the bars.
      return;
    }
    if (!forward) {
      _previousPage();
    } else {
      if (widget.readingRuler.enabled && _rulerLines.isNotEmpty) {
        final next = nextRulerIndex(
          _rulerLines,
          _rulerLine,
          widget.readingRuler.lines,
        );
        if (next != null) {
          setState(() => _rulerLine = next);
          return;
        }
      }
      _nextPage();
    }
  }

  void _onLongPressStart(LongPressStartDetails details) {
    _lastDragGlobal = details.globalPosition;
    widget.selectionController.selectWordAt(
      details.globalPosition,
      widget.chapterBuilder,
    );
  }

  void _onLongPressMoveUpdate(LongPressMoveUpdateDetails details) {
    _lastDragGlobal = details.globalPosition;
    widget.selectionController.updateDragTo(
      details.globalPosition,
      widget.chapterBuilder,
      keepNonCollapsed: true,
    );
    _checkEdgeTurn(details.globalPosition);
  }

  void _onLongPressEnd(LongPressEndDetails details) {
    _cancelEdgeTurn();
    widget.selectionController.endDrag();
  }

  void _onLongPressCancel() {
    _cancelEdgeTurn();
    widget.selectionController.endDrag();
  }

  void _onMousePanDown(DragDownDetails details) {
    _mouseDownGlobal = details.globalPosition;
  }

  void _onMousePanStart(DragStartDetails details) {
    final origin = _mouseDownGlobal ?? details.globalPosition;
    _mouseDragActive = widget.selectionController.startDragAt(
      origin,
      widget.chapterBuilder,
    );
    if (_mouseDragActive) {
      _lastDragGlobal = details.globalPosition;
      widget.selectionController.updateDragTo(
        details.globalPosition,
        widget.chapterBuilder,
      );
    }
  }

  void _onMousePanUpdate(DragUpdateDetails details) {
    if (!_mouseDragActive) return;
    _lastDragGlobal = details.globalPosition;
    widget.selectionController.updateDragTo(
      details.globalPosition,
      widget.chapterBuilder,
    );
    _checkEdgeTurn(details.globalPosition);
  }

  void _onMousePanEnd(DragEndDetails details) {
    _mouseDragActive = false;
    _mouseDownGlobal = null;
    _cancelEdgeTurn();
    widget.selectionController.endDrag();
  }

  void _onMousePanCancel() {
    _mouseDragActive = false;
    _mouseDownGlobal = null;
    _cancelEdgeTurn();
    widget.selectionController.endDrag();
  }

  void _onHorizontalDragStart(DragStartDetails details) {
    if (widget.selectionController.hasSelection ||
        widget.selectionController.isDragging) {
      return;
    }
    if (_slideController.isAnimating) {
      _slideController.stop();
      setState(() {
        _outgoingSpread = null;
        _slideDirection = 0;
      });
    }
    _dragOffset = 0;
  }

  void _onHorizontalDragUpdate(DragUpdateDetails details) {
    if (widget.selectionController.hasSelection ||
        widget.selectionController.isDragging) {
      return;
    }
    final metrics = _metrics;
    if (metrics == null) return;
    var next = _dragOffset + details.delta.dx;
    if (next > 0 && !_canGoPrevious) next = 0;
    if (next < 0 && !_canGoNext(metrics)) next = 0;
    _dragOffset = next;
    if (_followsFinger) {
      setState(() {});
    }
  }

  void _onHorizontalDragEnd(DragEndDetails details) {
    if (widget.selectionController.hasSelection ||
        widget.selectionController.isDragging) {
      _dragOffset = 0;
      return;
    }
    final metrics = _metrics;
    final dx = _dragOffset;
    _dragOffset = 0;
    if (metrics == null) return;
    final vx = details.primaryVelocity ?? 0;
    final width = math.max(1.0, metrics.viewportWidth);
    final threshold = width * 0.2;
    final fraction = (dx.abs() / width).clamp(0.0, 0.95);
    final reduced = !_followsFinger;

    if ((vx < -300 || dx < -threshold) && _canGoNext(metrics)) {
      _nextPage(startFraction: reduced ? 0 : fraction);
    } else if ((vx > 300 || dx > threshold) && _canGoPrevious) {
      _previousPage(startFraction: reduced ? 0 : fraction);
    } else if (!reduced && dx != 0) {
      setState(() {});
    }
  }

  /// Whether the page slides with a swiping finger: only a slide does, and
  /// never under reduced motion.
  bool get _followsFinger =>
      widget.pageAnimation == BookPageAnimation.slide &&
      !reduceMotionOf(context);

  void _onHorizontalDragCancel() {
    if (_dragOffset != 0) {
      setState(() => _dragOffset = 0);
    }
  }

  KeyEventResult _onKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final hardware = HardwareKeyboard.instance;
    if (hardware.isControlPressed ||
        hardware.isMetaPressed ||
        hardware.isAltPressed) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.escape &&
        widget.selectionController.hasSelection) {
      widget.selectionController.clear();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.escape &&
        widget.selectionController.hasActiveHighlight) {
      widget.selectionController.clearActiveHighlight();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowRight ||
        key == LogicalKeyboardKey.pageDown) {
      _nextPage();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowLeft ||
        key == LogicalKeyboardKey.pageUp) {
      _previousPage();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.space) {
      if (hardware.isShiftPressed) {
        _previousPage();
      } else {
        _nextPage();
      }
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  _PageMetrics _computeMetrics(
    BuildContext context,
    BoxConstraints constraints,
  ) {
    final tokens = QuarkTokens.of(context);
    final textTheme = Theme.of(context).textTheme;
    final viewportWidth = constraints.maxWidth.isFinite
        ? constraints.maxWidth
        : 600.0;
    final viewportHeight = constraints.maxHeight.isFinite
        ? constraints.maxHeight
        : 600.0;
    final textDirection = Directionality.of(context);
    final split = QuarkDisplayFeatures.of(
      context,
    ).splitFor(direction: textDirection, minSeamWidth: tokens.spacingXl);
    final columnGap = split?.seamWidth ?? tokens.spacingXl;
    final style = widget.style;
    final startColumnWidth = split?.paneWidth;
    final endColumnWidth = startColumnWidth == null
        ? null
        : math.max(0.0, viewportWidth - startColumnWidth - columnGap);
    final halfWidth = startColumnWidth != null && endColumnWidth != null
        ? math.min(startColumnWidth, endColumnWidth)
        : (viewportWidth - columnGap) / 2;
    final twoPages =
        (split != null || viewportWidth >= QuarkBookView.twoPageBreakpoint) &&
        halfWidth - style.sideMargin * 2 >= _minTwoPageColumnWidth;
    final slotWidth = twoPages
        ? halfWidth
        : (startColumnWidth ?? viewportWidth);
    final textScaler = MediaQuery.textScalerOf(context);
    final maxLineWidth = QuarkBookView.maxLineWidthFor(style, textScaler);
    final contentWidth = math.min(
      maxLineWidth,
      math.max(1.0, slotWidth - style.sideMargin * 2),
    );
    final verticalPadding = math.min(tokens.spacingLg, viewportHeight * 0.08);
    final pageHeight = math.max(1.0, viewportHeight - verticalPadding * 2);
    final textScale = textScaler.scale(1);
    return _PageMetrics(
      viewportWidth: viewportWidth,
      viewportHeight: viewportHeight,
      twoPages: twoPages,
      columnGap: columnGap,
      maxLineWidth: maxLineWidth,
      contentWidth: contentWidth,
      verticalPadding: verticalPadding,
      pageHeight: pageHeight,
      textScale: textScale,
      textDirection: textDirection,
      tokens: tokens,
      textTheme: textTheme,
      startColumnWidth: startColumnWidth,
    );
  }

  bool _pageHasBookmark(BookPage page, BookLocator? nextPageStart) => widget
      .bookmarks
      .any((b) => page.containsBookmark(b, nextPageStart: nextPageStart));

  Widget _buildSpreadWidget({
    required _PageMetrics metrics,
    required int chapter,
    required BookPage? leftPage,
    required BookPage? rightPage,
    required BookLocator? leftNextStart,
    required BookLocator? rightNextStart,
    required bool twoPages,
    required bool showFooter,
    required BookChapter chapterContent,
    bool registerSelection = true,
    GlobalKey? firstSliceKey,
  }) {
    final style = widget.style;
    final text = bookDocumentTextStyle(
      style: style,
      tokens: metrics.tokens,
      textTheme: metrics.textTheme,
      linkKeyPrefix: 'book_link_${chapter}_',
      onRunTap: widget.onRunTap,
    );

    if (leftPage == null) {
      final onRetryChapter = widget.onRetryChapter;
      return BookChapterPlaceholder(
        key: ValueKey('book_chapter_placeholder_$chapter'),
        chapter: chapter,
        height: metrics.viewportHeight,
        textStyle: text.body,
        error: chapterContent is BookChapterFailed
            ? chapterContent.error
            : null,
        onRetry: onRetryChapter == null ? null : () => onRetryChapter(chapter),
      );
    }

    final activeFooter = showFooter ? widget.footer : null;

    Widget column(
      BookPage page,
      Key key, {
      BookLocator? nextPageStart,
      Key? ribbonKey,
      Widget? columnFooter,
      GlobalKey? sliceKey,
    }) => BookPageColumn(
      key: key,
      page: page,
      text: text,
      maxWidth: metrics.maxLineWidth,
      sideMargin: style.sideMargin,
      verticalPadding: metrics.verticalPadding,
      paragraphSpacing: style.paragraphSpacing,
      pageHeight: metrics.pageHeight,
      imageBuilder: widget.imageBuilder,
      onImageTap: widget.onImageTap,
      footer: columnFooter,
      registerSelection: registerSelection,
      isBookmarked: _pageHasBookmark(page, nextPageStart),
      bookmarkRibbonKey: ribbonKey,
      firstSliceKey: sliceKey,
    );

    if (!twoPages) {
      final singleColumn = column(
        leftPage,
        const ValueKey('book_page_0'),
        nextPageStart: leftNextStart,
        ribbonKey: registerSelection
            ? const ValueKey('book_bookmark_ribbon')
            : null,
        columnFooter: activeFooter,
        sliceKey: firstSliceKey,
      );
      if (metrics.startColumnWidth case final startWidth?) {
        return SizedBox.expand(
          child: Align(
            alignment: AlignmentDirectional.topStart,
            child: SizedBox(width: startWidth, child: singleColumn),
          ),
        );
      }
      return SizedBox.expand(child: singleColumn);
    }

    final firstColumn = column(
      leftPage,
      const ValueKey('book_page_0'),
      nextPageStart: leftNextStart,
      ribbonKey: registerSelection
          ? const ValueKey('book_bookmark_ribbon')
          : null,
      sliceKey: firstSliceKey,
    );
    return SizedBox.expand(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (metrics.startColumnWidth case final startWidth?)
            SizedBox(width: startWidth, child: firstColumn)
          else
            Expanded(child: firstColumn),
          SizedBox(
            width: metrics.columnGap,
            child: Padding(
              padding: EdgeInsets.symmetric(vertical: metrics.verticalPadding),
              child: Center(
                child: VerticalDivider(
                  width: 1,
                  thickness: 1,
                  color: metrics.tokens.border,
                ),
              ),
            ),
          ),
          Expanded(
            child: rightPage != null
                ? column(
                    rightPage,
                    const ValueKey('book_page_1'),
                    nextPageStart: rightNextStart,
                    ribbonKey: registerSelection
                        ? const ValueKey('book_bookmark_ribbon_1')
                        : null,
                    columnFooter: activeFooter,
                  )
                : activeFooter == null
                ? const SizedBox.shrink()
                : Align(
                    alignment: Alignment.topCenter,
                    child: SingleChildScrollView(
                      padding: EdgeInsets.symmetric(
                        horizontal: style.sideMargin,
                        vertical: metrics.verticalPadding,
                      ),
                      child: ConstrainedBox(
                        constraints: BoxConstraints(
                          maxWidth: metrics.maxLineWidth,
                        ),
                        child: activeFooter,
                      ),
                    ),
                  ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final style = widget.style;
    final pageColor = style.pageColor ?? tokens.background;
    _scheduleChaptersNeeded();

    return ColoredBox(
      color: pageColor,
      child: Focus(
        focusNode: _focusNode,
        autofocus: true,
        onKeyEvent: _onKeyEvent,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final metrics = _computeMetrics(context, constraints);
            _metrics = metrics;

            final chapterContent = widget.chapterBuilder(_chapter);
            BookPage? leftPage;
            BookPage? rightPage;
            BookLocator? leftNextStart;
            BookLocator? rightNextStart;
            bool showFooter = false;
            _activeLayouts.clear();

            if (chapterContent is BookChapterLoaded) {
              final paginator = _paginatorFor(
                _chapter,
                chapterContent.blocks,
                metrics,
              );
              _activeLayouts[_chapter] = paginator;
              for (final neighbor in [_chapter + 1, _chapter - 1]) {
                final neighborPaginator = _loadedPaginator(neighbor, metrics);
                if (neighborPaginator != null) {
                  _activeLayouts[neighbor] = neighborPaginator;
                }
              }
              final key = _layoutKey(_chapter, chapterContent.blocks, metrics);

              if (_resolvedKey != key ||
                  _resolvedSpreadSize != metrics.spreadSize) {
                if (_landAtChapterEnd) {
                  paginator.paginateAll();
                  final lastIndex = math.max(0, paginator.pages.length - 1);
                  _pageIndex = _alignToSpread(lastIndex, metrics.spreadSize);
                  _anchorLocator = paginator.pages[_pageIndex].startLocator;
                  _landAtChapterEnd = false;
                } else {
                  final rawPage = paginator.paginateUpToLocator(_anchorLocator);
                  _pageIndex = _alignToSpread(rawPage, metrics.spreadSize);
                }
                _resolvedKey = key;
                _resolvedSpreadSize = metrics.spreadSize;
              }

              paginator.paginateUpToPage(
                _pageIndex + metrics.spreadSize + _immediateLookaheadPages,
              );
              if (_pageIndex >= paginator.pages.length) {
                _pageIndex = _alignToSpread(
                  math.max(0, paginator.pages.length - 1),
                  metrics.spreadSize,
                );
              }
              leftPage = paginator.pages[_pageIndex];
              if (_pageIndex + 1 < paginator.pages.length) {
                leftNextStart = paginator.pages[_pageIndex + 1].startLocator;
              }
              if (metrics.twoPages && _pageIndex + 1 < paginator.pages.length) {
                rightPage = paginator.pages[_pageIndex + 1];
                if (_pageIndex + 2 < paginator.pages.length) {
                  rightNextStart = paginator.pages[_pageIndex + 2].startLocator;
                }
              }
              final spreadEnd = rightPage != null
                  ? rightPage.rangeUntil(rightNextStart).end
                  : leftPage.rangeUntil(leftNextStart).end;
              _scheduleVisibleRange(
                BookLocatorRange(start: leftPage.startLocator, end: spreadEnd),
              );
              showFooter = _shouldShowFooter(metrics, paginator);
              final atEnd = _isAtBookEnd(metrics, paginator);
              if (!atEnd) {
                _reachedEndReported = false;
              } else if (!_reachedEndReported && widget.onReachedEnd != null) {
                _reachedEndReported = true;
                SchedulerBinding.instance.addPostFrameCallback((_) {
                  if (mounted && _reachedEndReported) {
                    widget.onReachedEnd?.call();
                  }
                });
              }
              _schedulePageMetrics(paginator, metrics, key);
              _scheduleBackgroundChunk();
            } else {
              _resolvedKey = null;
            }

            final currentSpread = _buildSpreadWidget(
              metrics: metrics,
              chapter: _chapter,
              leftPage: leftPage,
              rightPage: rightPage,
              leftNextStart: leftNextStart,
              rightNextStart: rightNextStart,
              twoPages: metrics.twoPages,
              showFooter: showFooter,
              chapterContent: chapterContent,
              firstSliceKey: _firstSliceKey,
            );

            Widget surface;
            final outgoing = _outgoingSpread;
            if (outgoing != null && _slideDirection != 0) {
              final outgoingWidget = _buildSpreadWidget(
                metrics: metrics,
                chapter: outgoing.chapter,
                leftPage: outgoing.leftPage,
                rightPage: outgoing.rightPage,
                leftNextStart: outgoing.leftNextStart,
                rightNextStart: outgoing.rightNextStart,
                twoPages: outgoing.twoPages,
                showFooter: outgoing.showFooter,
                chapterContent: widget.chapterBuilder(outgoing.chapter),
                registerSelection: false,
              );
              surface = ClipRect(
                child: AnimatedBuilder(
                  animation: _slideController,
                  builder: (context, _) {
                    final t = Curves.easeOutCubic.transform(
                      _slideController.value,
                    );
                    if (widget.pageAnimation == BookPageAnimation.fade) {
                      return Stack(
                        fit: StackFit.expand,
                        children: [
                          Opacity(
                            opacity: 1 - t,
                            child: ExcludeSemantics(
                              child: IgnorePointer(child: outgoingWidget),
                            ),
                          ),
                          Opacity(opacity: t, child: currentSpread),
                        ],
                      );
                    }
                    return Stack(
                      fit: StackFit.expand,
                      children: [
                        FractionalTranslation(
                          translation: Offset(-_slideDirection * t, 0),
                          child: ExcludeSemantics(
                            child: IgnorePointer(child: outgoingWidget),
                          ),
                        ),
                        FractionalTranslation(
                          translation: Offset(_slideDirection * (1 - t), 0),
                          child: currentSpread,
                        ),
                      ],
                    );
                  },
                ),
              );
            } else if (_dragOffset != 0 && _followsFinger) {
              surface = ClipRect(
                child: Transform.translate(
                  offset: Offset(_dragOffset, 0),
                  child: currentSpread,
                ),
              );
            } else {
              surface = currentSpread;
            }

            final canPrev = _canGoPrevious;
            final canNext = _canGoNext(metrics);
            final isRtl = metrics.textDirection == TextDirection.rtl;
            void turnNextFromSemantics() =>
                _nextPage(focusFirstItem: true, animate: false);
            void turnPreviousFromSemantics() =>
                _previousPage(focusFirstItem: true, animate: false);
            final customActions = <CustomSemanticsAction, VoidCallback>{
              if (canNext)
                const CustomSemanticsAction(label: 'Next page'):
                    turnNextFromSemantics,
              if (canPrev)
                const CustomSemanticsAction(label: 'Previous page'):
                    turnPreviousFromSemantics,
            };

            final Widget pageWithFocusTurn = canNext && leftPage != null
                ? Stack(
                    fit: StackFit.expand,
                    children: [
                      Semantics(
                        sortKey: const OrdinalSortKey(0),
                        explicitChildNodes: true,
                        child: surface,
                      ),
                      PositionedDirectional(
                        end: 0,
                        bottom: 0,
                        width: 1,
                        height: 1,
                        child: Semantics(
                          key: ValueKey(
                            'book_page_focus_next_${_chapter}_$_pageIndex',
                          ),
                          sortKey: const OrdinalSortKey(1),
                          container: true,
                          label: 'Next page',
                          onDidGainAccessibilityFocus: _onFocusPastEnd,
                          child: const SizedBox.expand(),
                        ),
                      ),
                    ],
                  )
                : surface;

            final interactivePage = Semantics(
              customSemanticsActions: customActions.isEmpty
                  ? null
                  : customActions,
              onScrollLeft: isRtl
                  ? (canPrev ? turnPreviousFromSemantics : null)
                  : (canNext ? turnNextFromSemantics : null),
              onScrollRight: isRtl
                  ? (canNext ? turnNextFromSemantics : null)
                  : (canPrev ? turnPreviousFromSemantics : null),
              child: RawGestureDetector(
                key: _surfaceKey,
                behavior: HitTestBehavior.translucent,
                excludeFromSemantics: true,
                gestures: <Type, GestureRecognizerFactory>{
                  TapGestureRecognizer:
                      GestureRecognizerFactoryWithHandlers<
                        TapGestureRecognizer
                      >(() => TapGestureRecognizer(), (instance) {
                        instance.onTapUp = _onTapUp;
                      }),
                  LongPressGestureRecognizer:
                      GestureRecognizerFactoryWithHandlers<
                        LongPressGestureRecognizer
                      >(() => LongPressGestureRecognizer(), (instance) {
                        instance
                          ..onLongPressStart = _onLongPressStart
                          ..onLongPressMoveUpdate = _onLongPressMoveUpdate
                          ..onLongPressEnd = _onLongPressEnd
                          ..onLongPressCancel = _onLongPressCancel;
                      }),
                  PanGestureRecognizer:
                      GestureRecognizerFactoryWithHandlers<
                        PanGestureRecognizer
                      >(
                        () => PanGestureRecognizer(
                          supportedDevices: const {PointerDeviceKind.mouse},
                        ),
                        (instance) {
                          instance
                            ..onDown = _onMousePanDown
                            ..onStart = _onMousePanStart
                            ..onUpdate = _onMousePanUpdate
                            ..onEnd = _onMousePanEnd
                            ..onCancel = _onMousePanCancel;
                        },
                      ),
                  HorizontalDragGestureRecognizer:
                      GestureRecognizerFactoryWithHandlers<
                        HorizontalDragGestureRecognizer
                      >(
                        () => HorizontalDragGestureRecognizer(
                          supportedDevices: const {
                            PointerDeviceKind.touch,
                            PointerDeviceKind.stylus,
                            PointerDeviceKind.trackpad,
                          },
                        ),
                        (instance) {
                          instance
                            ..onStart = _onHorizontalDragStart
                            ..onUpdate = _onHorizontalDragUpdate
                            ..onEnd = _onHorizontalDragEnd
                            ..onCancel = _onHorizontalDragCancel;
                        },
                      ),
                },
                child: pageWithFocusTurn,
              ),
            );

            final rulerLines = <ReadingRulerLine>[];
            if (leftPage != null) {
              if (!metrics.twoPages) {
                for (final line in leftPage.lines) {
                  rulerLines.add(line.shift(metrics.verticalPadding));
                }
              } else {
                final leftWidth = metrics.startColumnWidth == null
                    ? (metrics.viewportWidth - metrics.columnGap) / 2
                    : metrics.textDirection == TextDirection.ltr
                    ? metrics.startColumnWidth!
                    : metrics.viewportWidth -
                          metrics.startColumnWidth! -
                          metrics.columnGap;
                final rightStart = leftWidth + metrics.columnGap;
                for (final line in leftPage.lines) {
                  rulerLines.add(
                    line.shift(
                      metrics.verticalPadding,
                      left: 0,
                      right: leftWidth,
                    ),
                  );
                }
                if (rightPage != null) {
                  for (final line in rightPage.lines) {
                    rulerLines.add(
                      line.shift(
                        metrics.verticalPadding,
                        left: rightStart,
                        right: metrics.viewportWidth,
                      ),
                    );
                  }
                }
              }
            }
            _rulerLines = rulerLines;

            final showRuler =
                widget.readingRuler.enabled && rulerLines.isNotEmpty;
            final clampedRuler = clampRulerIndex(
              rulerLines,
              _rulerLine,
              widget.readingRuler.lines,
            );
            return BookSelectionScope(
              controller: widget.selectionController,
              highlightedRange: widget.highlightedRange,
              highlights: widget.highlights,
              readAloudHighlight: widget.readAloudHighlight,
              child: Semantics(
                explicitChildNodes: true,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    Semantics(
                      sortKey: const OrdinalSortKey(0),
                      child: interactivePage,
                    ),
                    if (showRuler)
                      QuarkReadingRuler(
                        lines: rulerLines,
                        activeLine: clampedRuler,
                        settings: widget.readingRuler,
                        palette: widget.palette,
                        canAdvanceBeyondEnd: canNext,
                        onLineChanged: (index) =>
                            setState(() => _rulerLine = index),
                        onReachedEnd: _nextPage,
                      ),
                    if (widget.showPageControls) ...[
                      PositionedDirectional(
                        start: tokens.spacingMd,
                        bottom: tokens.spacingMd,
                        child: Semantics(
                          sortKey: const OrdinalSortKey(1),
                          child: MergeSemantics(
                            child: Semantics(
                              onDidGainAccessibilityFocus:
                                  _onPageControlFocused,
                              child: QuarkBarIconButton(
                                key: const ValueKey('book_page_previous'),
                                icon: QuarkIcons.chevron_left,
                                tooltip: 'Previous page',
                                onPressed: canPrev ? _previousPage : null,
                              ),
                            ),
                          ),
                        ),
                      ),
                      PositionedDirectional(
                        end: tokens.spacingMd,
                        bottom: tokens.spacingMd,
                        child: Semantics(
                          sortKey: const OrdinalSortKey(2),
                          child: MergeSemantics(
                            child: Semantics(
                              onDidGainAccessibilityFocus:
                                  _onPageControlFocused,
                              child: QuarkBarIconButton(
                                key: const ValueKey('book_page_next'),
                                icon: QuarkIcons.chevron_right,
                                tooltip: 'Next page',
                                onPressed: canNext ? _nextPage : null,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                    BookSelectionOverlay(
                      controller: widget.selectionController,
                      chapterBuilder: widget.chapterBuilder,
                      highlights: widget.highlights,
                      actionsBuilder: widget.selectionActionsBuilder,
                      onHighlightColorChanged: widget.onHighlightColorChanged,
                      onHighlightNoteTap: widget.onHighlightNoteTap,
                      onHighlightCopy: widget.onHighlightCopy,
                      onHighlightRemove: widget.onHighlightRemove,
                      onHandleDragUpdate: _checkEdgeTurn,
                      onHandleDragEnd: _cancelEdgeTurn,
                    ),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}
