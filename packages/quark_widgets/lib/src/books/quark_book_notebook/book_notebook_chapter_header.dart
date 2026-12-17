import 'package:material_ui/material_ui.dart';

import '../../theme/quark_tokens.dart';

/// Chapter heading grouping marks in `QuarkBookNotebook` (#4871).
class BookNotebookChapterHeader extends StatelessWidget {
  /// Creates a chapter heading reading [title].
  const BookNotebookChapterHeader({required this.title, super.key});

  /// Chapter title to display.
  final String title;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = QuarkTokens.of(context);
    return Padding(
      padding: EdgeInsets.fromLTRB(
        tokens.spacingMd,
        tokens.spacingMd,
        tokens.spacingMd,
        tokens.spacingXs,
      ),
      child: Semantics(
        header: true,
        child: Text(
          title,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: theme.textTheme.titleSmall?.copyWith(
            color: tokens.secondaryForeground,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    );
  }
}
