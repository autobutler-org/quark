import 'dart:math' as math;

import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../document_view/quark_document.dart';
import '../../document_view/quark_document_view.dart';
import '../../layout/quark_bar_icon_button.dart';
import '../../models/book_chapter.dart';
import '../../models/book_locator.dart';
import '../../models/book_reader_style.dart';
import '../../theme/quark_tokens.dart';
import '../../theme/reduce_motion.dart';
import '../book_document_text_style.dart';
import '../quark_book_view.dart';
import 'book_chapter_paginator.dart';
import 'book_chapter_placeholder.dart';
import 'book_page.dart';
import 'book_page_column.dart';

/// Callbacks a `BookPagedView` registers with its parent `QuarkBookView` so
/// `QuarkBookViewController` can drive it.
typedef BookPagedActions = ({
  void Function(BookLocator locator) jumpTo,
  VoidCallback nextPage,
  VoidCallback previousPage,
});

/// Snapshot of a rendered spread captured when sliding out during a page turn.
class _SpreadSnapshot {
  const _SpreadSnapshot({
    required this.chapter,
    required this.leftPage,
    required this.rightPage,
    required this.twoPages,
    required this.showFooter,
  });

  final int chapter;
  final BookPage? leftPage;
  final BookPage? rightPage;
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

  int get spreadSize => twoPages ? 2 : 1;
}

/// The paged reading surface of `QuarkBookView`: cuts chapters lazily in
/// frame-chunked slices, shows two pages side by side past
/// [QuarkBookView.twoPageBreakpoint], turns pages by tap, swipe, keyboard, or
/// visible buttons, and honors reduced motion.
class BookPagedView extends StatefulWidget {
  /// Creates a paged book surface.
  const BookPagedView({
    required this.chapterCount,
    required this.chapterBuilder,
    required this.style,
    required this.showPageControls,
    required this.onActionsRegistered,
    this.initialLocator,
    this.onLocatorChanged,
    this.onChaptersNeeded,
    this.onRetryChapter,
    this.onRunTap,
    this.onImageTap,
    this.imageBuilder,
    this.footer,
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

  /// Registers controller callbacks with the parent `QuarkBookView`.
  final void Function(BookPagedActions? actions) onActionsRegistered;

  /// Starting locator; null opens at the start of chapter 0.
  final BookLocator? initialLocator;

  /// Called when the user moves to a new page or jumps to a locator.
  final ValueChanged<BookLocator>? onLocatorChanged;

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

  @override
  State<BookPagedView> createState() => _BookPagedViewState();
}

class _BookPagedViewState extends State<BookPagedView>
    with SingleTickerProviderStateMixin {
  static const int _maxCachedChapters = 16;
  static const double _minTwoPageColumnWidth = 200;
  static const int _immediateLookaheadPages = 2;

  late final AnimationController _slideController = AnimationController(
    vsync: this,
    duration: QuarkBookView.turnDuration,
  )..addStatusListener(_onSlideStatus);
  final FocusNode _focusNode = FocusNode(debugLabel: 'QuarkBookView');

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
  (int, int)? _needed;
  bool _chunkScheduled = false;
  bool _chaptersNotifyScheduled = false;

  _SpreadSnapshot? _outgoingSpread;
  int _slideDirection = 0;
  double _dragOffset = 0;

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
      nextPage: _nextPage,
      previousPage: _previousPage,
    ));
  }

  @override
  void didUpdateWidget(BookPagedView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.chapterCount != widget.chapterCount) {
      _chapter = _clampChapter(_chapter);
      if (_anchorLocator.chapter != _chapter) {
        _anchorLocator = BookLocator(chapter: _chapter);
        _resolvedKey = null;
      }
    }
  }

  @override
  void dispose() {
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
      }
    }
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
      paginator.paginateChunk();
      // Only rebuild if cutting additional pages could affect the visible
      // right-hand page or the enabled state of the Next button.
      if (chapter == _chapter &&
          beforeCount <= _pageIndex + metrics.spreadSize &&
          paginator.pages.length > beforeCount) {
        setState(() {});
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
    });
    _notifyChaptersNeeded(targetChapter);
    _reportLocator(_anchorLocator);
    _scheduleBackgroundChunk();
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

  bool _shouldShowFooter(
    _PageMetrics metrics,
    BookChapterPaginator? paginator,
  ) {
    if (widget.footer == null || widget.chapterCount <= 0) return false;
    if (_chapter != widget.chapterCount - 1) return false;
    if (paginator == null || !paginator.isComplete) return false;
    return _pageIndex + metrics.spreadSize >= paginator.pages.length;
  }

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
    return _SpreadSnapshot(
      chapter: _chapter,
      leftPage: left,
      rightPage: right,
      twoPages: metrics.twoPages,
      showFooter: _shouldShowFooter(metrics, paginator),
    );
  }

  void _nextPage({double startFraction = 0}) {
    final metrics = _metrics;
    if (metrics == null) return;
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
    );
  }

  void _previousPage({double startFraction = 0}) {
    final metrics = _metrics;
    if (metrics == null) return;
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
  }) {
    final reduced = reduceMotionOf(context);
    final snapshot = reduced ? null : _captureCurrentSpread(metrics);
    _slideController.stop();
    setState(() {
      _outgoingSpread = snapshot;
      _slideDirection = reduced ? 0 : direction;
      _dragOffset = 0;
      _chapter = targetChapter;
      _pageIndex = targetPage;
      _anchorLocator = targetLocator;
      _landAtChapterEnd = landAtEnd;
      _resolvedKey = resolvedKey;
      _resolvedSpreadSize = metrics.spreadSize;
    });
    if (!reduced) {
      _slideController.value = startFraction.clamp(0.0, 0.99);
      _slideController.forward();
    }
    _reportLocator(targetLocator);
    _notifyChaptersNeeded(targetChapter);
    _scheduleBackgroundChunk();
  }

  void _onTapUp(TapUpDetails details) {
    final metrics = _metrics;
    if (metrics == null) return;
    final third = metrics.viewportWidth / 3;
    final x = details.localPosition.dx;
    if (x < third) {
      _previousPage();
    } else if (x > third * 2) {
      _nextPage();
    }
  }

  void _onHorizontalDragStart(DragStartDetails details) {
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
    final metrics = _metrics;
    if (metrics == null) return;
    var next = _dragOffset + details.delta.dx;
    if (next > 0 && !_canGoPrevious) next = 0;
    if (next < 0 && !_canGoNext(metrics)) next = 0;
    _dragOffset = next;
    if (!reduceMotionOf(context)) {
      setState(() {});
    }
  }

  void _onHorizontalDragEnd(DragEndDetails details) {
    final metrics = _metrics;
    final dx = _dragOffset;
    _dragOffset = 0;
    if (metrics == null) return;
    final vx = details.primaryVelocity ?? 0;
    final width = math.max(1.0, metrics.viewportWidth);
    final threshold = width * 0.2;
    final fraction = (dx.abs() / width).clamp(0.0, 0.95);
    final reduced = reduceMotionOf(context);

    if ((vx < -300 || dx < -threshold) && _canGoNext(metrics)) {
      _nextPage(startFraction: reduced ? 0 : fraction);
    } else if ((vx > 300 || dx > threshold) && _canGoPrevious) {
      _previousPage(startFraction: reduced ? 0 : fraction);
    } else if (!reduced && dx != 0) {
      setState(() {});
    }
  }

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
    final columnGap = tokens.spacingXl;
    final style = widget.style;
    final halfWidth = (viewportWidth - columnGap) / 2;
    final twoPages =
        viewportWidth >= QuarkBookView.twoPageBreakpoint &&
        halfWidth - style.sideMargin * 2 >= _minTwoPageColumnWidth;
    final slotWidth = twoPages ? halfWidth : viewportWidth;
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
      textDirection: Directionality.of(context),
      tokens: tokens,
      textTheme: textTheme,
    );
  }

  Widget _buildSpreadWidget({
    required _PageMetrics metrics,
    required int chapter,
    required BookPage? leftPage,
    required BookPage? rightPage,
    required bool twoPages,
    required bool showFooter,
    required BookChapter chapterContent,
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

    Widget column(BookPage page, Key key, {Widget? columnFooter}) =>
        BookPageColumn(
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
        );

    if (!twoPages) {
      return SizedBox.expand(
        child: column(
          leftPage,
          const ValueKey('book_page_0'),
          columnFooter: activeFooter,
        ),
      );
    }

    return SizedBox.expand(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(child: column(leftPage, const ValueKey('book_page_0'))),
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
              if (metrics.twoPages && _pageIndex + 1 < paginator.pages.length) {
                rightPage = paginator.pages[_pageIndex + 1];
              }
              showFooter = _shouldShowFooter(metrics, paginator);
              _scheduleBackgroundChunk();
            } else {
              _resolvedKey = null;
            }

            final currentSpread = _buildSpreadWidget(
              metrics: metrics,
              chapter: _chapter,
              leftPage: leftPage,
              rightPage: rightPage,
              twoPages: metrics.twoPages,
              showFooter: showFooter,
              chapterContent: chapterContent,
            );

            Widget surface;
            final outgoing = _outgoingSpread;
            if (outgoing != null && _slideDirection != 0) {
              final outgoingWidget = _buildSpreadWidget(
                metrics: metrics,
                chapter: outgoing.chapter,
                leftPage: outgoing.leftPage,
                rightPage: outgoing.rightPage,
                twoPages: outgoing.twoPages,
                showFooter: outgoing.showFooter,
                chapterContent: widget.chapterBuilder(outgoing.chapter),
              );
              surface = ClipRect(
                child: AnimatedBuilder(
                  animation: _slideController,
                  builder: (context, _) {
                    final t = Curves.easeOutCubic.transform(
                      _slideController.value,
                    );
                    return Stack(
                      fit: StackFit.expand,
                      children: [
                        FractionalTranslation(
                          translation: Offset(-_slideDirection * t, 0),
                          child: IgnorePointer(child: outgoingWidget),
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
            } else if (_dragOffset != 0) {
              surface = ClipRect(
                child: Transform.translate(
                  offset: Offset(_dragOffset, 0),
                  child: currentSpread,
                ),
              );
            } else {
              surface = currentSpread;
            }

            final interactivePage = SelectionArea(
              child: GestureDetector(
                behavior: HitTestBehavior.translucent,
                onTapUp: _onTapUp,
                onHorizontalDragStart: _onHorizontalDragStart,
                onHorizontalDragUpdate: _onHorizontalDragUpdate,
                onHorizontalDragEnd: _onHorizontalDragEnd,
                onHorizontalDragCancel: _onHorizontalDragCancel,
                child: surface,
              ),
            );

            if (!widget.showPageControls) return interactivePage;

            final canPrev = _canGoPrevious;
            final canNext = _canGoNext(metrics);
            return Stack(
              fit: StackFit.expand,
              children: [
                interactivePage,
                PositionedDirectional(
                  start: tokens.spacingMd,
                  bottom: tokens.spacingMd,
                  child: QuarkBarIconButton(
                    key: const ValueKey('book_page_previous'),
                    icon: QuarkIcons.chevron_left,
                    tooltip: 'Previous page',
                    onPressed: canPrev ? _previousPage : null,
                  ),
                ),
                PositionedDirectional(
                  end: tokens.spacingMd,
                  bottom: tokens.spacingMd,
                  child: QuarkBarIconButton(
                    key: const ValueKey('book_page_next'),
                    icon: QuarkIcons.chevron_right,
                    tooltip: 'Next page',
                    onPressed: canNext ? _nextPage : null,
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}
