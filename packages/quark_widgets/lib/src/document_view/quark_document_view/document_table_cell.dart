import 'package:material_ui/material_ui.dart';

import '../../theme/quark_tokens.dart';
import '../quark_document.dart';
import '../quark_document_view.dart';
import 'document_block.dart';
import 'document_text_style.dart';

/// One bordered cell in a document table.
class DocumentTableCellView extends StatelessWidget {
  /// Creates a table cell.
  const DocumentTableCellView({
    required this.cell,
    required this.text,
    this.imageBuilder,
    super.key,
  });

  /// The cell and its nested blocks.
  final QuarkDocumentTableCell cell;

  /// The view's text style and link handling.
  final DocumentTextStyle text;

  /// Builds embedded images in this cell.
  final QuarkDocumentImageBuilder? imageBuilder;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(border: Border.all(color: tokens.border)),
      child: Padding(
        padding: EdgeInsets.all(tokens.spacingSm),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          spacing: tokens.spacingSm,
          children: [
            for (final block in cell.blocks)
              DocumentBlockView(
                block: block,
                text: text,
                imageBuilder: imageBuilder,
              ),
          ],
        ),
      ),
    );
  }
}
