import 'package:material_ui/material_ui.dart';

import '../../document_view/quark_document.dart';
import '../../document_view/quark_document_view.dart';
import '../../document_view/quark_document_view/document_block.dart';
import '../../document_view/quark_document_view/document_text_style.dart';
import '../../models/book_chapter.dart';
import '../../models/book_locator.dart';
import 'book_block_frame.dart';
import 'book_chapter_placeholder.dart';
import 'book_selectable_slice.dart';
import 'book_selection_text.dart';

/// The blocks [from] up to [to] of one chapter in a `QuarkBookView`, as a
/// lazily built sliver; or the chapter's placeholder while it is not loaded.
///
/// A sliver above the view's anchor grows upward, so it lists its blocks from
/// the last to the first when [reversed] is set.
class BookChapterSliver extends StatelessWidget {
  /// Creates the sliver for [chapter].
  const BookChapterSliver({
    required this.chapter,
    required this.content,
    required this.text,
    required this.isLastChapter,
    required this.maxWidth,
    required this.sideMargin,
    required this.spacing,
    required this.placeholderHeight,
    this.from = 0,
    this.to,
    this.reversed = false,
    this.imageBuilder,
    this.onImageTap,
    this.onRetry,
    super.key,
  });

  /// The chapter's index in reading order.
  final int chapter;

  /// What the caller has for this chapter.
  final BookChapter content;

  /// The reader's text style, with this chapter's link key prefix.
  final DocumentTextStyle text;

  /// Whether this is the book's last chapter, which ends with extra space.
  final bool isLastChapter;

  /// The widest the text column grows, margins excluded.
  final double maxWidth;

  /// The space on each side of the text column.
  final double sideMargin;

  /// The space after each block.
  final double spacing;

  /// The least height of the placeholder for a chapter not loaded.
  final double placeholderHeight;

  /// The first block this sliver holds.
  final int from;

  /// The block after the last this sliver holds; null for the chapter's end.
  final int? to;

  /// Whether the sliver lists its blocks last first, for growing upward.
  final bool reversed;

  /// Builds a picture; null shows its alt text.
  final QuarkDocumentImageBuilder? imageBuilder;

  /// Called with a picture when it is tapped.
  final ValueChanged<QuarkDocumentImage>? onImageTap;

  /// Called when Retry is tapped on a chapter that failed.
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final content = this.content;
    if (content is! BookChapterLoaded) {
      return SliverToBoxAdapter(
        child: MetaData(
          metaData: BookLocator(chapter: chapter),
          behavior: HitTestBehavior.translucent,
          child: BookChapterPlaceholder(
            key: ValueKey('book_chapter_placeholder_$chapter'),
            chapter: chapter,
            height: placeholderHeight,
            textStyle: text.body,
            error: content is BookChapterFailed ? content.error : null,
            onRetry: onRetry,
          ),
        ),
      );
    }
    final blocks = content.blocks;
    final end = (to ?? blocks.length).clamp(0, blocks.length);
    final start = from.clamp(0, end);
    final onImageTap = this.onImageTap;
    // Indented paragraphs set spacing to 0, but chapter breaks, the end of
    // the book, and non-paragraph blocks still need room to breathe.
    final breakUnit = spacing > 0 ? spacing : (text.body.fontSize ?? 20) * 0.7;
    return SliverList.builder(
      itemCount: end - start,
      itemBuilder: (context, index) {
        final n = reversed ? end - 1 - index : start + index;
        final block = blocks[n];
        final isBodyParagraph =
            block is QuarkDocumentParagraph && block.quote == 0;
        Widget blockChild = block is QuarkDocumentPageBreak
            ? const SizedBox.shrink()
            : DocumentBlockView(
                block: block,
                text: text,
                imageBuilder: imageBuilder,
              );
        final runs = bookBlockRuns(block);
        if (runs != null && runs.isNotEmpty) {
          final hasIndent =
              block is QuarkDocumentParagraph &&
              block.alignment != QuarkDocumentAlignment.center &&
              block.alignment != QuarkDocumentAlignment.right &&
              text.firstLineIndent > 0;
          blockChild = BookSelectableSlice(
            chapter: chapter,
            blockIndex: n,
            runs: runs,
            hasFirstLineIndent: hasIndent,
            hyphenator: text.hyphenator,
            textAlign: switch (block) {
              QuarkDocumentParagraph(:final alignment) ||
              QuarkDocumentHeading(:final alignment) ||
              QuarkDocumentListItem(
                :final alignment,
              ) => text.alignFor(alignment),
              _ => TextAlign.start,
            },
            isHeading: block is QuarkDocumentHeading,
            child: blockChild,
          );
        }
        return BookBlockFrame(
          key: ValueKey('book_block_${chapter}_$n'),
          locator: BookLocator(chapter: chapter, block: n),
          maxWidth: maxWidth,
          sideMargin: sideMargin,
          topGap: n == 0 ? (chapter == 0 ? breakUnit : breakUnit * 4) : 0,
          bottomGap: isLastChapter && n == blocks.length - 1
              ? breakUnit * 4
              : isBodyParagraph
              ? spacing
              : breakUnit,
          onTap:
              onImageTap != null &&
                  block is QuarkDocumentImage &&
                  !block.external &&
                  block.part != null
              ? () => onImageTap(block)
              : null,
          // A page break is a hint for paged reading; scrolling shows none.
          child: blockChild,
        );
      },
    );
  }
}
