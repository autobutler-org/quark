import 'package:material_ui/material_ui.dart';

import '../../theme/quark_tokens.dart';
import '../quark_document.dart';
import 'document_run_text.dart';
import 'document_text_style.dart';

/// One indented ordered or unordered document list item.
class DocumentListItem extends StatelessWidget {
  /// Creates a list item.
  const DocumentListItem({
    required this.item,
    required this.text,
    this.hyphenBreakOffsets,
    this.trailingHyphen = false,
    super.key,
  });

  /// The item to render.
  final QuarkDocumentListItem item;

  /// The view's text style and link handling.
  final DocumentTextStyle text;

  /// Pre-computed canonical UTF-16 break offsets for [item]'s runs, or null to
  /// compute from [DocumentTextStyle.hyphenator].
  final List<int>? hyphenBreakOffsets;

  /// Whether to append a visual trailing `-` when a paginated slice ends
  /// mid-word at a soft hyphen.
  final bool trailingHyphen;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final row = Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ConstrainedBox(
          constraints: BoxConstraints(minWidth: tokens.spacingLg),
          child: Text(
            item.marker,
            textAlign: TextAlign.end,
            style: text.body.copyWith(color: text.mutedColor),
          ),
        ),
        SizedBox(width: tokens.spacingSm),
        Expanded(
          child: DocumentRunText(
            runs: item.runs,
            text: text,
            textAlign: text.alignFor(item.alignment),
            hyphenBreakOffsets: hyphenBreakOffsets,
            trailingHyphen: trailingHyphen,
          ),
        ),
      ],
    );
    return Padding(
      padding: EdgeInsets.only(left: tokens.spacingLg * item.level.clamp(0, 8)),
      child: item.runs.any((run) => run.isLink)
          ? row
          : MergeSemantics(child: row),
    );
  }
}
