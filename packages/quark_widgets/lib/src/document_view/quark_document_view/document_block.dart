import 'package:material_ui/material_ui.dart';

import '../../theme/quark_tokens.dart';
import '../quark_document.dart';
import '../quark_document_view.dart';
import 'document_image_slot.dart';
import 'document_list_item.dart';
import 'document_omitted_marker.dart';
import 'document_quote.dart';
import 'document_run_text.dart';
import 'document_scene_break.dart';
import 'document_table.dart';
import 'document_text_style.dart';

/// One block in a `QuarkDocumentView` or a `QuarkBookView`.
///
/// A block inside block quotes is indented behind one rule per quote level.
class DocumentBlockView extends StatelessWidget {
  /// Creates a view for [block].
  const DocumentBlockView({
    required this.block,
    required this.text,
    this.imageBuilder,
    super.key,
  });

  /// The block to render.
  final QuarkDocumentBlock block;

  /// The view's text style and link handling.
  final DocumentTextStyle text;

  /// Builds an embedded image without letting the view load it itself.
  final QuarkDocumentImageBuilder? imageBuilder;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final textTheme = Theme.of(context).textTheme;
    final block = this.block;
    final child = switch (block) {
      QuarkDocumentParagraph() => DocumentRunText(
        runs: block.runs,
        text: text,
        textAlign: text.alignFor(block.alignment),
        firstLineIndent:
            block.alignment == QuarkDocumentAlignment.center ||
                block.alignment == QuarkDocumentAlignment.right
            ? 0
            : text.firstLineIndent,
      ),
      QuarkDocumentHeading() => Padding(
        padding: EdgeInsets.only(top: tokens.spacingSm),
        child: Semantics(
          header: true,
          headingLevel: block.level.clamp(1, 6),
          child: DocumentRunText(
            runs: block.runs,
            text: text,
            style: text.headings[block.level - 1],
            textAlign: text.alignFor(block.alignment),
            isHeading: true,
          ),
        ),
      ),
      QuarkDocumentListItem() => DocumentListItem(item: block, text: text),
      QuarkDocumentTable() => DocumentTableView(
        table: block,
        text: text,
        imageBuilder: imageBuilder,
      ),
      QuarkDocumentImage() => DocumentImageSlot(
        image: block,
        imageBuilder: imageBuilder,
      ),
      QuarkDocumentOmitted() => DocumentOmittedMarker(what: block.what),
      QuarkDocumentSceneBreak() => DocumentSceneBreak(
        style: text.body.copyWith(color: text.mutedColor),
      ),
      QuarkDocumentPageBreak() => Row(
        children: [
          Expanded(child: Divider(color: tokens.border)),
          Padding(
            padding: EdgeInsets.symmetric(horizontal: tokens.spacingSm),
            child: Text(
              'Page break',
              style: textTheme.labelSmall?.copyWith(
                color: tokens.mutedForeground,
              ),
            ),
          ),
          Expanded(child: Divider(color: tokens.border)),
        ],
      ),
    };
    if (block.quote == 0) return child;
    return DocumentQuote(
      depth: block.quote,
      color: text.mutedColor,
      child: child,
    );
  }
}
