import 'package:material_ui/material_ui.dart';

import '../../theme/quark_tokens.dart';

/// A chapter section heading in `QuarkBookSearchResults`.
class BookSearchChapterHeader extends StatelessWidget {
  /// Creates a chapter heading displaying [title].
  const BookSearchChapterHeader({required this.title, super.key});

  /// The chapter's display title.
  final String title;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = QuarkTokens.of(context);
    return Semantics(
      header: true,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: tokens.sidebar,
          border: Border(
            top: BorderSide(color: tokens.border),
            bottom: BorderSide(color: tokens.border),
          ),
        ),
        child: Padding(
          padding: EdgeInsets.symmetric(
            horizontal: tokens.spacingMd,
            vertical: tokens.spacingSm,
          ),
          child: Text(
            title,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.labelLarge?.copyWith(
              color: tokens.secondaryForeground,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ),
    );
  }
}
