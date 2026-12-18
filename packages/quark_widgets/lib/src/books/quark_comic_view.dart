import 'dart:math' as math;

import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../core/empty_state_widget.dart';
import '../core/quark_loader.dart';
import '../models/comic_layout.dart';
import '../theme/quark_tokens.dart';
import '../theme/reduce_motion.dart';
import 'quark_comic_view/comic_continuous_view.dart';
import 'quark_comic_view/comic_page_slot.dart';
import 'quark_comic_view/comic_spread_page.dart';

export 'quark_comic_view/comic_page_slot.dart'
    show ComicPageBuilder, ComicPageSizeCallback;

/// Moves a [QuarkComicView] to a specific page or turns pages programmatically.
///
/// Create one in the page's `State` and pass it to the view; a call before the
/// view is built, or after it is gone, does nothing.
///
/// ```dart
/// controller.jumpToPage(4);
/// ```
class QuarkComicViewController {
  _QuarkComicViewState? _view;

  /// Moves the view directly to [page] (0-based).
  void jumpToPage(int page) => _view?._jumpToPage(page);

  /// Advances one page or spread in reading order.
  void nextPage() => _view?._nextPage();

  /// Returns one page or spread in reading order.
  void previousPage() => _view?._previousPage();
}

/// A comic viewer that displays image pages supplied by [pageBuilder] across
/// four layout modes: single page fitted to screen, fit width with vertical
/// scrolling, two pages side by side on wide screens (with the cover page 0
/// alone), and continuous vertical scrolling for strip comics (#4909).
///
/// Pages turn by tapping the outer thirds, swiping horizontally, or pressing
/// keyboard keys (`Right`/`Space`/`PageDown`, `Left`/`Shift+Space`/`PageUp`),
/// honoring reduced motion (`reduceMotionOf`). Pinch and double-tap zoom in
/// and allow dragging to pan; turn taps and horizontal page swipes are ignored
/// while zoomed in.
///
/// Setting [rightToLeft] reverses tap areas, swipe direction, arrow keys, and
/// two-page spread order for manga. Whenever a page is shown, [onPreloadPage]
/// is called for the next page(s) ahead. Any page whose byte length reported
/// by [pageSizeBytes] exceeds [maxImageBytes] is refused before [pageBuilder]
/// is invoked.
///
/// Key prefixes: `comic_view` on the root viewer, `comic_view_retry` on the
/// retry button under [error], `comic_page_<index>` on each rendered page,
/// `comic_page_too_large_<index>` on an oversized page refusal,
/// `comic_spread_<index>` on each paged spread, `comic_fit_width_scroll_<index>`
/// on a fit-width page's scroll container, and `comic_continuous_list` on the
/// continuous strip list.
///
/// ```dart
/// QuarkComicView(
///   pageCount: pages.length,
///   layoutMode: ComicLayoutMode.singlePage,
///   rightToLeft: manifest.rightToLeft,
///   initialPage: savedPage,
///   pageSizeBytes: (page) => pages[page].size,
///   pageBuilder: (context, page) => Image.memory(bytesOf(page)),
///   onPageChanged: controller.savePage,
///   onPreloadPage: controller.preloadPage,
///   onCenterTap: toggleBars,
/// );
/// ```
class QuarkComicView extends StatefulWidget {
  /// Creates a comic viewer for [pageCount] pages.
  const QuarkComicView({
    required this.pageCount,
    required this.pageBuilder,
    this.layoutMode = ComicLayoutMode.singlePage,
    this.rightToLeft = false,
    this.initialPage = 0,
    this.maxImageBytes = defaultMaxImageBytes,
    this.pageSizeBytes,
    this.oversizedPageMessage,
    this.isLoading = false,
    this.error,
    this.onRetry,
    this.controller,
    this.onPageChanged,
    this.onPreloadPage,
    this.onCenterTap,
    this.footer,
    super.key,
  });

  /// Viewport width at or above which [ComicLayoutMode.twoPage] places two
  /// pages side by side (with page 0 alone as the cover).
  static const double twoPageBreakpoint = 840;

  /// Default per-page byte limit enforced before calling [pageBuilder]: 32 MiB.
  static const int defaultMaxImageBytes = 32 * 1024 * 1024;

  /// How long animated page turns take when reduced motion is off.
  static const Duration pageTurnDuration = Duration(milliseconds: 220);

  /// Groups [pageCount] pages into spreads. When [twoPage] is true, page 0
  /// (the cover) stands alone, followed by pairs `[1, 2]`, `[3, 4]`, etc.
  static List<List<int>> spreadsFor(int pageCount, {required bool twoPage}) {
    if (pageCount <= 0) return const [];
    if (!twoPage) {
      return [
        for (var i = 0; i < pageCount; i++) [i],
      ];
    }
    final spreads = <List<int>>[
      [0],
    ];
    for (var i = 1; i < pageCount; i += 2) {
      if (i + 1 < pageCount) {
        spreads.add([i, i + 1]);
      } else {
        spreads.add([i]);
      }
    }
    return spreads;
  }

  /// Returns the spread index containing [page] under [spreadsFor].
  static int spreadIndexForPage(
    int page,
    int pageCount, {
    required bool twoPage,
  }) {
    if (pageCount <= 0) return 0;
    final clamped = page.clamp(0, pageCount - 1);
    if (!twoPage || clamped == 0) return clamped;
    return 1 + (clamped - 1) ~/ 2;
  }

  /// Total number of pages in reading order.
  final int pageCount;

  /// Builds the visual content for each page index.
  final ComicPageBuilder pageBuilder;

  /// How pages are arranged on screen.
  final ComicLayoutMode layoutMode;

  /// When true, reverses tap areas, swipe direction, arrow keys, and two-page
  /// spread order for manga.
  final bool rightToLeft;

  /// Zero-based page index where the viewer opens.
  final int initialPage;

  /// Maximum allowed image size in bytes; pages larger than this are refused
  /// before calling [pageBuilder].
  final int maxImageBytes;

  /// Optional lookup returning the byte size of a page before decoding.
  final ComicPageSizeCallback? pageSizeBytes;

  /// Custom message rendered when a page exceeds [maxImageBytes].
  final String? oversizedPageMessage;

  /// Whether the comic manifest is still loading; shows a [QuarkLoader].
  final bool isLoading;

  /// Error sentence supplied by the caller; shows an empty error state.
  final String? error;

  /// Called when Retry is tapped under [error]; null hides the Retry button.
  final VoidCallback? onRetry;

  /// Optional controller for jumping to or turning pages programmatically.
  final QuarkComicViewController? controller;

  /// Called with the new 0-based page index whenever the active page changes.
  final ValueChanged<int>? onPageChanged;

  /// Called with upcoming page indices so the caller can preload them ahead.
  final ValueChanged<int>? onPreloadPage;

  /// Called when the middle third of the viewer is tapped.
  final VoidCallback? onCenterTap;

  /// Optional footer shown after the last page in continuous mode.
  final Widget? footer;

  @override
  State<QuarkComicView> createState() => _QuarkComicViewState();
}

class _QuarkComicViewState extends State<QuarkComicView> {
  final _focusNode = FocusNode(debugLabel: 'QuarkComicView');
  PageController? _pageController;
  late int _currentPage;
  bool _isZoomed = false;
  bool _effectiveTwoPage = false;
  final _preloaded = <int>{};

  @override
  void initState() {
    super.initState();
    _currentPage = _clampPage(widget.initialPage);
    widget.controller?._view = this;
    _schedulePreload();
  }

  @override
  void didUpdateWidget(QuarkComicView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      if (oldWidget.controller?._view == this) {
        oldWidget.controller?._view = null;
      }
      widget.controller?._view = this;
    }
    if (oldWidget.pageCount != widget.pageCount) {
      _currentPage = _clampPage(_currentPage);
      _preloaded.clear();
      _schedulePreload();
    }
    if (oldWidget.layoutMode != widget.layoutMode) {
      _isZoomed = false;
      _recreatePageController();
      _schedulePreload();
    }
  }

  @override
  void dispose() {
    if (widget.controller?._view == this) widget.controller?._view = null;
    _pageController?.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  int _clampPage(int page) =>
      widget.pageCount <= 0 ? 0 : page.clamp(0, widget.pageCount - 1);

  void _recreatePageController() {
    _pageController?.dispose();
    _pageController = null;
  }

  PageController _ensurePageController(bool twoPage) {
    final spreadIndex = QuarkComicView.spreadIndexForPage(
      _currentPage,
      widget.pageCount,
      twoPage: twoPage,
    );
    if (_pageController == null || _effectiveTwoPage != twoPage) {
      _effectiveTwoPage = twoPage;
      _pageController?.dispose();
      _pageController = PageController(initialPage: spreadIndex);
    }
    return _pageController!;
  }

  void _schedulePreload() {
    if (widget.onPreloadPage == null || widget.pageCount <= 0) return;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (mounted) _requestPreloadAhead();
    });
  }

  void _requestPreloadAhead() {
    final callback = widget.onPreloadPage;
    if (callback == null || widget.pageCount <= 0) return;
    final twoPage =
        widget.layoutMode == ComicLayoutMode.twoPage && _effectiveTwoPage;
    final spreads = QuarkComicView.spreadsFor(
      widget.pageCount,
      twoPage: twoPage,
    );
    final currentSpread = QuarkComicView.spreadIndexForPage(
      _currentPage,
      widget.pageCount,
      twoPage: twoPage,
    );
    final nextSpread = currentSpread + 1;
    if (nextSpread < spreads.length) {
      for (final page in spreads[nextSpread]) {
        if (_preloaded.add(page)) {
          callback(page);
        }
      }
    }
  }

  void _jumpToPage(int page) {
    if (widget.pageCount <= 0) return;
    final target = _clampPage(page);
    if (widget.layoutMode == ComicLayoutMode.continuous) {
      setState(() => _currentPage = target);
      widget.onPageChanged?.call(target);
      _requestPreloadAhead();
      return;
    }
    final spreadIndex = QuarkComicView.spreadIndexForPage(
      target,
      widget.pageCount,
      twoPage: _effectiveTwoPage,
    );
    setState(() {
      _currentPage = target;
      _isZoomed = false;
    });
    if (_pageController?.hasClients ?? false) {
      _pageController!.jumpToPage(spreadIndex);
    }
    widget.onPageChanged?.call(target);
    _requestPreloadAhead();
  }

  void _turnBy(int delta) {
    if (widget.pageCount <= 0 ||
        widget.layoutMode == ComicLayoutMode.continuous) {
      return;
    }
    final controller = _pageController;
    if (controller == null || !controller.hasClients) return;
    final spreads = QuarkComicView.spreadsFor(
      widget.pageCount,
      twoPage: _effectiveTwoPage,
    );
    final currentSpread = QuarkComicView.spreadIndexForPage(
      _currentPage,
      widget.pageCount,
      twoPage: _effectiveTwoPage,
    );
    final nextSpread = math.max(
      0,
      math.min(spreads.length - 1, currentSpread + delta),
    );
    if (nextSpread == currentSpread) return;
    setState(() => _isZoomed = false);
    if (reduceMotionOf(context)) {
      controller.jumpToPage(nextSpread);
    } else {
      controller.animateToPage(
        nextSpread,
        duration: QuarkComicView.pageTurnDuration,
        curve: Curves.easeOutCubic,
      );
    }
  }

  void _nextPage() => _turnBy(1);

  void _previousPage() => _turnBy(-1);

  void _handleSpreadChanged(int spreadIndex, List<List<int>> spreads) {
    if (spreadIndex < 0 || spreadIndex >= spreads.length) return;
    final firstPage = spreads[spreadIndex].first;
    if (firstPage != _currentPage || _isZoomed) {
      setState(() {
        _currentPage = firstPage;
        _isZoomed = false;
      });
      widget.onPageChanged?.call(firstPage);
      _requestPreloadAhead();
    }
  }

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.arrowRight) {
      if (widget.rightToLeft) {
        _previousPage();
      } else {
        _nextPage();
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowLeft) {
      if (widget.rightToLeft) {
        _nextPage();
      } else {
        _previousPage();
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.pageDown) {
      _nextPage();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.pageUp) {
      _previousPage();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.space) {
      if (HardwareKeyboard.instance.isShiftPressed) {
        _previousPage();
      } else {
        _nextPage();
      }
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final error = widget.error;
    final onRetry = widget.onRetry;
    if (widget.isLoading) {
      return const Center(child: QuarkLoader());
    }
    if (error != null) {
      return EmptyStateWidget(
        icon: QuarkIcons.error_outline,
        headline: error,
        action: onRetry == null
            ? null
            : FilledButton(
                key: const ValueKey('comic_view_retry'),
                onPressed: onRetry,
                child: const Text('Retry'),
              ),
      );
    }
    if (widget.pageCount <= 0) {
      return const EmptyStateWidget(
        icon: QuarkIcons.menu_book_outlined,
        headline: 'This comic has no pages to show',
      );
    }

    return ColoredBox(
      key: const ValueKey('comic_view'),
      color: tokens.background,
      child: Focus(
        focusNode: _focusNode,
        autofocus: true,
        onKeyEvent: _handleKeyEvent,
        child: widget.layoutMode == ComicLayoutMode.continuous
            ? ComicContinuousView(
                pageCount: widget.pageCount,
                initialPage: _currentPage,
                maxImageBytes: widget.maxImageBytes,
                pageBuilder: widget.pageBuilder,
                pageSizeBytes: widget.pageSizeBytes,
                oversizedMessage: widget.oversizedPageMessage,
                onCenterTap: widget.onCenterTap,
                footer: widget.footer,
                onPageVisible: (page) {
                  _currentPage = page;
                  widget.onPageChanged?.call(page);
                  _requestPreloadAhead();
                },
              )
            : LayoutBuilder(
                builder: (context, constraints) {
                  final twoPage =
                      widget.layoutMode == ComicLayoutMode.twoPage &&
                      constraints.maxWidth >= QuarkComicView.twoPageBreakpoint;
                  final spreads = QuarkComicView.spreadsFor(
                    widget.pageCount,
                    twoPage: twoPage,
                  );
                  final pageController = _ensurePageController(twoPage);
                  return PageView.builder(
                    key: ValueKey(
                      'comic_pager_${widget.layoutMode.name}_$twoPage',
                    ),
                    controller: pageController,
                    reverse: widget.rightToLeft,
                    physics: _isZoomed
                        ? const NeverScrollableScrollPhysics()
                        : const PageScrollPhysics(),
                    itemCount: spreads.length,
                    onPageChanged: (index) =>
                        _handleSpreadChanged(index, spreads),
                    itemBuilder: (context, spreadIndex) => ComicSpreadPage(
                      spreadIndex: spreadIndex,
                      pages: spreads[spreadIndex],
                      layoutMode: widget.layoutMode,
                      rightToLeft: widget.rightToLeft,
                      maxImageBytes: widget.maxImageBytes,
                      pageBuilder: widget.pageBuilder,
                      pageSizeBytes: widget.pageSizeBytes,
                      oversizedMessage: widget.oversizedPageMessage,
                      onNext: _nextPage,
                      onPrevious: _previousPage,
                      onCenterTap: widget.onCenterTap,
                      onZoomChanged: (zoomed) {
                        if (zoomed != _isZoomed) {
                          setState(() => _isZoomed = zoomed);
                        }
                      },
                    ),
                  );
                },
              ),
      ),
    );
  }
}
