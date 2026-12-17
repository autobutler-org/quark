import 'package:material_ui/material_ui.dart';

import '../../document_view/quark_document.dart';
import '../../document_view/quark_document_view.dart';
import '../../document_view/quark_document_view/document_block.dart';
import '../../document_view/quark_document_view/document_text_style.dart';
import '../../theme/quark_tokens.dart';

/// The scrollable blocks inside `QuarkBookNoteSheet`, drawn in the reader's
/// own typography and colors.
class BookNoteSheetBody extends StatelessWidget {
  /// Creates the body for [blocks].
  const BookNoteSheetBody({
    required this.blocks,
    required this.text,
    required this.paragraphSpacing,
    this.imageBuilder,
    this.onImageTap,
    super.key,
  });

  /// The note's content blocks in source order.
  final List<QuarkDocumentBlock> blocks;

  /// The reader's text style and link handling.
  final DocumentTextStyle text;

  /// Space between consecutive blocks.
  final double paragraphSpacing;

  /// Builds an embedded image inside the note; null shows its alt text.
  final QuarkDocumentImageBuilder? imageBuilder;

  /// Called when an embedded image inside the note is tapped.
  final ValueChanged<QuarkDocumentImage>? onImageTap;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final onImageTap = this.onImageTap;
    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(
        tokens.spacingMd,
        tokens.spacingXs,
        tokens.spacingMd,
        tokens.spacingMd,
      ),
      child: SelectionArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: paragraphSpacing,
          children: [
            for (final (index, block) in blocks.indexed)
              if (block is! QuarkDocumentPageBreak)
                KeyedSubtree(
                  key: ValueKey('book_note_block_$index'),
                  child:
                      onImageTap != null &&
                          block is QuarkDocumentImage &&
                          !block.external &&
                          block.part != null
                      ? MouseRegion(
                          cursor: SystemMouseCursors.click,
                          child: GestureDetector(
                            onTap: () => onImageTap(block),
                            child: DocumentBlockView(
                              block: block,
                              text: text,
                              imageBuilder: imageBuilder,
                            ),
                          ),
                        )
                      : DocumentBlockView(
                          block: block,
                          text: text,
                          imageBuilder: imageBuilder,
                        ),
                ),
          ],
        ),
      ),
    );
  }
}
