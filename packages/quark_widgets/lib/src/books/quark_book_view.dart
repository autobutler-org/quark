import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../core/empty_state_widget.dart';
import '../core/quark_loader.dart';
import '../document_view/quark_document.dart';
import '../document_view/quark_document_view.dart';
import '../document_view/quark_document_view/document_text_style.dart';
import '../models/book_chapter.dart';
import '../models/book_locator.dart';
import '../models/book_reader_style.dart';
import '../theme/quark_tokens.dart';
import 'quark_book_view/book_chapter_sliver.dart';

/// Supplies what the caller has for one chapter: loading, its blocks, or an
/// error. `QuarkBookView` calls it while building; it must not fetch.
typedef BookChapterBuilder = BookChapter Function(int chapter);

/// Moves a `QuarkBookView` to a place in the book.
///
/// Create one in the page's `State` and pass it to the view; a call before the
/// view is built, or after it is gone, does nothing.
///
/// ```dart
/// controller.jumpTo(const BookLocator(chapter: 3, block: 12));
/// ```
class QuarkBookViewController {
  _QuarkBookViewState? _view;

  /// Shows [locator]'s block at the top of the screen, [BookLocator.offset]
  /// characters in. A chapter that is still loading is shown from [locator]
  /// once its blocks arrive.
  void jumpTo(BookLocator locator) => _view?._jumpTo(locator);
}

/// A book drawn from block streams, one chapter after another, in one
/// continuous scroll.
///
/// The view never fetches. [chapterBuilder] supplies each chapter's blocks, or
/// its loading or error state, and [onChaptersNeeded] says which chapters are
/// on or next to the screen, so the caller loads those and may release the
/// rest: a long book costs what a few chapters cost. A released chapter keeps
/// its height, so the page does not move under the reader.
///
/// Everything about the page's look comes from [style] and the theme's
/// tokens. Sizes scale with the system text size. The view only jumps, never
/// animates, so it needs nothing for reduced motion.
///
/// The block at the top of the screen is reported through [onLocatorChanged]
/// once scrolling settles. [controller] jumps to a locator. A change of
/// [style] or of the view's size keeps the same text at the top.
///
/// Key prefixes: `book_block_<chapter>_<n>` on each block,
/// `book_link_<chapter>_<n>` on each link (web, in-book or note) in a
/// chapter's order, `book_chapter_placeholder_<chapter>` on a chapter that is
/// loading or failed, and `book_chapter_retry_<chapter>` on its Retry button.
/// The whole-book retry is `book_view_retry`. [footer], when given, follows
/// the last chapter.
///
/// ```dart
/// QuarkBookView(
///   chapterCount: manifest.spine.length,
///   chapterBuilder: controller.chapter,
///   onChaptersNeeded: controller.keepChapters,
///   style: settings.readerStyle,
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
    this.imageBuilder,
    this.footer,
    super.key,
  });

  /// The widest the text column grows, so lines stay easy to follow.
  static const double maxLineWidth = 720;

  /// How long scrolling has to rest before the top locator is reported.
  static const Duration settleDelay = Duration(milliseconds: 300);

  /// The number of chapters in the book's reading order.
  final int chapterCount;

  /// Supplies a chapter's blocks, or its loading or error state.
  final BookChapterBuilder chapterBuilder;

  /// How the page looks.
  final BookReaderStyle style;

  /// Whether the book itself is loading; shows a loader in place of pages.
  final bool isLoading;

  /// The caller's sentence for a book that could not be opened.
  final String? error;

  /// Called when Retry is tapped under [error]; null leaves the button out.
  final VoidCallback? onRetry;

  /// Jumps the view to a locator.
  final QuarkBookViewController? controller;

  /// Where the view opens; null opens at the book's start.
  final BookLocator? initialLocator;

  /// Called with the locator at the top of the screen once scrolling settles.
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

  /// Builds a picture from its package part; null shows its alt text.
  final QuarkDocumentImageBuilder? imageBuilder;

  /// Shown after the last chapter, such as what to read next; null leaves
  /// the book ending at its last page.
  final Widget? footer;

  @override
  State<QuarkBookView> createState() => _QuarkBookViewState();
}

/// How far inside the viewport's top and bottom edges the view looks for a
/// block: a sliver growing upward does not hit-test its exact top edge.
const double _edge = 0.5;

/// A block found under a point of the viewport: its locator, where its top
/// is in viewport coordinates, and its height.
typedef _Hit = ({BookLocator locator, double top, double height});

class _QuarkBookViewState extends State<QuarkBookView> {
  final _scroll = ScrollController();
  final _viewportKey = GlobalKey();

  // The view is anchored at the top of one block: the sliver holding it and
  // the blocks after it is the viewport's center, and everything before it
  // grows upward. A chapter loading or changing height above the anchor then
  // never moves the text on screen. Once scrolling settles the anchor moves to
  // the block at the top, so a re-layout keeps that block in place.
  late int _anchorChapter;
  late int _anchorBlock;

  // A move into the anchor block still to make once it is laid out: a
  // fraction of its height, or a character offset.
  double? _pendingFraction;
  int _pendingOffset = 0;

  // The scroll extent of each chapter last seen loaded, kept so a released
  // chapter's placeholder takes the same room.
  final _extents = <int, double>{};
  double? _extentsWidth;

  // The chapters of the slivers last built, in viewport order.
  var _sliverChapters = <int>[];

  Timer? _settle;
  BookLocator? _reported;
  (int, int)? _needed;
  bool _checkScheduled = false;

  @override
  void initState() {
    super.initState();
    final initial = widget.initialLocator;
    _anchorChapter = _clampChapter(initial?.chapter ?? 0);
    _anchorBlock = initial?.block ?? 0;
    _pendingOffset = initial?.offset ?? 0;
    widget.controller?._view = this;
    _scroll.addListener(_onScroll);
  }

  @override
  void didUpdateWidget(QuarkBookView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      if (oldWidget.controller?._view == this) {
        oldWidget.controller?._view = null;
      }
      widget.controller?._view = this;
    }
    if (oldWidget.chapterCount != widget.chapterCount) {
      _anchorChapter = _clampChapter(_anchorChapter);
    }
    if (oldWidget.style != widget.style) {
      _extents.clear();
      _keepTopBlock();
    }
  }

  @override
  void dispose() {
    if (widget.controller?._view == this) widget.controller?._view = null;
    _settle?.cancel();
    _scroll.dispose();
    super.dispose();
  }

  int _clampChapter(int chapter) =>
      math.max(0, math.min(chapter, widget.chapterCount - 1));

  void _jumpTo(BookLocator locator) {
    setState(() {
      _anchorChapter = _clampChapter(locator.chapter);
      _anchorBlock = locator.block;
      _pendingFraction = null;
      _pendingOffset = locator.offset;
    });
    if (_scroll.hasClients) _scroll.jumpTo(0);
    _onScroll();
  }

  /// Anchors at the block at the top before a re-layout, and remembers how
  /// far into it the top was, so the same text is at the top afterwards.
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
    final top = _hitAt(_edge)?.locator.chapter;
    final bottom = _hitAt(size.height - _edge)?.locator.chapter ?? top;
    if (top == null || bottom == null) return;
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

  /// Makes the move into the anchor block left by a jump or a re-layout,
  /// once the anchor's chapter is loaded and laid out.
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

  void _onSettled() {
    if (!mounted || !_scroll.hasClients) return;
    if (_scroll.position.isScrollingNotifier.value) {
      _settle = Timer(QuarkBookView.settleDelay, _onSettled);
      return;
    }
    final hit = _hitAt(_edge);
    if (hit == null) return;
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
    if (hit.locator.chapter == _anchorChapter &&
        hit.locator.block == _anchorBlock) {
      return;
    }
    setState(() {
      _anchorChapter = hit.locator.chapter;
      _anchorBlock = hit.locator.block;
    });
    // The anchor block's top is now scroll offset 0; keep it where it is.
    _scroll.position.correctPixels(-hit.top);
  }

  /// The block under the horizontal middle of the viewport at [y].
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
    final tokens = QuarkTokens.of(context);
    final textTheme = Theme.of(context).textTheme;
    final style = widget.style;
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

    final textColor = style.textColor ?? tokens.foreground;
    final body = (textTheme.bodyLarge ?? const TextStyle()).copyWith(
      fontFamily: style.fontFamily,
      fontSize: style.fontSize,
      fontWeight: style.fontWeight,
      height: style.lineHeight,
      letterSpacing: style.letterSpacing,
      wordSpacing: style.wordSpacing,
      color: textColor,
    );
    final mutedColor = style.textColor == null
        ? tokens.secondaryForeground
        : textColor.withValues(alpha: 0.7);
    final linkColor = style.linkColor ?? tokens.primary;
    final headings = [
      for (final (level, scale) in const [
        1.6,
        1.4,
        1.25,
        1.15,
        1.05,
        1.0,
      ].indexed)
        body.copyWith(
          fontSize: style.fontSize * scale,
          fontWeight: FontWeight.w600,
          height: 1.3,
          color: level == 5 ? mutedColor : textColor,
        ),
    ];
    final hasRunTap =
        widget.onLinkTap != null ||
        widget.onLocatorTap != null ||
        widget.onNoteTap != null;
    DocumentTextStyle textFor(int chapter) => DocumentTextStyle(
      body: body,
      headings: headings,
      linkColor: linkColor,
      mutedColor: mutedColor,
      align: switch (style.textAlign) {
        BookTextAlign.left => TextAlign.left,
        BookTextAlign.justify => TextAlign.justify,
      },
      firstLineIndent: style.paragraphIndent * style.fontSize,
      linkKeyPrefix: 'book_link_${chapter}_',
      onRunTap: hasRunTap ? _onRunTap : null,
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
          // Each sliver: its key, chapter, first block, end block, and
          // whether it grows upward. The anchor's slivers are keyed by the
          // anchor, so a new anchor gets new slivers rather than a list that
          // still holds the old one's child offsets and corrects the scroll
          // position to match them.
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
          return SelectionArea(
            child: Scrollable(
              controller: _scroll,
              viewportBuilder: (context, offset) => Viewport(
                key: _viewportKey,
                offset: offset,
                center: centerKey,
                slivers: [
                  for (final (key, chapter, from, to, reversed) in specs)
                    BookChapterSliver(
                      key: key,
                      chapter: chapter,
                      content: chapter == anchorChapter
                          ? anchorContent
                          : widget.chapterBuilder(chapter),
                      text: textFor(chapter),
                      isLastChapter: chapter == count - 1,
                      maxWidth: QuarkBookView.maxLineWidth,
                      sideMargin: style.sideMargin,
                      spacing: style.paragraphSpacing,
                      placeholderHeight: _extents[chapter] ?? viewportHeight,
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
          );
        },
      ),
    );
  }
}
