import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../core/empty_state_widget.dart';
import '../core/quark_loader.dart';
import '../document_view/quark_document.dart';
import '../document_view/quark_document_view.dart';
import '../layout/quark_display_features.dart';
import '../models/book_chapter.dart';
import '../models/book_highlight.dart';
import '../models/book_highlight_color.dart';
import '../models/book_locator.dart';
import '../models/book_locator_range.dart';
import '../models/book_page_animation.dart';
import '../models/book_page_metrics.dart';
import '../models/book_read_aloud_highlight.dart';
import '../models/book_reader_style.dart';
import '../models/book_reading_mode.dart';
import '../models/book_scroll_step_status.dart';
import '../models/book_selection.dart';
import '../models/book_selection_action.dart';
import '../models/reader_tap_layout.dart';
import '../models/reading_ruler.dart';
import '../theme/quark_reader_palette.dart';
import '../theme/quark_tokens.dart';
import 'quark_book_view/book_paged_view.dart';
import 'quark_book_view/book_scroll_view.dart';
import 'quark_book_view/book_selection_controller.dart';

/// Supplies what the caller has for one chapter: loading, its blocks, or an
/// error. `QuarkBookView` calls it while building; it must not fetch.
typedef BookChapterBuilder = BookChapter Function(int chapter);

/// Moves a `QuarkBookView` to a place in the book, or turns pages in paged
/// mode.
///
/// Create one in the page's `State` and pass it to the view; a call before the
/// view is built, or after it is gone, does nothing.
///
/// ```dart
/// controller.jumpTo(const BookLocator(chapter: 3, block: 12));
/// controller.nextPage();
/// ```
class QuarkBookViewController {
  _QuarkBookViewState? _view;

  /// Shows [locator]'s block at the top of the screen, [BookLocator.offset]
  /// characters in. A chapter that is still loading is shown from [locator]
  /// once its blocks arrive.
  void jumpTo(BookLocator locator) => _view?._jumpTo(locator);

  /// Brings [locator] into view while reading aloud (#4912): turns the page in
  /// paged mode when [locator] is off the current spread, or scrolls it into
  /// the upper third in scrolling mode when it reaches the bottom third.
  /// Switches immediately when [reducedMotion] is true.
  void ensureLocatorVisible(
    BookLocator locator, {
    bool reducedMotion = false,
  }) => _view?._ensureLocatorVisible(locator, reducedMotion: reducedMotion);

  /// Resolves [globalPosition] to the nearest character [BookLocator] in the
  /// currently visible text, or null when detached or outside text.
  BookLocator? locatorAtGlobalOffset(Offset globalPosition) =>
      _view?._selectionController.locatorAtGlobalOffset(globalPosition);

  /// Turns forward one page (or two-page spread) in paged mode; does nothing
  /// in scrolling mode or at the end of the book.
  void nextPage() => _view?._nextPage();

  /// Turns back one page (or two-page spread) in paged mode; does nothing in
  /// scrolling mode or at the start of the book.
  void previousPage() => _view?._previousPage();

  /// The active text selection, or null when nothing is selected.
  BookSelection? get selection => _view?._selectionController.selection;

  /// Clears any active text selection and hides its menu.
  void clearSelection() => _view?._selectionController.clear();

  /// The id of the highlight whose edit menu is currently open, or null.
  String? get activeHighlightId =>
      _view?._selectionController.activeHighlightId;

  /// Dismisses the active highlight edit menu, if any.
  void clearActiveHighlight() =>
      _view?._selectionController.clearActiveHighlight();

  /// Whether a tap at [globalPosition] hits an active selection, an open
  /// highlight edit menu, or a visible highlight (so outer tap regions leave
  /// the tap to the book view instead of toggling chrome bars).
  bool hitTestsInteractiveMark(Offset globalPosition) {
    final view = _view;
    if (view == null) return false;
    final sc = view._selectionController;
    if (sc.hasSelection || sc.hasActiveHighlight) return true;
    return sc.highlightAtGlobalOffset(globalPosition, view.widget.highlights) !=
        null;
  }

  /// Advances scrolling mode downward by [deltaPixels] (moving text upward),
  /// returning whether a chapter or book boundary was reached (#4915).
  /// Returns [BookScrollStepStatus.scrolled] in paged mode or when detached.
  BookScrollStepStatus scrollBy(double deltaPixels) =>
      _view?._scrollBy(deltaPixels) ?? BookScrollStepStatus.scrolled;
}

/// A book drawn from block streams, either cut into screen-sized pages
/// ([BookReadingMode.paged], the default) or in one continuous vertical scroll
/// ([BookReadingMode.scrolling]).
///
/// The view never fetches. [chapterBuilder] supplies each chapter's blocks, or
/// its loading or error state, and [onChaptersNeeded] says which chapters are
/// on or next to the screen, so the caller loads those and may release the
/// rest: a long book costs what a few chapters cost.
///
/// In paged mode, chapters are paginated lazily from line metrics in short
/// frame-chunked slices and cached per chapter, style, and page size. Swiping
/// left or pressing Right, Space, or Page Down turns forward; swiping right or
/// pressing Left, Shift+Space, or Page Up turns back. A tap on a side area,
/// each [tapEdgeFraction] of the width, turns the way [tapLayout] says
/// (#4864): with [ReaderTapLayout.standard] the left goes back and the right
/// forward, [ReaderTapLayout.leftHanded] mirrors that, and
/// [ReaderTapLayout.forwardAnywhere] goes forward on either side. The middle
/// never turns a page. At [twoPageBreakpoint] wide and above, two pages sit
/// side by side. Setting [showPageControls] shows visible previous and next
/// buttons over the bottom corners. Page turns move as [pageAnimation] says: a
/// short slide that follows a swiping finger, a fade, or none; under reduced
/// motion (`MediaQuery.disableAnimationsOf` or platform `reduceMotion`), the
/// page switches immediately without motion whatever is chosen.
///
/// Everything about the page's look comes from [style] and the theme's
/// tokens. Sizes scale with the system text size. The locator at the top of
/// the page is reported through [onLocatorChanged]; changing [style], window
/// size, or [mode] keeps the reader at that same text.
///
/// Key prefixes: `book_block_<chapter>_<n>` on each block (with `_<offset>` on
/// a continuation slice of a split paragraph), `book_link_<chapter>_<n>` on
/// each link (web, in-book or note) in a chapter's order,
/// `book_chapter_placeholder_<chapter>` on a chapter that is loading or
/// failed, `book_chapter_retry_<chapter>` on its Retry button, `book_view_retry`
/// on the whole-book retry, `book_page_0` and `book_page_1` on the rendered
/// page columns, `book_page_previous` / `book_page_next` on the visible
/// page-turn buttons, `book_selection_handle_start` /
/// `book_selection_handle_end` on the draggable selection handles,
/// `book_selection_menu` / `book_selection_action_<id>` on the floating
/// selection menu, `book_bookmark_ribbon` (and `book_bookmark_ribbon_1` on the
/// second column of a spread) on a bookmarked page's corner ribbon,
/// `book_note_marker_<id>` on margin note markers, and `book_highlight_menu` /
/// `book_highlight_color_<name>` / `book_highlight_action_<id>` on the tapped
/// highlight edit menu. [footer], when given, follows the last chapter.
///
/// ```dart
/// QuarkBookView(
///   chapterCount: manifest.spine.length,
///   chapterBuilder: controller.chapter,
///   onChaptersNeeded: controller.keepChapters,
///   style: settings.readerStyle,
///   showPageControls: barsVisible,
///   controller: viewController,
///   initialLocator: progress.locator,
///   onLocatorChanged: controller.savePosition,
///   imageBuilder: (context, image) => BookPicture(part: image.part!),
/// );
/// ```
class QuarkBookView extends StatefulWidget {
  /// Creates a view of a book with [chapterCount] chapters.
  const QuarkBookView({
    required this.chapterCount,
    required this.chapterBuilder,
    this.mode = BookReadingMode.paged,
    this.showPageControls = false,
    this.tapToTurn = true,
    this.tapLayout = ReaderTapLayout.standard,
    this.tapEdgeFraction = defaultTapEdgeFraction,
    this.pageAnimation = BookPageAnimation.slide,
    this.style = BookReaderStyle.standard,
    this.readingRuler = ReadingRulerSettings.off,
    this.palette,
    this.isLoading = false,
    this.error,
    this.onRetry,
    this.controller,
    this.initialLocator,
    this.onLocatorChanged,
    this.onVisibleRangeChanged,
    this.onPageMetricsChanged,
    this.onReachedEnd,
    this.onChaptersNeeded,
    this.onRetryChapter,
    this.onLinkTap,
    this.onLocatorTap,
    this.onNoteTap,
    this.onImageTap,
    this.onSelectionChanged,
    this.selectionActionsBuilder,
    this.highlightedRange,
    this.readAloudHighlight,
    this.highlights = const [],
    this.bookmarks = const [],
    this.onHighlightColorChanged,
    this.onHighlightNoteTap,
    this.onHighlightCopy,
    this.onHighlightRemove,
    this.imageBuilder,
    this.footer,
    super.key,
  });

  /// The widest a comfortable line grows, in characters, so a wide window
  /// never stretches a line across the whole monitor (#4856).
  static const int maxLineCharacters = 70;

  /// The widest the text column grows for [style] under [textScaler]: about
  /// [maxLineCharacters] wide at the current font size and spacing, narrowed
  /// by [BookReaderStyle.sideMargin] on each side so wider margins still
  /// tighten the column on a wide screen.
  static double maxLineWidthFor(
    BookReaderStyle style, [
    TextScaler textScaler = TextScaler.noScaling,
  ]) {
    final fontSize = textScaler.scale(style.fontSize);
    final charWidth =
        fontSize * 0.5 +
        math.max(0.0, style.letterSpacing) +
        math.max(0.0, style.wordSpacing) / 6;
    final pageCap = maxLineCharacters * charWidth;
    return math.max(fontSize * 12, pageCap - style.sideMargin * 2);
  }

  /// The narrowest viewport width at which paged mode shows two pages side by
  /// side, provided each column still has comfortable room after margins.
  static const double twoPageBreakpoint = 900;

  /// How long scrolling has to rest before the top locator is reported.
  static const Duration settleDelay = Duration(milliseconds: 300);

  /// The share of the width each side tap area takes unless told otherwise.
  static const double defaultTapEdgeFraction = 1 / 3;

  /// The duration of the slide or fade between pages when reduced motion is
  /// off.
  static const Duration turnDuration = Duration(milliseconds: 220);

  /// The number of chapters in the book's reading order.
  final int chapterCount;

  /// Supplies a chapter's blocks, or its loading or error state.
  final BookChapterBuilder chapterBuilder;

  /// Whether the book is read one page at a time or in a continuous scroll.
  final BookReadingMode mode;

  /// Whether visible previous and next page buttons appear in paged mode, e.g.
  /// while the reader's chrome bars are visible.
  final bool showPageControls;

  /// Whether tapping the left or right third of the page turns pages in paged
  /// mode; disabled while hands-free auto-advance uses page taps to pause and
  /// resume (#4915).
  final bool tapToTurn;

  /// Which way a tap on each side area turns the page in paged mode.
  final ReaderTapLayout tapLayout;

  /// The share of the width each side tap area takes, between 0 and one half;
  /// the middle is left for the caller (to show the bars).
  final double tapEdgeFraction;

  /// How the page moves when it turns in paged mode; ignored under reduced
  /// motion, where it never moves.
  final BookPageAnimation pageAnimation;

  /// How the page looks.
  final BookReaderStyle style;

  /// Settings for the optional reading ruler laid over the book view (#4913).
  final ReadingRulerSettings readingRuler;

  /// The active reader palette used to derive reading ruler colors; null falls
  /// back to the theme's tokens.
  final QuarkReaderPalette? palette;

  /// Whether the book itself is loading; shows a loader in place of pages.
  final bool isLoading;

  /// The caller's sentence for a book that could not be opened.
  final String? error;

  /// Called when Retry is tapped under [error]; null leaves the button out.
  final VoidCallback? onRetry;

  /// Jumps the view to a locator or turns pages in paged mode.
  final QuarkBookViewController? controller;

  /// Where the view opens; null opens at the book's start.
  final BookLocator? initialLocator;

  /// Called with the locator at the top of the screen when the reader moves.
  final ValueChanged<BookLocator>? onLocatorChanged;

  /// Called with the visible locator range whenever the page or viewport moves.
  final ValueChanged<BookLocatorRange>? onVisibleRangeChanged;

  /// Called when the current page index or paginated chapter page counts change
  /// in paged mode.
  final ValueChanged<BookPageMetrics>? onPageMetricsChanged;

  /// Called once reading settles with the end of the last chapter in view.
  final VoidCallback? onReachedEnd;

  /// Called with the first and last chapter, inclusive, that are on or next
  /// to the screen, whenever they change.
  final void Function(int first, int last)? onChaptersNeeded;

  /// Called with a chapter's index when Retry is tapped on it.
  final ValueChanged<int>? onRetryChapter;

  /// Called with a web address when its link is tapped. The caller asks
  /// before opening it.
  final ValueChanged<String>? onLinkTap;

  /// Called with the place inside the book a link points at.
  final ValueChanged<QuarkDocumentLocator>? onLocatorTap;

  /// Called with a note reference's target, so the caller can show the note
  /// without leaving the page.
  final ValueChanged<QuarkDocumentLocator>? onNoteTap;

  /// Called with a picture when it is tapped.
  final ValueChanged<QuarkDocumentImage>? onImageTap;

  /// Called when the reader selects text (with its locator range and plain
  /// text) or clears the selection (with null).
  final ValueChanged<BookSelection?>? onSelectionChanged;

  /// Builds the actions shown in `QuarkBookSelectionMenu` beside the active
  /// selection; null or an empty list leaves the menu hidden.
  final List<BookSelectionAction> Function(BookSelection selection)?
  selectionActionsBuilder;

  /// An active search match highlighted on the page, or null for none.
  final BookLocatorRange? highlightedRange;

  /// Repaint-only live Read Aloud sentence and word highlight (#4912).
  final ValueListenable<BookReadAloudHighlight?>? readAloudHighlight;

  /// Saved highlights drawn behind matching text in both paged and scrolling
  /// modes.
  final List<BookHighlight> highlights;

  /// Saved bookmark locators; any visible page holding one shows a corner
  /// ribbon.
  final List<BookLocator> bookmarks;

  /// Called when the reader picks a new color in `QuarkBookHighlightMenu`.
  final void Function(BookHighlight highlight, BookHighlightColor color)?
  onHighlightColorChanged;

  /// Called when the reader taps **Note** in `QuarkBookHighlightMenu` or taps a
  /// margin note marker directly.
  final ValueChanged<BookHighlight>? onHighlightNoteTap;

  /// Called when the reader taps **Copy** in `QuarkBookHighlightMenu`.
  final ValueChanged<BookHighlight>? onHighlightCopy;

  /// Called when the reader taps **Remove** in `QuarkBookHighlightMenu`.
  final ValueChanged<BookHighlight>? onHighlightRemove;

  /// Builds a picture from its package part; null shows its alt text.
  final QuarkDocumentImageBuilder? imageBuilder;

  /// Shown after the last chapter, such as what to read next; null leaves
  /// the book ending at its last page.
  final Widget? footer;

  @override
  State<QuarkBookView> createState() => _QuarkBookViewState();
}

class _QuarkBookViewState extends State<QuarkBookView> {
  late BookLocator? _currentLocator = widget.initialLocator;
  late final BookSelectionController _selectionController =
      BookSelectionController(onSelectionChanged: widget.onSelectionChanged);
  BookPagedActions? _pagedActions;
  BookScrollActions? _scrollActions;

  @override
  void initState() {
    super.initState();
    widget.controller?._view = this;
  }

  @override
  void didUpdateWidget(QuarkBookView oldWidget) {
    super.didUpdateWidget(oldWidget);
    _selectionController.onSelectionChanged = widget.onSelectionChanged;
    if (oldWidget.controller != widget.controller) {
      if (oldWidget.controller?._view == this) {
        oldWidget.controller?._view = null;
      }
      widget.controller?._view = this;
    }
  }

  @override
  void dispose() {
    if (widget.controller?._view == this) widget.controller?._view = null;
    _selectionController.dispose();
    super.dispose();
  }

  void _jumpTo(BookLocator locator) {
    _currentLocator = locator;
    if (widget.mode == BookReadingMode.paged) {
      _pagedActions?.jumpTo(locator);
    } else {
      _scrollActions?.jumpTo(locator);
    }
  }

  void _ensureLocatorVisible(
    BookLocator locator, {
    bool reducedMotion = false,
  }) {
    if (widget.mode == BookReadingMode.paged) {
      _pagedActions?.ensureLocatorVisible(
        locator,
        reducedMotion: reducedMotion,
      );
    } else {
      _scrollActions?.ensureLocatorVisible(
        locator,
        reducedMotion: reducedMotion,
      );
    }
  }

  void _nextPage() {
    if (widget.mode == BookReadingMode.paged) {
      _pagedActions?.nextPage();
    }
  }

  void _previousPage() {
    if (widget.mode == BookReadingMode.paged) {
      _pagedActions?.previousPage();
    }
  }

  BookScrollStepStatus _scrollBy(double deltaPixels) {
    if (widget.mode != BookReadingMode.scrolling) {
      return BookScrollStepStatus.scrolled;
    }
    return _scrollActions?.scrollBy(deltaPixels) ??
        BookScrollStepStatus.scrolled;
  }

  void _handleLocatorChanged(BookLocator locator) {
    _currentLocator = locator;
    widget.onLocatorChanged?.call(locator);
  }

  void _onRunTap(QuarkDocumentRun run) {
    final locator = run.locator;
    if (locator != null) {
      (run.noteRef ? widget.onNoteTap : widget.onLocatorTap)?.call(locator);
    } else if (run.link case final href?) {
      widget.onLinkTap?.call(href);
    }
  }

  @override
  Widget build(BuildContext context) {
    final error = widget.error;
    final onRetry = widget.onRetry;
    if (widget.isLoading) return const Center(child: QuarkLoader());
    if (error != null) {
      return EmptyStateWidget(
        icon: QuarkIcons.error_outline,
        headline: error,
        action: onRetry == null
            ? null
            : FilledButton(
                key: const ValueKey('book_view_retry'),
                onPressed: onRetry,
                child: const Text('Retry'),
              ),
      );
    }
    if (widget.chapterCount <= 0) {
      return const EmptyStateWidget(
        icon: QuarkIcons.description_outlined,
        headline: 'This book has no pages to show',
      );
    }

    final hasRunTap =
        widget.onLinkTap != null ||
        widget.onLocatorTap != null ||
        widget.onNoteTap != null;
    final runTap = hasRunTap ? _onRunTap : null;

    if (widget.mode == BookReadingMode.scrolling) {
      final scrollView = BookScrollView(
        chapterCount: widget.chapterCount,
        chapterBuilder: widget.chapterBuilder,
        style: widget.style,
        initialLocator: _currentLocator,
        onLocatorChanged: _handleLocatorChanged,
        onVisibleRangeChanged: widget.onVisibleRangeChanged,
        onReachedEnd: widget.onReachedEnd,
        onChaptersNeeded: widget.onChaptersNeeded,
        onRetryChapter: widget.onRetryChapter,
        onRunTap: runTap,
        onImageTap: widget.onImageTap,
        imageBuilder: widget.imageBuilder,
        footer: widget.footer,
        readingRuler: widget.readingRuler,
        palette: widget.palette,
        onActionsRegistered: (actions) => _scrollActions = actions,
        selectionController: _selectionController,
        highlights: widget.highlights,
        bookmarks: widget.bookmarks,
        selectionActionsBuilder: widget.selectionActionsBuilder,
        highlightedRange: widget.highlightedRange,
        readAloudHighlight: widget.readAloudHighlight,
        onHighlightColorChanged: widget.onHighlightColorChanged,
        onHighlightNoteTap: widget.onHighlightNoteTap,
        onHighlightCopy: widget.onHighlightCopy,
        onHighlightRemove: widget.onHighlightRemove,
      );
      final split = QuarkDisplayFeatures.of(
        context,
      ).splitFor(direction: Directionality.of(context), minSeamWidth: 0);
      if (split == null) return scrollView;
      return ColoredBox(
        color: widget.style.pageColor ?? QuarkTokens.of(context).background,
        child: Align(
          alignment: AlignmentDirectional.topStart,
          child: SizedBox(
            width: split.paneWidth,
            child: QuarkDisplayFeatures.scopeToSubScreen(
              context,
              split.paneSubScreen,
              child: scrollView,
            ),
          ),
        ),
      );
    }

    return BookPagedView(
      chapterCount: widget.chapterCount,
      chapterBuilder: widget.chapterBuilder,
      style: widget.style,
      showPageControls: widget.showPageControls,
      tapToTurn: widget.tapToTurn,
      tapLayout: widget.tapLayout,
      tapEdgeFraction: widget.tapEdgeFraction,
      pageAnimation: widget.pageAnimation,
      initialLocator: _currentLocator,
      onLocatorChanged: _handleLocatorChanged,
      onVisibleRangeChanged: widget.onVisibleRangeChanged,
      onPageMetricsChanged: widget.onPageMetricsChanged,
      onReachedEnd: widget.onReachedEnd,
      onChaptersNeeded: widget.onChaptersNeeded,
      onRetryChapter: widget.onRetryChapter,
      onRunTap: runTap,
      onImageTap: widget.onImageTap,
      imageBuilder: widget.imageBuilder,
      footer: widget.footer,
      readingRuler: widget.readingRuler,
      palette: widget.palette,
      onActionsRegistered: (actions) => _pagedActions = actions,
      selectionController: _selectionController,
      highlights: widget.highlights,
      bookmarks: widget.bookmarks,
      selectionActionsBuilder: widget.selectionActionsBuilder,
      highlightedRange: widget.highlightedRange,
      onHighlightColorChanged: widget.onHighlightColorChanged,
      onHighlightNoteTap: widget.onHighlightNoteTap,
      onHighlightCopy: widget.onHighlightCopy,
      onHighlightRemove: widget.onHighlightRemove,
    );
  }
}
