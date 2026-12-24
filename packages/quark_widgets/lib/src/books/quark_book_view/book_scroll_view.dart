import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';

import '../../document_view/quark_document.dart';
import '../../document_view/quark_document_view.dart';
import '../../models/book_chapter.dart';
import '../../models/book_highlight.dart';
import '../../models/book_highlight_color.dart';
import '../../models/book_locator.dart';
import '../../models/book_locator_range.dart';
import '../../models/book_read_aloud_highlight.dart';
import '../../models/book_reader_style.dart';
import '../../models/book_scroll_step_status.dart';
import '../../models/book_selection.dart';
import '../../models/book_selection_action.dart';
import '../../models/reading_ruler.dart';
import '../../theme/quark_reader_palette.dart';
import '../../theme/quark_tokens.dart';
import '../book_document_text_style.dart';
import '../quark_book_view.dart';
import '../quark_reading_ruler.dart';
import '../quark_reading_ruler/reading_ruler_geometry.dart';
import 'book_bookmark_ribbon.dart';
import 'book_chapter_sliver.dart';
import 'book_selection_controller.dart';
import 'book_selection_overlay.dart';
import 'book_selection_scope.dart';

/// Callbacks a `BookScrollView` registers with its parent `QuarkBookView` so
/// `QuarkBookViewController` can drive it.
typedef BookScrollActions = ({
  void Function(BookLocator locator) jumpTo,
  void Function(BookLocator locator, {bool reducedMotion}) ensureLocatorVisible,
  BookScrollStepStatus Function(double deltaPixels) scrollBy,
});

/// How far inside the viewport's top and bottom edges the scrolling view looks
/// for a block: a sliver growing upward does not hit-test its exact top edge.
const double _edge = 0.5;

/// A block found under a point of the viewport: its locator, where its top
/// is in viewport coordinates, and its height.
typedef _Hit = ({BookLocator locator, double top, double height});

/// The continuous vertical scrolling surface of `QuarkBookView`.
///
/// Anchors the viewport at one block so loading or releasing chapters above
/// the reader never moves text on screen.
class BookScrollView extends StatefulWidget {
  /// Creates a scrolling book surface.
  const BookScrollView({
    required this.chapterCount,
    required this.chapterBuilder,
    required this.style,
    required this.onActionsRegistered,
    required this.selectionController,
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

  /// Number of chapters in reading order.
  final int chapterCount;

  /// Supplies each chapter's loading, loaded, or failed state.
  final BookChapterBuilder chapterBuilder;

  /// The reader's text and margin style.
  final BookReaderStyle style;

  /// Registers jump and auto-scroll callbacks with the parent `QuarkBookView`.
  final void Function(BookScrollActions? actions) onActionsRegistered;

  /// Coordinates active text selection across slices in this scrolling surface.
  final BookSelectionController selectionController;

  /// Saved highlights drawn behind matching text blocks.
  final List<BookHighlight> highlights;

  /// Saved bookmark locators; when any falls in the visible viewport, a ribbon
  /// shows in the top corner.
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

  /// Reports the locator at the top of the viewport once scrolling settles.
  final ValueChanged<BookLocator>? onLocatorChanged;

  /// Reports the visible locator range as scrolling moves.
  final ValueChanged<BookLocatorRange>? onVisibleRangeChanged;

  /// Called once scrolling settles with the end of the last chapter in view.
  final VoidCallback? onReachedEnd;

  /// Reports the chapter window `[first, last]` on or next to the screen.
  final void Function(int first, int last)? onChaptersNeeded;

  /// Called when Retry is tapped on a failed chapter.
  final ValueChanged<int>? onRetryChapter;

  /// Called when a link or note reference run is tapped.
  final ValueChanged<QuarkDocumentRun>? onRunTap;

  /// Called when an embedded picture is tapped.
  final ValueChanged<QuarkDocumentImage>? onImageTap;

  /// Builds an embedded picture from its package part.
  final QuarkDocumentImageBuilder? imageBuilder;

  /// Shown after the last chapter; null leaves the book ending at its last
  /// page.
  final Widget? footer;

  /// Settings for the optional reading ruler overlay.
  final ReadingRulerSettings readingRuler;

  /// The active reader palette used to color the reading ruler.
  final QuarkReaderPalette? palette;

  @override
  State<BookScrollView> createState() => _BookScrollViewState();
}

class _BookScrollViewState extends State<BookScrollView> {
  final _scroll = ScrollController();
  final _viewportKey = GlobalKey();
  Offset? _mouseDownGlobal;
  bool _mouseDragActive = false;

  late int _anchorChapter;
  late int _anchorBlock;

  double? _pendingFraction;
  int _pendingOffset = 0;

  final _extents = <int, double>{};
  double? _extentsWidth;
  var _sliverChapters = <int>[];

  Timer? _settle;
  BookLocator? _reported;
  bool _reachedEndReported = false;
  BookLocatorRange? _visibleRange;
  (int, int)? _needed;
  bool _checkScheduled = false;
  int? _lastAutoScrollChapter;
  double _rulerFraction = 0.25;
  Object? _cachedLineHeightKey;
  double? _cachedLineHeight;

  @override
  void initState() {
    super.initState();
    final initial = widget.initialLocator;
    _anchorChapter = _clampChapter(initial?.chapter ?? 0);
    _anchorBlock = initial?.block ?? 0;
    _pendingOffset = initial?.offset ?? 0;
    widget.onActionsRegistered((
      jumpTo: _jumpTo,
      ensureLocatorVisible: _ensureLocatorVisible,
      scrollBy: _scrollBy,
    ));
    _scroll.addListener(_onScroll);
  }

  @override
  void didUpdateWidget(BookScrollView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.chapterCount != widget.chapterCount) {
      _anchorChapter = _clampChapter(_anchorChapter);
      _reachedEndReported = false;
    }
    if (oldWidget.style != widget.style) {
      _extents.clear();
      _keepTopBlock();
    }
  }

  @override
  void dispose() {
    widget.onActionsRegistered(null);
    _settle?.cancel();
    _scroll.dispose();
    super.dispose();
  }

  int _clampChapter(int chapter) =>
      math.max(0, math.min(chapter, widget.chapterCount - 1));

  void _jumpTo(BookLocator locator) {
    widget.selectionController.clear();
    widget.selectionController.clearActiveHighlight();
    _lastAutoScrollChapter = null;
    setState(() {
      _anchorChapter = _clampChapter(locator.chapter);
      _anchorBlock = locator.block;
      _pendingFraction = null;
      _pendingOffset = locator.offset;
    });
    if (_scroll.hasClients) _scroll.jumpTo(0);
    _onScroll();
  }

  void _ensureLocatorVisible(
    BookLocator locator, {
    bool reducedMotion = false,
  }) {
    if (_scroll.hasClients) {
      final viewportBox = _viewportKey.currentContext?.findRenderObject();
      if (viewportBox is RenderBox && viewportBox.hasSize) {
        final rect = widget.selectionController.computeLocatorRect(
          viewportBox,
          locator,
        );
        if (rect != null) {
          final height = viewportBox.size.height;
          if (rect.top >= 0 && rect.bottom <= height * 0.68) return;
          final target = (_scroll.offset + rect.top - height * 0.25).clamp(
            0.0,
            _scroll.position.maxScrollExtent,
          );
          if (reducedMotion || (target - _scroll.offset).abs() < 1) {
            _scroll.jumpTo(target);
          } else {
            unawaited(
              _scroll.animateTo(
                target,
                duration: const Duration(milliseconds: 260),
                curve: Curves.easeOutCubic,
              ),
            );
          }
          return;
        }
      }
    }
    _jumpTo(locator);
  }

  BookScrollStepStatus _scrollBy(double deltaPixels) {
    if (!_scroll.hasClients || deltaPixels <= 0) {
      return BookScrollStepStatus.scrolled;
    }
    final topHit = _hitAt(_edge);
    if (topHit != null) {
      _reportHitLocator(topHit);
      final prevChapter = _lastAutoScrollChapter;
      if (prevChapter != null && topHit.locator.chapter > prevChapter) {
        _lastAutoScrollChapter = topHit.locator.chapter;
        return BookScrollStepStatus.reachedChapterEnd;
      }
    }
    final chapterBefore =
        topHit?.locator.chapter ?? _lastAutoScrollChapter ?? _anchorChapter;
    final nextHit = _hitAt(_edge + deltaPixels);

    final position = _scroll.position;
    final current = position.pixels;
    final maxExtent = position.maxScrollExtent;
    final target = math.min(current + deltaPixels, maxExtent);
    if (target > current) _scroll.jumpTo(target);

    final lastChapter = widget.chapterCount - 1;
    final lastLoaded =
        lastChapter >= 0 &&
        widget.chapterBuilder(lastChapter) is BookChapterLoaded;
    if (lastLoaded && target >= maxExtent - 0.5) {
      _lastAutoScrollChapter = lastChapter;
      return BookScrollStepStatus.reachedBookEnd;
    }
    if (nextHit != null && nextHit.locator.chapter > chapterBefore) {
      _lastAutoScrollChapter = nextHit.locator.chapter;
      return BookScrollStepStatus.reachedChapterEnd;
    }
    _lastAutoScrollChapter = chapterBefore;
    return BookScrollStepStatus.scrolled;
  }

  void _reportHitLocator(_Hit hit) {
    final chapter = widget.chapterBuilder(hit.locator.chapter);
    if (chapter is! BookChapterLoaded) return;
    final blocks = chapter.blocks;
    final characters = hit.locator.block < blocks.length
        ? blocks[hit.locator.block].characters
        : 0;
    final fraction = hit.height > 0
        ? (-hit.top / hit.height).clamp(0.0, 1.0)
        : 0.0;
    final locator = BookLocator(
      chapter: hit.locator.chapter,
      block: hit.locator.block,
      offset: (fraction * characters).round(),
    );
    if (locator != _reported) {
      _reported = locator;
      widget.onLocatorChanged?.call(locator);
    }
  }

  void _keepTopBlock() {
    final hit = _hitAt(_edge);
    if (hit == null || !_scroll.hasClients) return;
    _anchorChapter = hit.locator.chapter;
    _anchorBlock = hit.locator.block;
    final loaded = widget.chapterBuilder(_anchorChapter) is BookChapterLoaded;
    _pendingFraction = loaded && hit.height > 0 ? -hit.top / hit.height : null;
    _pendingOffset = 0;
    _scroll.position.correctPixels(0);
  }

  void _onScroll() {
    _scheduleCheck();
    _settle?.cancel();
    _settle = Timer(QuarkBookView.settleDelay, _onSettled);
  }

  void _scheduleCheck() {
    if (_checkScheduled) return;
    _checkScheduled = true;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      _checkScheduled = false;
      if (mounted) _afterLayout();
    });
    SchedulerBinding.instance.ensureVisualUpdate();
  }

  void _afterLayout() {
    final viewport = _viewportKey.currentContext?.findRenderObject();
    if (viewport is! RenderViewport || !viewport.hasSize) return;
    _recordExtents(viewport);
    _settlePending();
    final size = viewport.size;
    final topHit = _hitAt(_edge);
    final bottomHit = _hitAt(size.height - _edge) ?? topHit;
    if (topHit == null || bottomHit == null) return;
    final visible = BookLocatorRange.normalized(
      topHit.locator,
      BookLocator(
        chapter: bottomHit.locator.chapter,
        block: bottomHit.locator.block + 1,
      ),
    );
    if (visible != _visibleRange) {
      setState(() => _visibleRange = visible);
      widget.onVisibleRangeChanged?.call(visible);
    }
    final top = topHit.locator.chapter;
    final bottom = bottomHit.locator.chapter;
    final needed = (
      math.max(0, math.min(top, bottom) - 1),
      math.min(widget.chapterCount - 1, math.max(top, bottom) + 1),
    );
    if (needed == _needed) return;
    _needed = needed;
    widget.onChaptersNeeded?.call(needed.$1, needed.$2);
  }

  void _recordExtents(RenderViewport viewport) {
    if (_extentsWidth != viewport.size.width) _extents.clear();
    _extentsWidth = viewport.size.width;
    final sums = <int, double>{};
    var index = 0;
    for (
      var sliver = viewport.firstChild;
      sliver != null && index < _sliverChapters.length;
      sliver = viewport.childAfter(sliver), index++
    ) {
      final chapter = _sliverChapters[index];
      final geometry = sliver.geometry;
      if (geometry == null) continue;
      sums[chapter] = (sums[chapter] ?? 0) + geometry.scrollExtent;
    }
    for (final MapEntry(key: chapter, value: extent) in sums.entries) {
      if (widget.chapterBuilder(chapter) is BookChapterLoaded) {
        _extents[chapter] = extent;
      }
    }
  }

  void _settlePending() {
    if (_pendingFraction == null && _pendingOffset == 0) return;
    final chapter = widget.chapterBuilder(_anchorChapter);
    if (chapter is! BookChapterLoaded) return;
    final hit = _hitAt(_edge);
    final pendingFraction = _pendingFraction;
    final pendingOffset = _pendingOffset;
    _pendingFraction = null;
    _pendingOffset = 0;
    if (hit == null ||
        hit.locator.chapter != _anchorChapter ||
        hit.locator.block != _anchorBlock) {
      return;
    }
    final blocks = chapter.blocks;
    final characters = _anchorBlock < blocks.length
        ? blocks[_anchorBlock].characters
        : 0;
    final fraction =
        pendingFraction ??
        (characters > 0 ? math.min(1.0, pendingOffset / characters) : 0.0);
    final target = _scroll.position.pixels + hit.top + fraction * hit.height;
    if (target != _scroll.position.pixels) _scroll.jumpTo(target);
  }

  /// Whether the end of the last chapter is visible in or has scrolled past
  /// the viewport, once that chapter is loaded.
  bool _isEndVisible() {
    final count = widget.chapterCount;
    if (count <= 0) return false;
    if (widget.chapterBuilder(count - 1) is! BookChapterLoaded) return false;
    final viewport = _viewportKey.currentContext?.findRenderObject();
    if (viewport is! RenderViewport || !viewport.hasSize) return false;
    RenderSliver? lastChapterSliver;
    var index = 0;
    for (
      var sliver = viewport.firstChild;
      sliver != null && index < _sliverChapters.length;
      sliver = viewport.childAfter(sliver), index++
    ) {
      if (index == _sliverChapters.length - 1) {
        lastChapterSliver = sliver;
        break;
      }
    }
    final geometry = lastChapterSliver?.geometry;
    if (lastChapterSliver == null || geometry == null) return false;
    final constraints = lastChapterSliver.constraints;
    if (!geometry.visible && constraints.scrollOffset <= 0) return false;
    return geometry.scrollExtent - constraints.scrollOffset <=
        constraints.remainingPaintExtent + 1.0;
  }

  void _onSettled() {
    if (!mounted || !_scroll.hasClients) return;
    if (_scroll.position.isScrollingNotifier.value) {
      _settle = Timer(QuarkBookView.settleDelay, _onSettled);
      return;
    }
    final atEnd = _isEndVisible();
    if (!atEnd) _reachedEndReported = false;
    final hit = _hitAt(_edge);
    if (hit != null) {
      _lastAutoScrollChapter = null;
      final chapter = widget.chapterBuilder(hit.locator.chapter);
      if (chapter is BookChapterLoaded) {
        _reportHitLocator(hit);
        if (hit.locator.chapter != _anchorChapter ||
            hit.locator.block != _anchorBlock) {
          setState(() {
            _anchorChapter = hit.locator.chapter;
            _anchorBlock = hit.locator.block;
          });
          _scroll.position.correctPixels(-hit.top);
        }
      }
    }
    if (atEnd && !_reachedEndReported) {
      _reachedEndReported = true;
      widget.onReachedEnd?.call();
    }
  }

  _Hit? _hitAt(double y) {
    final box = _viewportKey.currentContext?.findRenderObject();
    if (box is! RenderBox || !box.hasSize || !box.attached) return null;
    final point = Offset(
      box.size.width / 2,
      y.clamp(0.0, math.max(0.0, box.size.height - _edge)),
    );
    final result = BoxHitTestResult();
    box.hitTest(result, position: point);
    for (final entry in result.path) {
      final target = entry.target;
      if (target is RenderMetaData && target.metaData is BookLocator) {
        final local = target.globalToLocal(box.localToGlobal(point));
        return (
          locator: target.metaData as BookLocator,
          top: point.dy - local.dy,
          height: target.size.height,
        );
      }
    }
    return null;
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
    }
  }

  void _onLongPressStart(LongPressStartDetails details) {
    widget.selectionController.selectWordAt(
      details.globalPosition,
      widget.chapterBuilder,
    );
  }

  void _onLongPressMoveUpdate(LongPressMoveUpdateDetails details) {
    widget.selectionController.updateDragTo(
      details.globalPosition,
      widget.chapterBuilder,
      keepNonCollapsed: true,
    );
  }

  void _onLongPressEnd(LongPressEndDetails details) {
    widget.selectionController.endDrag();
  }

  void _onLongPressCancel() {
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
      widget.selectionController.updateDragTo(
        details.globalPosition,
        widget.chapterBuilder,
      );
    }
  }

  void _onMousePanUpdate(DragUpdateDetails details) {
    if (!_mouseDragActive) return;
    widget.selectionController.updateDragTo(
      details.globalPosition,
      widget.chapterBuilder,
    );
  }

  void _onMousePanEnd(DragEndDetails details) {
    _mouseDragActive = false;
    _mouseDownGlobal = null;
    widget.selectionController.endDrag();
  }

  void _onMousePanCancel() {
    _mouseDragActive = false;
    _mouseDownGlobal = null;
    widget.selectionController.endDrag();
  }

  double _measureBodyLineHeight(
    TextStyle body,
    TextScaler scaler,
    TextDirection direction,
  ) {
    final key = (
      body.fontFamily,
      body.fontSize,
      body.fontWeight,
      body.height,
      scaler.scale(1),
    );
    if (_cachedLineHeightKey == key && _cachedLineHeight != null) {
      return _cachedLineHeight!;
    }
    final painter = TextPainter(
      text: TextSpan(text: 'Ag', style: body),
      textDirection: direction,
      textScaler: scaler,
    )..layout();
    final metrics = painter.computeLineMetrics();
    final height = metrics.isNotEmpty
        ? metrics.first.height
        : scaler.scale((body.fontSize ?? 20) * (body.height ?? 1.6));
    painter.dispose();
    _cachedLineHeightKey = key;
    _cachedLineHeight = height;
    return height;
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final textTheme = Theme.of(context).textTheme;
    final style = widget.style;
    final maxLineWidth = QuarkBookView.maxLineWidthFor(
      style,
      MediaQuery.textScalerOf(context),
    );
    final count = widget.chapterCount;
    final anchorChapter = _anchorChapter;
    final anchorContent = widget.chapterBuilder(anchorChapter);
    final anchorBlock = anchorContent is BookChapterLoaded
        ? math.max(0, math.min(_anchorBlock, anchorContent.blocks.length - 1))
        : 0;
    _scheduleCheck();

    return ColoredBox(
      color: style.pageColor ?? tokens.background,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final viewportHeight = constraints.maxHeight.isFinite
              ? constraints.maxHeight
              : 600.0;
          final centerKey = ValueKey(('anchor', anchorChapter, anchorBlock));
          final specs = <(Key, int, int, int?, bool)>[
            for (var chapter = 0; chapter < anchorChapter; chapter++)
              (ValueKey(('chapter', chapter, true)), chapter, 0, null, true),
            if (anchorContent is BookChapterLoaded && anchorBlock > 0)
              (
                ValueKey(('anchor_head', anchorChapter, anchorBlock)),
                anchorChapter,
                0,
                anchorBlock,
                true,
              ),
            (centerKey, anchorChapter, anchorBlock, null, false),
            for (var chapter = anchorChapter + 1; chapter < count; chapter++)
              (ValueKey(('chapter', chapter, false)), chapter, 0, null, false),
          ];
          _sliverChapters = [for (final spec in specs) spec.$2];
          final onRetryChapter = widget.onRetryChapter;
          final footer = widget.footer;
          final activeRange =
              _visibleRange ??
              BookLocatorRange(
                start: BookLocator(chapter: anchorChapter, block: anchorBlock),
                end: BookLocator(
                  chapter: anchorChapter,
                  block: anchorBlock + 1,
                ),
              );
          final isBookmarked = widget.bookmarks.any(activeRange.contains);
          List<ReadingRulerLine> scrollLines = const [];
          var activeLine = 0;
          if (widget.readingRuler.enabled) {
            final bodyStyle = bookDocumentTextStyle(
              style: style,
              tokens: tokens,
              textTheme: textTheme,
              linkKeyPrefix: 'book_link_${anchorChapter}_',
            ).body;
            final lineHeight = math.max(
              1.0,
              _measureBodyLineHeight(
                bodyStyle,
                MediaQuery.textScalerOf(context),
                Directionality.of(context),
              ),
            );
            final topMargin = tokens.spacingMd;
            final usable = math.max(lineHeight, viewportHeight - topMargin * 2);
            final slotCount = math.max(1, (usable / lineHeight).floor());
            scrollLines = [
              for (var i = 0; i < slotCount; i++)
                ReadingRulerLine(
                  top: topMargin + i * lineHeight,
                  bottom: topMargin + (i + 1) * lineHeight,
                ),
            ];
            activeLine = nearestRulerIndex(
              lines: scrollLines,
              targetTop: _rulerFraction * viewportHeight,
              heightLines: widget.readingRuler.lines,
              fallbackIndex: 0,
            );
          }
          return BookSelectionScope(
            controller: widget.selectionController,
            highlightedRange: widget.highlightedRange,
            highlights: widget.highlights,
            readAloudHighlight: widget.readAloudHighlight,
            child: Stack(
              fit: StackFit.expand,
              children: [
                RawGestureDetector(
                  behavior: HitTestBehavior.translucent,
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
                  },
                  child: NotificationListener<ScrollStartNotification>(
                    onNotification: (notification) {
                      if (notification.dragDetails != null) {
                        _lastAutoScrollChapter = null;
                      }
                      return false;
                    },
                    child: Scrollable(
                      controller: _scroll,
                      viewportBuilder: (context, offset) => Viewport(
                        key: _viewportKey,
                        offset: offset,
                        center: centerKey,
                        slivers: [
                          for (final (key, chapter, from, to, reversed)
                              in specs)
                            BookChapterSliver(
                              key: key,
                              chapter: chapter,
                              content: chapter == anchorChapter
                                  ? anchorContent
                                  : widget.chapterBuilder(chapter),
                              text: bookDocumentTextStyle(
                                style: style,
                                tokens: tokens,
                                textTheme: textTheme,
                                linkKeyPrefix: 'book_link_${chapter}_',
                                onRunTap: widget.onRunTap,
                              ),
                              isLastChapter: chapter == count - 1,
                              maxWidth: maxLineWidth,
                              sideMargin: style.sideMargin,
                              spacing: style.paragraphSpacing,
                              placeholderHeight:
                                  _extents[chapter] ?? viewportHeight,
                              from: from,
                              to: to,
                              reversed: reversed,
                              imageBuilder: widget.imageBuilder,
                              onImageTap: widget.onImageTap,
                              onRetry: onRetryChapter == null
                                  ? null
                                  : () => onRetryChapter(chapter),
                            ),
                          if (footer != null) SliverToBoxAdapter(child: footer),
                        ],
                      ),
                    ),
                  ),
                ),
                if (isBookmarked)
                  PositionedDirectional(
                    top: 0,
                    end: tokens.spacingMd,
                    child: const BookBookmarkRibbon(
                      key: ValueKey('book_bookmark_ribbon'),
                    ),
                  ),
                if (widget.readingRuler.enabled)
                  QuarkReadingRuler(
                    lines: scrollLines,
                    activeLine: activeLine,
                    settings: widget.readingRuler,
                    palette: widget.palette,
                    onLineChanged: (index) {
                      setState(() {
                        _rulerFraction =
                            scrollLines[index].top / viewportHeight;
                      });
                    },
                  ),
                BookSelectionOverlay(
                  controller: widget.selectionController,
                  chapterBuilder: widget.chapterBuilder,
                  highlights: widget.highlights,
                  actionsBuilder: widget.selectionActionsBuilder,
                  onHighlightColorChanged: widget.onHighlightColorChanged,
                  onHighlightNoteTap: widget.onHighlightNoteTap,
                  onHighlightCopy: widget.onHighlightCopy,
                  onHighlightRemove: widget.onHighlightRemove,
                  scrollController: _scroll,
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}
