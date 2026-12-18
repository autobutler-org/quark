import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../core/empty_state_widget.dart';
import '../core/quark_loader.dart';
import '../document_view/quark_document.dart';
import '../document_view/quark_document_view.dart';
import '../models/book_chapter.dart';
import '../models/book_locator.dart';
import '../models/book_locator_range.dart';
import '../models/book_reader_style.dart';
import '../models/book_reading_mode.dart';
import '../models/book_selection.dart';
import '../models/book_selection_action.dart';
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
/// frame-chunked slices and cached per chapter, style, and page size. Tapping
/// the right third, swiping left, or pressing Right, Space, or Page Down turns
/// forward; tapping the left third, swiping right, or pressing Left,
/// Shift+Space, or Page Up turns back. At [twoPageBreakpoint] wide and above,
/// two pages sit side by side. Setting [showPageControls] shows visible
/// previous and next buttons over the bottom corners. Page turns animate with
/// a short slide; under reduced motion (`MediaQuery.disableAnimationsOf` or
/// platform `reduceMotion`), the page switches immediately without motion.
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
/// `book_selection_handle_end` on the draggable selection handles, and
/// `book_selection_menu` / `book_selection_action_<id>` on the floating
/// selection menu. [footer], when given, follows the last chapter.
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
    this.style = BookReaderStyle.standard,
    this.isLoading = false,
    this.error,
    this.onRetry,
    this.controller,
    this.initialLocator,
    this.onLocatorChanged,
    this.onChaptersNeeded,
    this.onRetryChapter,
    this.onLinkTap,
    this.onLocatorTap,
    this.onNoteTap,
    this.onImageTap,
    this.onSelectionChanged,
    this.selectionActionsBuilder,
    this.highlightedRange,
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

  /// The duration of the horizontal slide between pages when reduced motion is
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

  /// How the page looks.
  final BookReaderStyle style;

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
  void Function(BookLocator)? _scrollJump;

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
      _scrollJump?.call(locator);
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
      return BookScrollView(
        chapterCount: widget.chapterCount,
        chapterBuilder: widget.chapterBuilder,
        style: widget.style,
        initialLocator: _currentLocator,
        onLocatorChanged: _handleLocatorChanged,
        onChaptersNeeded: widget.onChaptersNeeded,
        onRetryChapter: widget.onRetryChapter,
        onRunTap: runTap,
        onImageTap: widget.onImageTap,
        imageBuilder: widget.imageBuilder,
        footer: widget.footer,
        onJumpRegistered: (jump) => _scrollJump = jump,
        selectionController: _selectionController,
        selectionActionsBuilder: widget.selectionActionsBuilder,
        highlightedRange: widget.highlightedRange,
      );
    }

    return BookPagedView(
      chapterCount: widget.chapterCount,
      chapterBuilder: widget.chapterBuilder,
      style: widget.style,
      showPageControls: widget.showPageControls,
      initialLocator: _currentLocator,
      onLocatorChanged: _handleLocatorChanged,
      onChaptersNeeded: widget.onChaptersNeeded,
      onRetryChapter: widget.onRetryChapter,
      onRunTap: runTap,
      onImageTap: widget.onImageTap,
      imageBuilder: widget.imageBuilder,
      footer: widget.footer,
      onActionsRegistered: (actions) => _pagedActions = actions,
      selectionController: _selectionController,
      selectionActionsBuilder: widget.selectionActionsBuilder,
      highlightedRange: widget.highlightedRange,
    );
  }
}
