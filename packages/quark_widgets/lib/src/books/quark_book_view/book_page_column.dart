import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../document_view/quark_document.dart';
import '../../document_view/quark_document_view.dart';
import '../../document_view/quark_document_view/document_block.dart';
import '../../document_view/quark_document_view/document_image_slot.dart';
import '../../document_view/quark_document_view/document_list_item.dart';
import '../../document_view/quark_document_view/document_quote.dart';
import '../../document_view/quark_document_view/document_run_text.dart';
import '../../document_view/quark_document_view/document_table.dart';
import '../../document_view/quark_document_view/document_text_style.dart';
import '../../theme/quark_tokens.dart';
import '../quark_book_tap_region.dart';
import 'book_bookmark_ribbon.dart';
import 'book_page.dart';
import 'book_selectable_slice.dart';
import 'book_selection_text.dart';

/// Draws one screen-sized [BookPage] inside a `QuarkBookView`.
///
/// Each slice renders at its exact cut range: unsplit blocks delegate to
/// `DocumentBlockView`, split paragraphs and list items render their exact
/// sliced runs without first-line re-indent on continuations, images scale to
/// fit within their allotted page height, and wide tables scroll horizontally
/// inside the page.
class BookPageColumn extends StatelessWidget {
  /// Creates a rendered column for [page].
  const BookPageColumn({
    required this.page,
    required this.text,
    required this.maxWidth,
    required this.sideMargin,
    required this.verticalPadding,
    required this.paragraphSpacing,
    required this.pageHeight,
    this.imageBuilder,
    this.onImageTap,
    this.footer,
    this.registerSelection = true,
    this.isBookmarked = false,
    this.bookmarkRibbonKey,
    this.firstSliceKey,
    super.key,
  });

  /// The cut page to draw.
  final BookPage page;

  /// The chapter's text style and link handler.
  final DocumentTextStyle text;

  /// The widest the text column grows, margins excluded.
  final double maxWidth;

  /// The horizontal margin on each side of the text column.
  final double sideMargin;

  /// The vertical margin at the top and bottom of the page.
  final double verticalPadding;

  /// The gap between consecutive slices on the page.
  final double paragraphSpacing;

  /// The available vertical content height of the page.
  final double pageHeight;

  /// Builds embedded images; null renders alt-text placeholders.
  final QuarkDocumentImageBuilder? imageBuilder;

  /// Called when an embedded image is tapped.
  final ValueChanged<QuarkDocumentImage>? onImageTap;

  /// Shown after the slices on the final page of the book; null leaves none.
  final Widget? footer;

  /// Whether slices on this page register for text-selection hit-testing
  /// (false for an outgoing spread sliding out during a page turn).
  final bool registerSelection;

  /// Whether this page carries a bookmark, drawing a small ribbon in its top
  /// corner.
  final bool isBookmarked;

  /// Optional key on the corner bookmark ribbon when [isBookmarked] is true.
  final Key? bookmarkRibbonKey;

  /// Optional key placed on the first slice's semantics node so `BookPagedView`
  /// can move accessibility focus to the start of a newly turned page.
  final GlobalKey? firstSliceKey;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final footer = this.footer;
    final body = ConstrainedBox(
      constraints: BoxConstraints(maxWidth: maxWidth + sideMargin * 2),
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: sideMargin,
          vertical: verticalPadding,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          spacing: paragraphSpacing,
          children: [
            for (final (index, slice) in page.slices.indexed)
              _buildSlice(context, slice, isFirst: index == 0),
            ?footer,
          ],
        ),
      ),
    );
    final pageWidget = Semantics(
      container: true,
      explicitChildNodes: true,
      child: Align(
        alignment: Alignment.topCenter,
        child: footer == null ? body : SingleChildScrollView(child: body),
      ),
    );
    if (!isBookmarked) return pageWidget;
    return Stack(
      fit: StackFit.expand,
      children: [
        pageWidget,
        PositionedDirectional(
          top: 0,
          end: tokens.spacingMd,
          child: BookBookmarkRibbon(key: bookmarkRibbonKey),
        ),
      ],
    );
  }

  Widget _buildSlice(
    BuildContext context,
    BookPageSlice slice, {
    required bool isFirst,
  }) {
    final key = slice.isContinuation
        ? ValueKey(
            'book_block_${page.chapter}_${slice.blockIndex}_${slice.startOffset}',
          )
        : ValueKey('book_block_${page.chapter}_${slice.blockIndex}');

    final block = slice.block;
    Widget child;
    if (slice.runs != null && block is QuarkDocumentParagraph) {
      child = _wrapQuote(
        block.quote,
        DocumentRunText(
          runs: slice.runs!,
          text: text,
          textAlign: text.alignFor(block.alignment),
          hyphenBreakOffsets: slice.hyphenBreakOffsets,
          trailingHyphen: slice.trailingHyphen,
          firstLineIndent:
              slice.isContinuation ||
                  block.alignment == QuarkDocumentAlignment.center ||
                  block.alignment == QuarkDocumentAlignment.right
              ? 0
              : text.firstLineIndent,
        ),
      );
    } else if (slice.runs != null && block is QuarkDocumentListItem) {
      child = _wrapQuote(
        block.quote,
        slice.isContinuation
            ? _buildContinuationListItem(
                context,
                block,
                slice.runs!,
                hyphenBreakOffsets: slice.hyphenBreakOffsets,
                trailingHyphen: slice.trailingHyphen,
              )
            : DocumentListItem(
                item: QuarkDocumentListItem(
                  ordered: block.ordered,
                  level: block.level,
                  marker: block.marker,
                  runs: slice.runs!,
                  alignment: block.alignment,
                  quote: block.quote,
                  note: block.note,
                  anchors: block.anchors,
                  characters: block.characters,
                ),
                text: text,
                hyphenBreakOffsets: slice.hyphenBreakOffsets,
                trailingHyphen: slice.trailingHyphen,
              ),
      );
    } else if (block is QuarkDocumentImage) {
      child = _wrapQuote(
        block.quote,
        _buildScaledImage(context, block, slice.maxHeight ?? pageHeight),
      );
    } else if (block is QuarkDocumentTable) {
      final maxTableHeight = math.max(1.0, slice.maxHeight ?? pageHeight);
      child = _wrapQuote(
        block.quote,
        ConstrainedBox(
          constraints: BoxConstraints(maxHeight: maxTableHeight),
          child: SingleChildScrollView(
            child: DocumentTableView(
              table: block,
              text: text,
              imageBuilder: imageBuilder,
            ),
          ),
        ),
      );
    } else {
      child = DocumentBlockView(
        block: block,
        text: text,
        imageBuilder: imageBuilder,
      );
    }

    final onImageTap = this.onImageTap;
    final hasImageTap =
        onImageTap != null &&
        block is QuarkDocumentImage &&
        !block.external &&
        block.part != null;
    if (hasImageTap) {
      child = QuarkBookTapRegion.ignore(
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          child: GestureDetector(onTap: () => onImageTap(block), child: child),
        ),
      );
    }

    final runs = slice.runs ?? bookBlockRuns(block);
    if (runs != null && runs.isNotEmpty) {
      final hasIndent =
          block is QuarkDocumentParagraph &&
          !slice.isContinuation &&
          block.alignment != QuarkDocumentAlignment.center &&
          block.alignment != QuarkDocumentAlignment.right &&
          text.firstLineIndent > 0;
      child = BookSelectableSlice(
        chapter: page.chapter,
        blockIndex: slice.blockIndex,
        startOffset: slice.startOffset,
        runs: runs,
        hasFirstLineIndent: hasIndent,
        hyphenator: text.hyphenator,
        textAlign: switch (block) {
          QuarkDocumentParagraph(:final alignment) ||
          QuarkDocumentHeading(:final alignment) ||
          QuarkDocumentListItem(:final alignment) => text.alignFor(alignment),
          _ => TextAlign.start,
        },
        isHeading: block is QuarkDocumentHeading,
        hyphenBreakOffsets: slice.hyphenBreakOffsets,
        register: registerSelection,
        child: child,
      );
    }

    final semanticChild = hasImageTap
        ? MergeSemantics(key: isFirst ? firstSliceKey : null, child: child)
        : Semantics(
            key: isFirst ? firstSliceKey : null,
            container: true,
            child: child,
          );

    return KeyedSubtree(key: key, child: semanticChild);
  }

  Widget _wrapQuote(int depth, Widget child) {
    if (depth <= 0) return child;
    return DocumentQuote(depth: depth, color: text.mutedColor, child: child);
  }

  Widget _buildContinuationListItem(
    BuildContext context,
    QuarkDocumentListItem item,
    List<QuarkDocumentRun> runs, {
    List<int>? hyphenBreakOffsets,
    bool trailingHyphen = false,
  }) {
    final tokens = QuarkTokens.of(context);
    return Padding(
      padding: EdgeInsets.only(left: tokens.spacingLg * item.level.clamp(0, 8)),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ExcludeSemantics(
            child: Opacity(
              opacity: 0,
              child: ConstrainedBox(
                constraints: BoxConstraints(minWidth: tokens.spacingLg),
                child: Text(
                  item.marker,
                  textAlign: TextAlign.end,
                  style: text.body.copyWith(color: text.mutedColor),
                ),
              ),
            ),
          ),
          SizedBox(width: tokens.spacingSm),
          Expanded(
            child: DocumentRunText(
              runs: runs,
              text: text,
              textAlign: text.alignFor(item.alignment),
              hyphenBreakOffsets: hyphenBreakOffsets,
              trailingHyphen: trailingHyphen,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildScaledImage(
    BuildContext context,
    QuarkDocumentImage image,
    double maxHeight,
  ) {
    final clampedMax = math.max(1.0, maxHeight);
    final builder = imageBuilder;
    final canBuild = !image.external && image.part != null;
    if (canBuild && builder != null) {
      final width = image.width;
      final height = image.height;
      final built = builder(context, image);
      final Widget content =
          width != null && width > 0 && height != null && height > 0
          ? Align(
              alignment: Alignment.topCenter,
              child: ConstrainedBox(
                constraints: BoxConstraints(maxHeight: clampedMax),
                child: AspectRatio(aspectRatio: width / height, child: built),
              ),
            )
          : ConstrainedBox(
              constraints: BoxConstraints(maxHeight: clampedMax),
              child: built,
            );
      return Semantics(
        image: true,
        label: documentImageSemanticLabel(image, shown: true),
        excludeSemantics: true,
        child: content,
      );
    }
    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: clampedMax),
      child: DocumentImageSlot(image: image, imageBuilder: null),
    );
  }
}
